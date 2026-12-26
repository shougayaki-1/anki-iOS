import Foundation
import SwiftData

extension PersistenceController {
    static func makeStudyContainer(storeURL: URL? = nil, inMemory: Bool = false, mediaStore: MediaStore = MediaStore()) throws -> ModelContainer {
        let schema = Schema(versionedSchema: StudySchemaV6.self)
        let config: ModelConfiguration
        if let storeURL {
            config = ModelConfiguration("Study", schema: schema, url: try StudyStorageLocation(canonicalStore: storeURL).activeStore(), cloudKitDatabase: .none)
        } else if inMemory {
            config = ModelConfiguration("Study", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        } else {
            let directory = URL.applicationSupportDirectory.appendingPathComponent("Study")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            config = ModelConfiguration("Study", schema: schema,
                                        url: try StudyStorageLocation(canonicalStore: directory.appendingPathComponent("Study.store")).activeStore(), cloudKitDatabase: .none)
        }
        let location = StudyStorageLocation(canonicalStore: storeURL ?? StudyStorageLocation.defaultStore)
        let rescue = MigrationRescue(location: location)
        let schemaID = "6.0.0" // Keep in sync with the schema selected above.
        // All production opens share this preflight, including shortcuts.
        // UI-test/custom stores use their own Media root from the caller.
        if !inMemory { try rescue.preserveIfNeeded(schema: schemaID, mediaStore: mediaStore) }
        let container = try ModelContainer(for: schema, migrationPlan: StudyMigrationPlan.self, configurations: [config])
        if !inMemory { try? rescue.markOpened(schema: schemaID) }
        return container
    }
}

@MainActor
final class StudyRepository {
    // A bounded recent sample, invalidated after writes or a study-day/time-zone change.
    var homeAnswerTimeCache: (revision: Int, day: Date, zone: String, samples: [(UUID, Int, String)])?
    private(set) var homeAnswerTimeFetchCount = 0
    func homeAnswerMedian(cardIDs: Set<UUID>, responseMode: SessionResponseMode = .cardDefault, now: Date, day: Date) throws -> Double? {
        let samples: [(UUID, Int, String)]
        if let cache = homeAnswerTimeCache, cache.revision == mutationRevision,
           cache.day == day, cache.zone == calendar.timeZone.identifier, !context.hasChanges {
            samples = cache.samples
        } else {
            let since = calendar.date(byAdding: .day, value: -30, to: now)!
            var fetch = FetchDescriptor<StudyReviewLog>(predicate: #Predicate {
                $0.reviewedAt >= since && $0.reviewedAt <= now && $0.durationMs >= 1_000 && $0.durationMs <= 300_000
            }, sortBy: [SortDescriptor(\.reviewedAt, order: .reverse)])
            fetch.fetchLimit = 1_000
            samples = try context.fetch(fetch).map { ($0.cardID, $0.durationMs, $0.responseMode) }
            homeAnswerTimeFetchCount += 1
            homeAnswerTimeCache = (mutationRevision, day, calendar.timeZone.identifier, samples)
        }
        return AnswerTimeEstimate.median(milliseconds: samples.filter { cardIDs.contains($0.0) && (responseMode.override == nil || $0.2 == responseMode.rawValue) }.map { $0.1 })
    }
    private(set) var context: ModelContext
    var calendar: Calendar
    var mediaStore: MediaStore
    private var customStudyCache: CustomStudyCandidateSnapshot?
    private(set) var customStudyIndexBuildCount = 0
    private var queueStates: [UUID: (payload: Data, state: String, prediction: ReviewScheduler.PredictionState)] = [:]
    private(set) var queueStateDecodeCount = 0
    private(set) var reviewRankingFailureCount = 0
    #if DEBUG
    private(set) var queueProjectionCount = 0
    private(set) var queueProjectionSeconds = 0.0
    private(set) var queueNoteFetchCount = 0
    private(set) var queueNoteRowsFetched = 0
    private(set) var queueCardRowsFetched = 0
    private(set) var fullHistoryFetchCount = 0
    private(set) var historyRowsFetched = 0
    #endif
    private(set) var mutationRevision = 0

    // Cumulative counters at phase boundaries; subtract successive events.
    // Enabled only for the existing isolated Debug performance fixture.
    func recordPerformanceCounters(_ name: StaticString) {
        #if DEBUG
        PerformanceProbe.counters(name, projections: queueProjectionCount, notes: queueNoteFetchCount,
            cardRows: queueCardRowsFetched, history: fullHistoryFetchCount,
            answerTimes: homeAnswerTimeFetchCount, decodes: queueStateDecodeCount)
        #endif
    }

    // These value snapshots live only during one synchronous Store operation.
    // Never retain managed models or reuse them across edits/imports/restores.
    private var reusingStudyQueue = false
    private struct QueueNote {
        let id: UUID
        let deckID: UUID
        let tagIDs: [UUID]
    }
    private var operationNotes: [QueueNote]?
    private var operationPausedDecks: Set<UUID>?
    private var operationCards: [QueueCard]?
    private var operationScopes: [(LearningScope, Set<UUID>)] = []
    // One value-only membership snapshot for repeated read-only home checks.
    // Like Store.homeCards, it is valid only at the same mutation revision and
    // with no pending context edits. Transactions always discard it before reads.
    private var scopeNotes: (revision: Int, scope: LearningScope, ids: Set<UUID>)?

    // Use for start/grade/Undo/pause/resume plus their post-save screen refresh:
    // start changes session state after reading; grade/Undo read after restoring
    // or updating cards. Do not mutate queue inputs after the first projection
    // within a transaction. Each new transaction and rollback invalidates it.
    func withStudyQueueReuse<T>(_ body: () throws -> T) rethrows -> T {
        precondition(!reusingStudyQueue)
        reusingStudyQueue = true
        defer {
            reusingStudyQueue = false
            clearOperationQueue()
        }
        return try body()
    }

    private func clearOperationQueue() {
        operationPausedDecks = nil
        operationNotes = nil
        operationCards = nil
        operationScopes.removeAll()
    }

    func queueScopeNoteIDs(_ scope: LearningScope) throws -> Set<UUID> {
        if !context.hasChanges, let cached = scopeNotes,
           cached.revision == mutationRevision, cached.scope == scope {
            return cached.ids
        }
        if reusingStudyQueue, let cached = operationScopes.first(where: { $0.0 == scope }) {
            if !context.hasChanges { scopeNotes = (mutationRevision, scope, cached.1) }
            return cached.1
        }
        let decks = try scope.deckID.map { try descendants(of: $0) }
        let tags = Set(scope.tagIDs)
        let ids = Set(try queueNotes().filter { note in
            (decks == nil || decks!.contains(note.deckID)) && (tags.isEmpty || tags.isSubset(of: Set(note.tagIDs)))
        }.map(\.id))
        if reusingStudyQueue { operationScopes.append((scope, ids)) }
        if !context.hasChanges { scopeNotes = (mutationRevision, scope, ids) }
        return ids
    }

    // Queue/scoping projection needs only IDs and membership. Fetch full models
    // because partial SwiftData fetches were slower in the hot-path comparison.
    // Values may be reused only inside the existing synchronous operation lifetime.
    private func queueNotes() throws -> [QueueNote] {
        if reusingStudyQueue, let operationNotes { return operationNotes }
        let interval = PerformanceProbe.begin("Repository.queueNotes")
        defer { PerformanceProbe.end(interval) }
        let values = try notes().map { QueueNote(id: $0.id, deckID: $0.deckID, tagIDs: $0.tagIDs) }
        #if DEBUG
        queueNoteFetchCount += 1
        queueNoteRowsFetched += values.count
        #endif
        if reusingStudyQueue { operationNotes = values }
        return values
    }

    var save: (ModelContext) throws -> Void

    init(container: ModelContainer, calendar: Calendar = .current, mediaStore: MediaStore = MediaStore(),
         save: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        context = ModelContext(container); context.autosaveEnabled = false
        self.calendar = calendar; self.save = save; self.mediaStore = mediaStore
    }

    var importCommitWorking = false

    func refreshAfterImportCommit() {
        context = ModelContext(context.container)
        context.autosaveEnabled = false
        clearOperationQueue()
        scopeNotes = nil
        queueStates = [:]
        customStudyCache = nil
        homeAnswerTimeCache = nil
        mutationRevision += 1
    }

    func transaction<T>(preservingCustomStudyCache: Bool = false, _ body: () throws -> T) throws -> T {
        guard !importCommitWorking else { throw ImportCommitError.busy }
        // Only private practice-progress writes may retain the value-only index.
        // All card/history/settings/import mutations invalidate before and after save.
        if !preservingCustomStudyCache || context.hasChanges { customStudyCache = nil }
        // A second transaction in an operation must not see earlier snapshots.
        clearOperationQueue()
        scopeNotes = nil
        // Failed transactions also invalidate material read before rollback.
        defer {
            mutationRevision += 1
            if !preservingCustomStudyCache { customStudyCache = nil }
        }
        do {
            let result = try body()
            try save(context)
            return result
        } catch {
            context.rollback()
            clearOperationQueue()
            customStudyCache = nil
            throw error
        }
    }

    func initialize(now: Date) throws {
        try transaction {
            if try decks().isEmpty { context.insert(Deck(name: "マイデッキ", now: now)) }
            if try context.fetch(FetchDescriptor<StudyPreferences>()).isEmpty {
                context.insert(StudyPreferences())
            }
            var saved = try options()
            if saved.matureAchievementBaseline == nil {
                let count = try matureCardCount()
                saved.matureAchievementBaseline = AchievementProgress.matureMilestones.filter { $0 <= count }
                try writeOptionsInTransaction(saved)
            }
            try pruneTypedAnswersInTransaction(now: now)
            // Process restart must not count time spent while the app was absent.
            if let draft = try session() { draft.activeSince = nil }
        }
    }

    func decks() throws -> [Deck] {
        try context.fetch(FetchDescriptor<Deck>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]))
    }
    func pausedDeckIDs() throws -> Set<UUID> {
        if reusingStudyQueue, let operationPausedDecks { return operationPausedDecks }
        let ids = DeckStudyEligibility.pausedIDs(try decks().map { ($0.id, $0.parentID, $0.isStudyPaused) })
        if reusingStudyQueue { operationPausedDecks = ids }
        return ids
    }
    func isStudyPaused(cardID: UUID) throws -> Bool {
        guard let card = try card(cardID), let note = try note(card.noteID) else { return false }
        return try pausedDeckIDs().contains(note.deckID)
    }
    func setStudyPaused(deckID: UUID, paused: Bool, now: Date) throws {
        try transaction {
            guard let deck = try decks().first(where: { $0.id == deckID }) else { throw StudyError.missingRecord }
            deck.isStudyPaused = paused; deck.updatedAt = now
            try pauseSessionIfNeeded(now: now)
        }
    }
    func pauseSessionIfNeeded(now: Date) throws {
        // Preserve the complete draft and Undo. Explicit resume restores it.
        if let draft = try session(), let id = draft.cardID, try isStudyPaused(cardID: id) {
            if let since = draft.activeSince { draft.elapsedMs += max(0, Int(now.timeIntervalSince(since) * 1000)) }
            draft.activeSince = nil
        }
    }
    func card(_ id: UUID) throws -> StudyCard? {
        var fetch = FetchDescriptor<StudyCard>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        return try context.fetch(fetch).first
    }
    func note(_ id: UUID) throws -> Note? {
        var fetch = FetchDescriptor<Note>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        return try context.fetch(fetch).first
    }
    func notes() throws -> [Note] { try context.fetch(FetchDescriptor<Note>()) }
    func cards() throws -> [StudyCard] { try context.fetch(FetchDescriptor<StudyCard>()) }
    func logs() throws -> [StudyReviewLog] {
        let rows = try context.fetch(FetchDescriptor<StudyReviewLog>(sortBy: [SortDescriptor(\.sequence)]))
        #if DEBUG
        fullHistoryFetchCount += 1
        historyRowsFetched += rows.count
        #endif
        return rows
    }
    func session() throws -> SessionDraft? { try context.fetch(FetchDescriptor<SessionDraft>()).first }
    func preferences() throws -> StudyPreferences {
        guard let value = try context.fetch(FetchDescriptor<StudyPreferences>()).first else { throw StudyError.missingRecord }
        return value
    }
    func settings() throws -> StudySettings {
        let p = try preferences(), options = try options()
        return StudySettings(desiredRetention: p.desiredRetention, dailyNewLimit: p.dailyNewLimit,
                             dailyGoal: p.dailyGoal, dayStartHour: p.dayStartHour, siblingBuryEnabled: options.siblingBuryEnabled,
                             notification: options.notification ?? NotificationOptions(), hapticsMode: options.hapticsMode ?? .standard,
                             reviewAppearance: options.reviewAppearance ?? ReviewAppearance(),
                             speech: options.speech ?? SpeechPreferences())
    }
    func updateSettings(_ value: StudySettings) throws {
        guard (0.8...0.97).contains(value.desiredRetention), StudySettings.newLimitRange.contains(value.dailyNewLimit),
              StudySettings.dayStartRange.contains(value.dayStartHour), (0...23).contains(value.notification.hour), (0...59).contains(value.notification.minute), value.dailyGoal == nil || StudySettings.goalRange.contains(value.dailyGoal!) else {
            throw StudyError.invalidContent
        }
        try transaction {
            let p = try preferences()
            p.desiredRetention = value.desiredRetention; p.dailyNewLimit = value.dailyNewLimit
            p.dailyGoal = value.dailyGoal; p.dayStartHour = value.dayStartHour
            var options = try options(); options.schemaVersion = 2; options.siblingBuryEnabled = value.siblingBuryEnabled
            options.notification = value.notification; options.hapticsMode = value.hapticsMode
            options.reviewAppearance = value.reviewAppearance
            options.speech = value.speech
            if let row = try context.fetch(FetchDescriptor<ExtraPreferences>()).first {
                row.payload = try JSONEncoder().encode(options)
            } else { context.insert(try ExtraPreferences(options: options)) }
        }
    }

    @discardableResult
    func createDeck(name: String, parentID: UUID? = nil, now: Date) throws -> UUID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StudyError.invalidContent }
        return try transaction {
            if let parentID, try !decks().contains(where: { $0.id == parentID }) { throw StudyError.missingRecord }
            let deck = Deck(name: name, now: now); deck.parentID = parentID
            context.insert(deck); return deck.id
        }
    }

    func validate(_ input: NoteInput) throws -> Data {
        let media = try assets()
        if let imageID = input.imageID { guard media.contains(where: { $0.id == imageID && $0.mediaType.hasPrefix("image/") }) else { throw StudyError.missingRecord } }
        for id in input.audioIDs {
            guard media.contains(where: { $0.id == id && AudioEncodingPolicy.extensions[$0.mediaType] != nil }) else { throw AttachedAudioError.missing }
        }
        guard try decks().contains(where: { $0.id == input.deckID }) else { throw StudyError.missingRecord }
        return try Self.encodeContent(input)
    }

    // Pure validation shared by editing and background text-import preparation.
    nonisolated static func encodeContent(_ input: NoteInput) throws -> Data {
        guard !input.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ([.cloze, .imageOcclusion].contains(input.kind) || !input.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else { throw StudyError.invalidContent }
        let content = TextContent(question: input.question, answer: input.answer,
                                  explanation: input.explanation, hint: input.hint, reverseEnabled: input.reverseEnabled,
                                  imageID: input.imageID, masks: input.masks, hideAllMasks: input.hideAllMasks,
                                  speechOverrides: input.speechOverrides, speechQuestion: input.speechQuestion,
                                  speechAnswer: input.speechAnswer, questionAudioID: input.questionAudioID, answerAudioID: input.answerAudioID,
                                  questionLayout: input.questionLayout, answerLayout: input.answerLayout)
        let variants = Set(try CardGeneration.variants(kind: input.kind, content: content))
        var sanitized = content
        sanitized.speechOverrides = input.speechOverrides?.filter { variants.contains($0.key) }
        return try JSONEncoder().encode(sanitized)
    }

    @discardableResult
    func createNote(_ input: NoteInput, clearingDraft key: String? = nil, now: Date) throws -> UUID {
        let content = try validate(input)
        let scheduler = try ReviewScheduler(desiredRetention: deckRetention(input.deckID))
        let payload = try JSONEncoder().encode(scheduler.newCard(now: now))
        return try transaction {
            let note = Note(input: input, content: content, now: now)
            note.tagIDs = try tagIDs(for: input.tagNames)
            context.insert(note)
            let value = try JSONDecoder().decode(TextContent.self, from: content)
            for key in try CardGeneration.variants(kind: input.kind, content: value) {
                context.insert(StudyCard(noteID: note.id, variantKey: key, payload: payload, now: now))
            }
            try removeEditorDraftInTransaction(key: key)
            return note.id
        }
    }

    func updateNote(id: UUID, input: NoteInput, resetHistory: Bool = false, duringReview: Bool = false, clearingDraft key: String? = nil, now: Date) throws {
        let content = try validate(input)
        try transaction {
            guard let note = try notes().first(where: { $0.id == id }) else { throw StudyError.missingRecord }
            let previous = try JSONDecoder().decode(TextContent.self, from: note.contentPayload)
            if duringReview {
                let proposed = try JSONDecoder().decode(TextContent.self, from: content)
                let existingVariants = Set(try cards().filter { $0.noteID == id }.map(\.variantKey))
                guard !resetHistory, note.type == input.kind.rawValue,
                      Set(try CardGeneration.variants(kind: input.kind, content: proposed)) == existingVariants,
                      let sessionCard = try session()?.cardID,
                      try cards().contains(where: { $0.id == sessionCard && $0.noteID == id }) else {
                    throw StudyError.reviewEditStructure
                }
            }
            let changesSession = duringReview || previous.question != input.question || previous.answer != input.answer ||
                previous.explanation != input.explanation || previous.imageID != input.imageID ||
                (previous.reverseEnabled ?? false) != input.reverseEnabled ||
                (previous.masks ?? []) != input.masks || (previous.hideAllMasks ?? true) != input.hideAllMasks ||
                note.type != input.kind.rawValue || note.defaultResponseMode != input.responseMode.rawValue || resetHistory
            note.deckID = input.deckID; note.type = input.kind.rawValue; note.contentPayload = content
            note.defaultResponseMode = input.responseMode.rawValue; note.updatedAt = now
            note.tagIDs = try tagIDs(for: input.tagNames)
            let value = try JSONDecoder().decode(TextContent.self, from: content)
            let variants = try CardGeneration.variants(kind: input.kind, content: value)
            let existing = try cards().filter { $0.noteID == id }
            let payload = try JSONEncoder().encode(ReviewScheduler(desiredRetention: settings().desiredRetention).newCard(now: now))
            for card in existing {
                if !variants.contains(card.variantKey) {
                    if let draft = try session(), draft.cardID == card.id { draft.cardID = nil; try clearOrderingDraft(); draft.typedDraft = ""; draft.answerRevealed = false }
                    context.delete(card)
                } else if resetHistory {
                    card.fsrsPayload = payload; card.dueDate = now; card.updatedAt = now
                }
            }
            for key in variants where !existing.contains(where: { $0.variantKey == key }) {
                context.insert(StudyCard(noteID: id, variantKey: key, payload: payload, now: now))
            }
            try pruneCardMarks()
            // Historical logs remain even when a variant is removed.
            try removeEditorDraftInTransaction(key: key)
            if changesSession, let draft = try session(), let cardID = draft.cardID,
               try cards().contains(where: { $0.id == cardID && $0.noteID == id }) {
                try clearOrderingDraft(); draft.typedDraft = ""; draft.answerRevealed = false; draft.activeSince = now; draft.elapsedMs = 0
                try prepareOrderingDraft(draft)
                draft.undoLogID = nil
            }
        }
    }

    func deleteNote(id: UUID) throws {
        try transaction {
            let removed = try cards().filter { $0.noteID == id }
            let ids = Set(removed.map(\.id))
            if let draft = try session() {
                if let cardID = draft.cardID, ids.contains(cardID) {
                    draft.cardID = nil; try clearOrderingDraft(); draft.typedDraft = ""; draft.answerRevealed = false; draft.activeSince = nil
                }
                if let logID = draft.undoLogID, try logs().contains(where: { $0.id == logID && ids.contains($0.cardID) }) {
                    draft.undoLogID = nil
                }
            }
            for card in removed { context.delete(card) }
            try pruneCardMarks()
            if let note = try notes().first(where: { $0.id == id }) { context.delete(note) }
            try removeEditorDraftInTransaction(key: "edit:\(id.uuidString)")
            // ReviewLog is intentionally retained even after content deletion.
        }
    }

    func setSuspended(cardID: UUID, value: Bool, now: Date) throws {
        try transaction {
            guard let card = try cards().first(where: { $0.id == cardID }) else { throw StudyError.missingRecord }
            card.isSuspended = value; card.updatedAt = now
            if let draft = try session(), draft.cardID == cardID, value {
                try selectNext(draft: draft, now: now)
            }
        }
    }

    func snapshot(_ card: StudyCard) throws -> SchedulerSnapshot {
        try JSONDecoder().decode(SchedulerSnapshot.self, from: card.fsrsPayload)
    }

    func noteItems(cardID: UUID? = nil, cardIDs: Set<UUID>? = nil) throws -> [NoteItem] {
        let interval = PerformanceProbe.begin("Repository.noteItems")
        defer { PerformanceProbe.end(interval) }
        if cardID == nil, cardIDs?.isEmpty == true { return [] }
        let scheduler = try ReviewScheduler()
        let marks = Dictionary(uniqueKeysWithValues: (try options().cardMarks ?? []).map { ($0.cardID, $0) })
        let selectedCards: [StudyCard]
        let selectedNotes: [Note]
        if let cardID {
            var fetch = FetchDescriptor<StudyCard>(predicate: #Predicate { $0.id == cardID })
            fetch.fetchLimit = 1
            selectedCards = try context.fetch(fetch)
            if let noteID = selectedCards.first?.noteID {
                var noteFetch = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
                noteFetch.fetchLimit = 1
                selectedNotes = try context.fetch(noteFetch)
            } else { return [] }
        } else if let cardIDs {
            selectedCards = try fetchIDBatches(cardIDs) { ids in
                FetchDescriptor<StudyCard>(predicate: #Predicate { ids.contains($0.id) })
            }
            let noteIDs = Set(selectedCards.map(\.noteID))
            selectedNotes = try fetchIDBatches(noteIDs) { ids in
                FetchDescriptor<Note>(predicate: #Predicate { ids.contains($0.id) })
            }
        } else { selectedCards = try cards(); selectedNotes = try notes() }
        let noteMap = Dictionary(uniqueKeysWithValues: selectedNotes.map { ($0.id, $0) })
        let deckMap: [UUID: String]
        let tagMap: [UUID: String]
        if cardID != nil || cardIDs != nil {
            var selectedDecks: [UUID: Deck] = [:]
            var pending = Set(selectedNotes.map(\.deckID))
            var visited: Set<UUID> = []
            while !pending.isEmpty {
                visited.formUnion(pending)
                let rows = try fetchIDBatches(pending) { ids in
                    FetchDescriptor<Deck>(predicate: #Predicate { ids.contains($0.id) })
                }
                for row in rows { selectedDecks[row.id] = row }
                pending = Set(rows.compactMap(\.parentID)).subtracting(visited)
            }
            deckMap = LibraryIndex.deckPaths(Array(selectedDecks.values))
            let selectedTags = try fetchIDBatches(Set(selectedNotes.flatMap(\.tagIDs))) { ids in
                FetchDescriptor<Tag>(predicate: #Predicate { ids.contains($0.id) })
            }
            tagMap = Dictionary(uniqueKeysWithValues: selectedTags.map { ($0.id, $0.name) })
        } else {
            deckMap = LibraryIndex.deckPaths(try decks())
            tagMap = Dictionary(uniqueKeysWithValues: try tags().map { ($0.id, $0.name) })
        }
        return try selectedCards.sorted { $0.createdAt > $1.createdAt }.map { card in
            guard let note = noteMap[card.noteID], let kind = NoteKind(rawValue: note.type) else { throw StudyError.missingRecord }
            let content = try JSONDecoder().decode(TextContent.self, from: note.contentPayload)
            guard (1...2).contains(content.schemaVersion) else { throw StudyError.unsupportedContent }
            return NoteItem(noteID: note.id, cardID: card.id, deckID: note.deckID,
                            deckName: deckMap[note.deckID] ?? "", kind: kind,
                            content: try CardGeneration.displayed(kind: kind, content: content, variant: card.variantKey),
                            sourceContent: content, variantKey: card.variantKey,
                            responseMode: ResponseMode(rawValue: note.defaultResponseMode) ?? .mental, summary: try scheduler.summary(snapshot(card)), isSuspended: card.isSuspended, flag: marks[card.id]?.flag, hiddenUntil: marks[card.id]?.hiddenUntil, tagNames: note.tagIDs.compactMap { tagMap[$0] }, tagIDs: note.tagIDs)
        }
    }

    // Keep captured IN lists below SQLite's conservative bind-parameter limit.
    // Managed objects stay on this repository's context and main actor.
    private func fetchIDBatches<T: PersistentModel>(_ ids: Set<UUID>,
        descriptor: ([UUID]) -> FetchDescriptor<T>) throws -> [T] {
        let values = Array(ids)
        var result: [T] = []
        for start in stride(from: 0, to: values.count, by: 400) {
            let batch = Array(values[start..<min(start + 400, values.count)])
            result.append(contentsOf: try context.fetch(descriptor(batch)))
        }
        return result
    }

    func siblingCardCount(noteID: UUID) throws -> Int {
        try context.fetchCount(FetchDescriptor<StudyCard>(predicate: #Predicate { $0.noteID == noteID }))
    }

    func hasReviewedSibling(noteID: UUID) throws -> Bool {
        let siblings = try context.fetch(FetchDescriptor<StudyCard>(predicate: #Predicate { $0.noteID == noteID }))
        let scheduler = try ReviewScheduler()
        return try siblings.contains { try scheduler.summary(snapshot($0)).repetitions > 0 }
    }

    func queueCards() throws -> [QueueCard] {
        if reusingStudyQueue, let operationCards { return operationCards }
        let interval = PerformanceProbe.begin("Repository.queueCards")
        defer { PerformanceProbe.end(interval) }
        #if DEBUG
        let started = Date()
        queueProjectionCount += 1
        defer { queueProjectionSeconds += Date().timeIntervalSince(started) }
        #endif
        let scheduler = try ReviewScheduler()
        let noteDecks = Dictionary(uniqueKeysWithValues: try queueNotes().map { ($0.id, $0.deckID) })
        let paused = try pausedDeckIDs()
        let ancestors = try deckAncestorMap()
        let overrides = try options().deckLearning ?? []
        let limits = ancestors.mapValues { ids in
            Dictionary(uniqueKeysWithValues: overrides.compactMap { value -> (UUID, Int)? in
                guard ids.contains(value.deckID), let limit = value.newLimit else { return nil }
                return (value.deckID, limit)
            })
        }
        let marks = Dictionary(uniqueKeysWithValues: (try options().cardMarks ?? []).map { ($0.cardID, $0) })
        let rows = try cards()
        #if DEBUG
        queueCardRowsFetched += rows.count
        #endif
        // Compare persisted payloads rather than timestamps: Undo and rollback can
        // restore old timestamps. Keep only the current store's cards in the cache.
        var states: [UUID: (payload: Data, state: String, prediction: ReviewScheduler.PredictionState)] = [:]
        let result = try rows.map { card in
            let state: String
            let prediction: ReviewScheduler.PredictionState
            if let cached = queueStates[card.id], cached.payload == card.fsrsPayload { state = cached.state; prediction = cached.prediction }
            else {
                // Persisted state must decode successfully before any queue projection.
                // Probability fallback belongs only to the ranking step.
                prediction = try scheduler.predictionState(snapshot(card))
                state = prediction.state
                queueStateDecodeCount += 1
            }
            states[card.id] = (card.fsrsPayload, state, prediction)
            let studyPaused = noteDecks[card.noteID].map { paused.contains($0) } == true
            return QueueCard(studyPaused: studyPaused, id: card.id, state: state, due: card.dueDate, createdAt: card.createdAt,
                             suspended: card.isSuspended || studyPaused, hiddenUntil: marks[card.id]?.hiddenUntil, noteID: card.noteID, deckLimits: noteDecks[card.noteID].flatMap { limits[$0] } ?? [:])
        }
        queueStates = states
        if reusingStudyQueue { operationCards = result }
        return result
    }

    func queueLogs() throws -> [QueueLog] {
        let map = Dictionary(uniqueKeysWithValues: try cards().map { ($0.id, $0.noteID) })
        let quotas = try quotaMap()
        return try logs().map { QueueLog(cardID: $0.cardID, reviewedAt: $0.reviewedAt, wasNew: $0.wasNew, noteID: map[$0.cardID], quotaDeckIDs: quotas.usage[$0.sequence] ?? quotas.cards[$0.cardID] ?? []) }
    }
    // Queue eligibility and daily quotas only inspect this study day's logs.
    func todayQueueLogs(cards: [QueueCard], settings: StudySettings, now: Date) throws -> [QueueLog] {
        let day = StudyDay(calendar: calendar, startHour: settings.dayStartHour).interval(containing: now)
        let start = day.start, end = day.end
        let noteIDs = Dictionary(uniqueKeysWithValues: cards.compactMap { card in card.noteID.map { (card.id, $0) } })
        let rows = try context.fetch(FetchDescriptor<StudyReviewLog>(predicate: #Predicate {
            $0.reviewedAt >= start && $0.reviewedAt < end
        }))
        #if DEBUG
        historyRowsFetched += rows.count
        #endif
        let usage = Dictionary(uniqueKeysWithValues: (try options().deckNewUsage ?? []).map { ($0.sequence, $0.quotaDeckIDs) })
        // Legacy logs without a saved quota snapshot use the current deck, just
        // as quotaMap does. Fetch only cards referenced by today's missing entries.
        let missing = Set(rows.filter { usage[$0.sequence] == nil }.map(\.cardID))
        let selectedCards: [StudyCard] = try fetchQueueIDBatches(missing) { ids in
            FetchDescriptor<StudyCard>(predicate: #Predicate { ids.contains($0.id) })
        }
        let selectedNotes: [Note] = try fetchQueueIDBatches(Set(selectedCards.map(\.noteID))) { ids in
            FetchDescriptor<Note>(predicate: #Predicate { ids.contains($0.id) })
        }
        let decksByNote = Dictionary(uniqueKeysWithValues: selectedNotes.map { ($0.id, $0.deckID) })
        let ancestors = selectedCards.isEmpty ? [:] : try deckAncestorMap()
        let fallback = Dictionary(uniqueKeysWithValues: selectedCards.map {
            ($0.id, decksByNote[$0.noteID].flatMap { ancestors[$0] } ?? [])
        })
        return rows.map { QueueLog(cardID: $0.cardID, reviewedAt: $0.reviewedAt, wasNew: $0.wasNew, noteID: noteIDs[$0.cardID], quotaDeckIDs: usage[$0.sequence] ?? fallback[$0.cardID] ?? []) }
    }
    func counts(now: Date) throws -> HomeCounts {
        let cards = try queueCards(), settings = try settings()
        return try ReviewQueueBuilder(calendar: calendar).counts(cards: cards, logs: todayQueueLogs(cards: cards, settings: settings, now: now),
                                                                settings: settings, now: now)
    }

    private func fetchQueueIDBatches<T: PersistentModel>(_ ids: Set<UUID>,
        descriptor: ([UUID]) -> FetchDescriptor<T>) throws -> [T] {
        let values = Array(ids)
        var result: [T] = []
        for start in stride(from: 0, to: values.count, by: 400) {
            let batch = Array(values[start..<min(start + 400, values.count)])
            result.append(contentsOf: try context.fetch(descriptor(batch)))
        }
        return result
    }

    // A fixed number of confirmed answers provides an honest end to each study set.
    // Unlike the dynamic FSRS due queue, this count cannot grow from short-term repeats.
    private func lastReviewSequence() throws -> Int {
        var descriptor = FetchDescriptor<StudyReviewLog>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.sequence ?? 0
    }

    func sessionProgress() throws -> SessionAnswerProgress? {
        guard try session() != nil, let saved = try options().activeSessionProgress else { return nil }
        let startSequence = saved.startSequence
        let answered = try context.fetchCount(FetchDescriptor<StudyReviewLog>(
            predicate: #Predicate { $0.sequence > startSequence }))
        return SessionAnswerProgress(answered: answered, limit: saved.answerLimit)
    }

    // Use the persisted model identity, never the singleton draft key or log count.
    // Replacement sessions (including after restore) cannot revive an old link.
    func activitySessionID() throws -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try session().map { try encoder.encode($0.persistentModelID).base64EncodedString() }
    }

    func activitySnapshot(now: Date, foreground: Bool) throws -> StudyActivitySnapshot? {
        guard let draft = try session(), let id = try activitySessionID(),
              let display = try presentation(now: now, includeContinuation: false), let progress = display.sessionProgress,
              !progress.isComplete, display.emptyState?.reason != .complete else { return nil }
        let fixed = try options().activeSessionProgress?.reviewSetLimit != nil
        return StudyActivitySnapshot(sessionID: id, state: StudyActivityState(
            mode: display.mode == .new ? "新規" : display.mode == .review ? "復習" : "新規・復習",
            answered: progress.answered, total: progress.limit > 0 ? progress.limit : nil,
            fixedCards: fixed, paused: !foreground || draft.activeSince == nil || draft.cardID == nil))
    }

    // Read-only cached payloads; no additional card/history fetch per candidate.
    func widgetRankingPayloads() -> [UUID: Data] { queueStates.mapValues(\.payload) }

    // Build the queue and its preview from a single, scoped snapshot. The view
    // stores only the offer and never the next set of cards or a second draft.
    private struct SessionPool {
        let scope: LearningScope
        let response: SessionResponseMode
        let cards: [QueueCard]
        let eligible: [QueueCard]
        let settings: StudySettings
        let logs: [QueueLog]
        let now: Date
    }

    private func sessionPool(scope: LearningScope, response: SessionResponseMode, now: Date) throws -> SessionPool {
        let cards = try queueCards(), settings = try settings()
        let eligible = try responseEligibleCards(scopedQueueCards(scope, cards: cards), mode: response)
        return SessionPool(scope: scope, response: response, cards: cards, eligible: eligible,
                           settings: settings, logs: try todayQueueLogs(cards: cards, settings: settings, now: now),
                           now: now)
    }

    func start(mode: StudyMode, scope: LearningScope = LearningScope(), answerLimit: Int? = nil, responseMode: SessionResponseMode? = nil, policy: ReviewOrderPolicy = .traditional, customStudy: CustomStudyCondition? = nil, customCardIDs: [UUID]? = nil, preferredCardID: UUID? = nil, followsRecommendation: Bool = false, now: Date) throws {
        let interval = PerformanceProbe.begin("Repository.start")
        defer { PerformanceProbe.end(interval) }
        try transaction {
            let current = try options()
            guard current.customPractice == nil else { throw CustomStudyError.sessionActive }
            let existing = try session()
            if existing != nil, followsRecommendation || (customStudy == nil && current.activeSessionProgress?.customStudy != nil) {
                throw CustomStudyError.sessionActive
            }
            if let customStudy {
                guard customStudy.official, mode == .review else { throw StudyError.invalidContent }
                if let existing, existing.cardID != nil || current.activeSessionProgress?.customStudy == nil { throw CustomStudyError.sessionActive }
            }
            let normalized = try normalizedScope(customStudy?.scope ?? scope)
            let response = customStudy != nil ? SessionResponseMode.cardDefault : (responseMode ?? current.sessionResponseMode ?? .cardDefault)
            let pool = try sessionPool(scope: normalized, response: response, now: now)
            let customIDs = try customStudy.map { try customStudyPreview($0, preferredIDs: customCardIDs, now: now).cardIDs }
            try activateSession(pool, mode: mode, limit: customStudy?.limit ?? answerLimit ?? current.sessionAnswerLimit ?? 20,
                                policy: policy, preferredCardID: preferredCardID, customStudy: customStudy, customIDs: customIDs,
                                followsRecommendation: followsRecommendation && mode != .mixed && preferredCardID == nil && customStudy == nil)
        }
    }

    private func activateSession(_ pool: SessionPool, mode: StudyMode, limit: Int, policy: ReviewOrderPolicy,
                                 preferredCardID: UUID? = nil, customStudy: CustomStudyCondition?, customIDs: [UUID]?,
                                 followsRecommendation: Bool) throws {
        guard (0...500).contains(limit) else { throw StudyError.invalidContent }
        let rankingScheduler = policy == .forgettingRisk ? try? ReviewScheduler(parameters: optimizationState().activeParameters) : nil
        var available = customIDs ?? ReviewQueueBuilder(calendar: calendar).queue(
            cards: pool.eligible, logs: pool.logs, settings: pool.settings, mode: mode,
            touched: [], reviewStreak: 0, now: pool.now, policy: policy,
            retrievability: { id in
                guard let scheduler = rankingScheduler, let prediction = self.queueStates[id]?.prediction,
                      prediction.canRankReview else { self.reviewRankingFailureCount += 1; return nil }
                let value = scheduler.retrievability(prediction, now: pool.now)
                guard value.isFinite, (0...1).contains(value) else { self.reviewRankingFailureCount += 1; return nil }
                return value
            })
        guard !available.isEmpty else {
            if pool.response == .ordering { throw StudyError.noOrderingCards }
            throw StudyError.noAvailableCards
        }
        if let preferredCardID {
            guard available.contains(preferredCardID) else { throw StudyError.noAvailableCards }
            // A widget's card must be in the frozen set even if it's outside the cap.
            if mode == .review {
                available.removeAll { $0 == preferredCardID }
                available.insert(preferredCardID, at: 0)
            }
        }
        // Only now replace the draft. All changes, including its old Undo, live
        // in one transaction and roll back together on a failed first card/save.
        if let existing = try session() { context.delete(existing) }
        try setScopeInTransaction(pool.scope)
        let draft = SessionDraft(mode: mode, now: pool.now)
        context.insert(draft)
        var saved = try options()
        let setCount = limit == 0 ? available.count : min(limit, available.count)
        saved.activeSessionProgress = StudySessionProgressSnapshot(
            startSequence: try lastReviewSequence(), answerLimit: mode == .review ? setCount : limit, responseMode: pool.response,
            initialEligibleCount: available.count, reviewOrderPolicy: policy,
            reviewOrder: mode == .review ? Array(available.prefix(setCount)) : (policy == .forgettingRisk ? available : nil),
            reviewSetLimit: mode == .review ? limit : nil, customStudy: customStudy,
            followsRecommendation: followsRecommendation ? true : nil)
        try writeOptionsInTransaction(saved)
        try selectCard(preferredCardID ?? available.first, draft: draft, now: pool.now)
    }

    private func continuation(_ pool: SessionPool, mode: StudyMode, options: StudyOptions,
                              counts: HomeCounts, customIDs: [UUID]?) throws -> StudyContinuation? {
        let saved = options.activeSessionProgress
        let limit = saved?.reviewSetLimit ?? saved?.answerLimit ?? options.sessionAnswerLimit ?? 20
        let recommended = saved?.followsRecommendation == true && mode != .mixed && saved?.customStudy == nil
        let nextMode: StudyMode = recommended ? (counts.due > 0 ? .review : .new) : mode
        let count: Int
        switch nextMode {
        case .review: count = customIDs?.count ?? counts.due
        case .new: count = counts.newRemaining
        case .mixed: count = counts.due + counts.newRemaining
        }
        guard count > 0, let sessionID = try activitySessionID() else { return nil }
        let recommendation = HomeRecommendation(mode: nextMode, cardCount: count, answerLimit: limit,
                                                medianAnswerSeconds: nil, scope: pool.scope, responseMode: pool.response)
        return StudyContinuation(sessionID: sessionID, mode: nextMode, count: recommendation.estimatedAnswers,
                                 limit: limit, policy: recommended ? recommendation.policy : (saved?.reviewOrderPolicy ?? .traditional),
                                 custom: customIDs != nil)
    }

    @discardableResult
    func startAnotherSession(now: Date, expecting expected: StudyContinuation? = nil) throws -> ReviewPresentation {
        try transaction {
            guard let draft = try session(), draft.cardID == nil,
                  let mode = StudyMode(rawValue: draft.mode) else { throw StudyError.noSession }
            let originalScope = try scope(), current = try options()
            guard current.customPractice == nil, try normalizedScope(originalScope) == originalScope else {
                throw StudyError.continuationChanged
            }
            let saved = current.activeSessionProgress
            let pool = try sessionPool(scope: originalScope, response: saved?.responseMode ?? .cardDefault, now: now)
            let counts = ReviewQueueBuilder(calendar: calendar).counts(cards: pool.eligible, logs: pool.logs, settings: pool.settings, now: now)
            let customIDs = try saved?.customStudy.map { try customStudyPreview($0, now: now).cardIDs }
            guard let next = try continuation(pool, mode: mode, options: current, counts: counts, customIDs: customIDs),
                  expected == nil || expected == next else { throw StudyError.continuationChanged }
            try activateSession(pool, mode: next.mode, limit: next.limit, policy: next.policy, customStudy: saved?.customStudy, customIDs: customIDs,
                                followsRecommendation: saved?.followsRecommendation == true && mode != .mixed && saved?.customStudy == nil)
            guard let display = try presentation(now: now, cards: pool.cards), display.card != nil else {
                throw StudyError.noAvailableCards
            }
            return display
        }
    }

    func completeSession(now: Date) throws {
        try transaction {
            guard let draft = try session(), draft.cardID == nil else { throw StudyError.noSession }
            // Recheck at execution time so a newly available card cannot be discarded.
            try selectNext(draft: draft, now: now)
            guard draft.cardID == nil else { throw StudyError.noAvailableCards }
            context.delete(draft)
            for row in try context.fetch(FetchDescriptor<SessionScope>()) { context.delete(row) }
            if let row = try context.fetch(FetchDescriptor<ExtraPreferences>()).first {
                var saved = try JSONDecoder().decode(StudyOptions.self, from: row.payload)
                saved.activeSessionProgress = nil
                row.payload = try JSONEncoder().encode(saved)
            }
        }
    }
    func resume(now: Date) throws {
        try transaction {
            guard let draft = try session() else { throw StudyError.noSession }
            if let id = draft.cardID, try isStudyPaused(cardID: id) { throw StudyError.deckStudyPaused }
            let held = try draft.cardID.flatMap { try cardMark($0)?.hiddenUntil }.map { now < $0 } ?? false
            let fixedSet = try options().activeSessionProgress?.reviewSetLimit != nil
            let unavailable = try draft.cardID.map { try card($0).map { $0.isSuspended } ?? true } ?? false
            if draft.cardID == nil || held || (fixedSet && unavailable) {
                try selectNext(draft: draft, now: now)
            }
            else { draft.activeSince = now }
            try prepareOrderingDraft(draft)
        }
    }
    // Home refresh is read-only until this session actually has a next card.
    @discardableResult
    func advanceWaitingSession(now: Date, cards: [QueueCard]? = nil, active: Bool = false) throws -> Bool {
        guard let draft = try session(), draft.cardID == nil,
              let id = try nextCardIDs(draft: draft, now: now, cards: cards).first else { return false }
        try transaction {
            try selectCard(id, draft: draft, now: now)
            if !active { draft.activeSince = nil }
        }
        return true
    }
    private func nextCardIDs(draft: SessionDraft, now: Date, cards: [QueueCard]? = nil) throws -> [UUID] {
        if let progress = try sessionProgress(), progress.isComplete { return [] }
        let cards = try cards ?? queueCards(), settings = try settings()
        let saved = try options().activeSessionProgress
        let eligible = try responseEligibleCards(scopedQueueCards(scope(), cards: cards), mode: saved?.responseMode ?? .cardDefault)
        let logs = try todayQueueLogs(cards: cards, settings: settings, now: now)
        if let saved, saved.reviewSetLimit != nil, let order = saved.reviewOrder {
            return ReviewQueueBuilder(calendar: calendar).queue(
                cards: eligible, logs: logs, settings: settings, mode: .review,
                touched: Set(draft.touchedCardIDs), reviewStreak: 0, now: now, fixedReviewOrder: order)
        }
        return ReviewQueueBuilder(calendar: calendar).queue(
            cards: eligible, logs: logs, settings: settings,
            mode: StudyMode(rawValue: draft.mode) ?? .review, touched: Set(draft.touchedCardIDs),
            reviewStreak: draft.reviewStreak, now: now,
            policy: saved?.reviewOrderPolicy ?? .traditional,
            reviewOrder: saved?.reviewOrder)
    }
    func selectNext(draft: SessionDraft, now: Date) throws {
        try selectCard(nextCardIDs(draft: draft, now: now).first, draft: draft, now: now)
    }
    private func selectCard(_ id: UUID?, draft: SessionDraft, now: Date) throws {
        draft.cardID = id; try clearOrderingDraft(); draft.typedDraft = ""; draft.answerRevealed = false
        draft.elapsedMs = 0; draft.updatedAt = now
        draft.activeSince = draft.cardID == nil ? nil : now
        if let id = draft.cardID, let item = try noteItems(cardID: id).first {
            draft.answerMode = try (options().activeSessionProgress?.responseMode?.override ?? item.responseMode).rawValue
            try prepareOrderingDraft(draft)
        }
    }
    func updateDraft(mode: ResponseMode? = nil, text: String? = nil, revealed: Bool? = nil, now: Date) throws {
        try transaction {
            guard let draft = try session() else { throw StudyError.noSession }
            if let mode { draft.answerMode = mode.rawValue }
            if let text { draft.typedDraft = text }
            try prepareOrderingDraft(draft)
            if let revealed {
                draft.answerRevealed = revealed
                if revealed { try markOrderingAnswerShown() }
            }
            draft.updatedAt = now
        }
    }
    func setSessionActive(_ active: Bool, now: Date) throws {
        try transaction {
            guard let draft = try session() else { return }
            if let since = draft.activeSince {
                draft.elapsedMs += max(0, Int(now.timeIntervalSince(since) * 1000))
            }
            let paused = try draft.cardID.map { try isStudyPaused(cardID: $0) } ?? false
            draft.activeSince = active && draft.cardID != nil && !paused ? now : nil
            draft.updatedAt = now
        }
    }

    func grade(_ grade: ReviewGrade, now: Date) throws {
        var events: [AchievementEvent] = []
        let interval = PerformanceProbe.begin("Repository.grade")
        defer { PerformanceProbe.end(interval) }
        try transaction {
            guard let draft = try session(), let cardID = draft.cardID, draft.answerRevealed,
                  let card = try card(cardID), !card.isSuspended,
                  !(try cardMark(cardID)?.hiddenUntil.map { now < $0 } ?? false) else {
                throw StudyError.noSession
            }
            let progressBefore = try sessionProgress()
            guard let note = try note(card.noteID) else { throw StudyError.missingRecord }
            guard try !pausedDeckIDs().contains(note.deckID) else { throw StudyError.deckStudyPaused }
            let scheduler = try ReviewScheduler(desiredRetention: deckRetention(note.deckID), parameters: optimizationState().activeParameters)
            let before = try snapshot(card)
            let summary = try scheduler.summary(before)
            if summary.state == "new" {
                let ancestors = Set(try deckAncestors(note.deckID))
                let overrides = try options().deckLearning ?? []
                let limits = Dictionary(uniqueKeysWithValues: overrides.compactMap { value -> (UUID, Int)? in
                    guard ancestors.contains(value.deckID), let limit = value.newLimit else { return nil }
                    return (value.deckID, limit)
                })
                let single = QueueCard(id: card.id, state: summary.state, due: card.dueDate,
                                       createdAt: card.createdAt, suspended: card.isSuspended,
                                       hiddenUntil: try cardMark(card.id)?.hiddenUntil, noteID: note.id, deckLimits: limits)
                let settings = try settings()
                let logs = try todayQueueLogs(cards: [single], settings: settings, now: now)
                // Today's sibling IDs must be resolved even though this check only
                // projects the evaluated card. They may lie outside the single DTO.
                let noteID = note.id
                let siblingIDs = settings.siblingBuryEnabled && !logs.isEmpty
                    ? Set(try context.fetch(FetchDescriptor<StudyCard>(predicate: #Predicate { $0.noteID == noteID })).map(\.id)) : []
                let quotaLogs = logs.map { log in
                    var value = log
                    if siblingIDs.contains(log.cardID) { value.noteID = note.id }
                    return value
                }
                let available = ReviewQueueBuilder(calendar: calendar).counts(cards: [single], logs: quotaLogs, settings: settings, now: now)
                guard available.newRemaining > 0 else { throw StudyError.newLimitReached }
            }
            let achievementBefore = try todayAchievementCardIDs(now: now)
            let transition = try scheduler.review(before, grade: grade, now: now)
            let after = try JSONEncoder().encode(transition.after)
            let duration = draft.elapsedMs + (draft.activeSince.map { max(0, Int(now.timeIntervalSince($0) * 1000)) } ?? 0)
            var responseMode = ResponseMode(rawValue: draft.answerMode) ?? .mental
            if responseMode == .ordering, let item = try noteItems(cardID: cardID).first,
               OrderingAnswer.reason(kind: item.kind, answer: item.content.answer) != nil { responseMode = .mental }
            let log = StudyReviewLog(card: card, transition: transition, before: card.fsrsPayload, after: after,
                                     mode: responseMode,
                                     durationMs: duration, wasNew: summary.state == "new",
                                     sequence: try lastReviewSequence() + 1)
            context.insert(log)
            try pruneTypedAnswersInTransaction(now: now)
            if responseMode == .typing, try options().typedAnswerPolicy?.enabled == true,
               let item = try noteItems(cardID: card.id).first {
                let answer = TypedAnswerRecord(id: log.id, cardID: card.id, reviewedAt: log.reviewedAt, grade: log.grade,
                                              question: item.content.question, answer: draft.typedDraft, modelAnswer: item.content.answer)
                context.insert(try SavedTypedAnswer(answer))
            }
            if summary.state == "new" {
                var saved = try options()
                var usage = saved.deckNewUsage ?? []
                usage.append(DeckNewUsage(sequence: log.sequence, cardID: card.id, quotaDeckIDs: try deckAncestors(note.deckID)))
                saved.deckNewUsage = usage
                try writeOptionsInTransaction(saved)
            }
            card.fsrsPayload = after; card.dueDate = try scheduler.summary(transition.after).dueDate
            card.updatedAt = now
            events = try recordAchievementsInTransaction(log: log, previousToday: achievementBefore,
                before: summary, after: scheduler.summary(transition.after), now: now)
            draft.undoLogID = log.id
            if !draft.touchedCardIDs.contains(card.id) { draft.touchedCardIDs.append(card.id) }
            if summary.state == "new" { draft.reviewStreak = 0 }
            else if summary.state == "review" { draft.reviewStreak += 1 }
            if let progress = progressBefore, progress.limit > 0,
               progress.answered + 1 >= progress.limit {
                // Keep the final evaluation undoable until the user confirms completion.
                try selectCard(nil, draft: draft, now: now)
            } else {
                try selectNext(draft: draft, now: now)
            }
        }
        if !events.isEmpty {
            NotificationCenter.default.post(name: .studyAchievementEventsAvailable, object: self,
                                            userInfo: ["events": events])
        }
    }

    private func latestReviewLog() throws -> StudyReviewLog? {
        var fetch = FetchDescriptor<StudyReviewLog>(sortBy: [SortDescriptor(\.sequence, order: .reverse)])
        fetch.fetchLimit = 1
        return try context.fetch(fetch).first
    }

    func undo(now: Date) throws {
        let interval = PerformanceProbe.begin("Repository.undo")
        defer { PerformanceProbe.end(interval) }
        try transaction {
            guard let draft = try session(), let logID = draft.undoLogID,
                  let latest = try latestReviewLog(), latest.id == logID,
                  let card = try card(latest.cardID),
                  card.fsrsPayload == latest.fsrsAfter else { throw StudyError.cannotUndo }
            let before = try JSONDecoder().decode(SchedulerSnapshot.self, from: latest.fsrsBefore)
            card.fsrsPayload = latest.fsrsBefore
            card.dueDate = try ReviewScheduler().summary(before).dueDate
            card.updatedAt = latest.previousUpdatedAt
            draft.cardID = card.id; draft.answerMode = latest.responseMode
            try clearOrderingDraft(); draft.typedDraft = ""; draft.answerRevealed = false; draft.undoLogID = nil
            draft.elapsedMs = 0; draft.activeSince = now; draft.updatedAt = now
            draft.reviewStreak = 0
            try prepareOrderingDraft(draft)
            let fixedSet = try options().activeSessionProgress?.reviewSetLimit != nil
            if latest.wasNew || fixedSet {
                draft.touchedCardIDs.removeAll { $0 == card.id }
            }
            if let answer = try context.fetch(FetchDescriptor<SavedTypedAnswer>(predicate: #Predicate { $0.id == logID })).first { context.delete(answer) }
            var saved = try options()
            saved.deckNewUsage?.removeAll { $0.sequence == latest.sequence }
            saved.achievements?.removeAll { $0.sourceLogID == latest.id && $0.displayedAt == nil }
            try writeOptionsInTransaction(saved)
            context.delete(latest)
            // Undo restores the evaluation, while independent holds remain in force.
            let held = try cardMark(card.id)?.hiddenUntil.map { now < $0 } ?? false
            if try isStudyPaused(cardID: card.id) { draft.activeSince = nil }
            else if card.isSuspended || held {
                try selectNext(draft: draft, now: now)
            }
        }
    }

    func presentation(now: Date, cards: [QueueCard]? = nil, logs: [QueueLog]? = nil,
                      includeContinuation: Bool = true) throws -> ReviewPresentation? {
        guard let draft = try session() else { return nil }
        let all = try cards ?? queueCards(), sessionScope = try scope()
        let preferences = try options(), progress = preferences.activeSessionProgress
        let mode = StudyMode(rawValue: draft.mode) ?? .review
        let item = try draft.cardID.flatMap { id in
            try all.first(where: { $0.id == id })?.studyPaused == true ? nil : noteItems(cardID: id).first
        }
        let scoped = try scopedQueueCards(sessionScope, cards: all)
        let response = progress?.responseMode ?? .cardDefault
        let eligible = try responseEligibleCards(scoped, mode: response)
        let short = eligible.filter {
            !$0.suspended && !$0.isHidden(at: now) && ($0.state == "learning" || $0.state == "relearning") && $0.due > now
                && (mode != .new || progress?.followsRecommendation == true || draft.touchedCardIDs.contains($0.id))
        }.map(\.due).min()
        let requested = ResponseMode(rawValue: draft.answerMode) ?? .mental
        let ordering = try item.flatMap { try orderingDraft(for: $0) }
        let reason = requested == .ordering ? item.flatMap {
            OrderingAnswer.reason(kind: $0.kind, answer: $0.content.answer) ?? (ordering == nil ? OrderingError.invalidDraft.localizedDescription : nil)
        } : nil
        let sessionAnswerProgress = try sessionProgress()
        let visibleAnswerTotal = sessionAnswerProgress.flatMap { $0.limit > 0 ? $0.limit : nil }
        var state: ReviewEmptyState?
        if item == nil {
            let settings = try settings()
            let pool = SessionPool(scope: sessionScope, response: response, cards: all, eligible: eligible, settings: settings,
                                   logs: try logs ?? todayQueueLogs(cards: all, settings: settings, now: now), now: now)
            let counts = ReviewQueueBuilder(calendar: calendar).counts(cards: eligible, logs: pool.logs, settings: settings, now: now)
            var empty = emptyState(draft: draft, mode: mode, short: short, pool: pool, counts: counts,
                                   hasScopedCards: !scoped.isEmpty, sessionCount: sessionAnswerProgress,
                                   fixedReviewSet: progress?.reviewSetLimit != nil)
            if includeContinuation, draft.cardID == nil, empty.reason != .retry {
                let customIDs = try progress?.customStudy.map { try customStudyPreview($0, now: now).cardIDs }
                empty.continuation = try continuation(pool, mode: mode, options: preferences, counts: counts, customIDs: customIDs)
                let day = StudyDay(calendar: calendar, startHour: settings.dayStartHour).interval(containing: now)
                let nextDue = eligible.lazy.filter {
                    !$0.suspended && !$0.isHidden(at: now) && $0.state != "new" && $0.due > now
                }.map(\.due).min()
                empty.nextRefresh = min(nextDue ?? day.end, day.end)
                if empty.continuation == nil, progress?.customStudy == nil,
                   mode != .review || progress?.followsRecommendation == true,
                   counts.eligibleNew > 0 && counts.newRemaining == 0 {
                    let used = Set(pool.logs.filter { $0.wasNew && day.start <= $0.reviewedAt && $0.reviewedAt < day.end }.map(\.cardID)).count
                    empty.deckLimitReached = used < settings.dailyNewLimit
                    if !empty.suggestsSettings {
                        empty.suggestsSettings = true
                        empty.message += empty.deckLimitReached ? "デッキまたは親デッキの新規上限に達しました。" : "今日の新規上限（\(settings.dailyNewLimit)枚）に達しました。"
                    }
                }
            }
            state = empty
        }
        return ReviewPresentation(card: item, scope: sessionScope, isCustomStudy: progress?.customStudy != nil, mode: mode,
                                  responseMode: requested == .ordering && reason != nil ? .mental : requested,
                                  typedDraft: draft.typedDraft, answerRevealed: draft.answerRevealed,
                                  canUndo: draft.undoLogID != nil, nextShortDue: short,
                                  ordering: ordering, orderingUnavailable: reason,
                                  emptyState: state,
                                  sessionProgress: sessionAnswerProgress, visibleAnswerTotal: visibleAnswerTotal,
                                  sessionProgressUsesCards: progress?.reviewSetLimit != nil)
    }
    private func emptyState(draft: SessionDraft, mode: StudyMode, short: Date?, pool: SessionPool, counts: HomeCounts,
                            hasScopedCards: Bool, sessionCount: SessionAnswerProgress?, fixedReviewSet: Bool) -> ReviewEmptyState {
        if let progress = sessionCount, progress.isComplete {
            let title = fixedReviewSet ? "今回の\(progress.limit)枚を完了しました" : "上限の\(progress.limit)回答に達しました"
            return ReviewEmptyState(reason: .complete, title: title,
                                    message: "今回の対象への回答を終えました。復習予定は保存されています。短期復習は期限到来後の次の学習で出題されます。")
        }
        if fixedReviewSet {
            return ReviewEmptyState(reason: .complete, title: "今回はここまで",
                                    message: "\(sessionCount?.answered ?? 0)枚の学習を終えました。開始時に選んだ残りのカードは現在出題できません。復習予定は保存されています。")
        }
        let cards = pool.eligible, logs = pool.logs, settings = pool.settings, now = pool.now
        let builder = ReviewQueueBuilder(calendar: calendar)
        let queue = builder.queue(cards: cards, logs: logs, settings: settings, mode: mode,
                                  touched: Set(draft.touchedCardIDs), reviewStreak: draft.reviewStreak, now: now)
        guard draft.cardID == nil, queue.isEmpty else {
            return ReviewEmptyState(reason: .retry, title: "出題を確認してください", message: "学習状態を再取得してください。", canRetry: true)
        }
        if pool.response == .ordering && cards.isEmpty && hasScopedCards {
            return ReviewEmptyState(reason: .noTargets, title: "並び替えに対応するカードがありません",
                                    message: "英文の一問一答・記述式カードが対象です。ホームの「1回の学習」で回答形式を変更するか、学習対象を変更してください。", suggestsScopeChange: true)
        }
        let limit = mode != .review && counts.eligibleNew > 0 && counts.newRemaining == 0
        let global = builder.counts(cards: pool.cards, logs: logs, settings: settings, now: now)
        let day = StudyDay(calendar: calendar, startHour: settings.dayStartHour).interval(containing: now)
        let globalUsed = Set(logs.filter { $0.wasNew && $0.reviewedAt >= day.start && $0.reviewedAt < day.end }.map(\.cardID)).count
        let capMessage = counts.eligibleNew > 0 && globalUsed < settings.dailyNewLimit ? "デッキまたは親デッキの新規上限に達しました。ライブラリのデッキ行の「…」→「デッキを編集」で確認できます。" : "今日の新規学習は上限（\(settings.dailyNewLimit)枚）に達しました。設定 > 学習で変更できます。"
        let remaining = "未学習カードはあと\(global.totalNew)枚（全デッキ・停止中を除く）。現在の学習対象内は\(counts.totalNew)枚です。"
        if short != nil {
            return ReviewEmptyState(reason: .waiting, title: "今出題できるカードはありません",
                                    message: "期限が来ると自動で出題を再確認します。このセッションで続けるか、今回はここまでにできます。" + (limit ? capMessage + remaining : ""),
                                    suggestsSettings: limit, canRetry: true)
        }
        if limit {
            return ReviewEmptyState(reason: .newLimit, title: "今日の新規学習は上限です",
                                    message: capMessage + remaining + "学習日の切替は\(settings.dayStartHour)時です。", suggestsSettings: true, canRetry: true)
        }
        // Match queue()'s mode membership before asking why eligible cards are blocked.
        // In .new, touching a card does not make its long-term review state eligible.
        guard cards.allSatisfy({ ["new", "learning", "relearning", "review"].contains($0.state) }) else {
            return ReviewEmptyState(reason: .retry, title: "出題を確認してください",
                                    message: "学習対象の状態を確認できません。出題を再確認してください。", canRetry: true)
        }
        let touched = Set(draft.touchedCardIDs)
        let relevant = cards.filter { card in
            switch mode {
            case .review: return card.state != "new"
            case .new: return card.state == "new" || (["learning", "relearning"].contains(card.state) && touched.contains(card.id))
            case .mixed: return true
            }
        }
        func available(_ candidates: [QueueCard], with options: StudySettings) -> Bool {
            !builder.queue(cards: candidates, logs: logs, settings: options, mode: mode,
                           touched: touched, reviewStreak: draft.reviewStreak, now: now).isEmpty
        }
        let withoutManualHolds = cards.map { card -> QueueCard in
            var card = card; card.hiddenUntil = nil; return card
        }
        if available(withoutManualHolds, with: settings) {
            return ReviewEmptyState(reason: .held, title: "今日は表示しないカードがあります",
                                    message: "次の学習日に出題対象へ戻ります。ライブラリのカード詳細で今日の出題対象に戻せます。", suggestsScopeChange: true, canRetry: true)
        }
        // Prove suppression is blocking this mode's queue. Due alone is not proof.
        var unburied = settings; unburied.siblingBuryEnabled = false
        if settings.siblingBuryEnabled && available(cards, with: unburied) {
            return ReviewEmptyState(reason: .siblings, title: "兄弟カードの同日抑制で待機中です",
                                    message: "同じノートのカードは次の学習日に出題できます。学習日の切替は\(settings.dayStartHour)時です。", suggestsScopeChange: true, canRetry: true)
        }
        let unsuspended = cards.map {
            QueueCard(id: $0.id, state: $0.state, due: $0.due, createdAt: $0.createdAt, suspended: false, hiddenUntil: $0.hiddenUntil, noteID: $0.noteID)
        }
        if (!relevant.isEmpty && relevant.allSatisfy(\.suspended)) || available(unsuspended, with: settings) {
            return ReviewEmptyState(reason: .suspended, title: "対象のカードは停止中です",
                                    message: "ライブラリで停止を解除できます。", suggestsScopeChange: true)
        }
        // Multiple blocking rules or an unexplained queue mismatch cannot establish
        // one cause. Keep retry available rather than claiming siblings/completion.
        if relevant.contains(where: { $0.state == "new" || $0.due <= now }) {
            return ReviewEmptyState(reason: .retry, title: "今出題できるカードはありません",
                                    message: "複数の出題条件により対象外になっている可能性があります。設定や学習対象を確認して、出題を再確認してください。",
                                    suggestsScopeChange: true, canRetry: true)
        }
        if mode == .new && cards.contains(where: { !$0.suspended && $0.state == "review" && $0.due <= now }) {
            return ReviewEmptyState(reason: .modeExcluded, title: "今回の新規学習は完了しました",
                                    message: "復習期限に達したカードは「復習する」から学習できます。このセッションでは長期の復習カードを出題しません。", suggestsScopeChange: true)
        }
        if let next = relevant.filter({ !$0.suspended && !touched.contains($0.id) && $0.due > now }).map(\.due).min() {
            return ReviewEmptyState(reason: .reviewWaiting, title: "現在復習できるカードはありません",
                                    message: "次の復習予定: \(next.formatted(date: .abbreviated, time: .shortened))。期限到来後にホームから学習できます。", canRetry: true)
        }
        if relevant.isEmpty && !cards.contains(where: { touched.contains($0.id) }) {
            if cards.isEmpty {
                return ReviewEmptyState(reason: .noTargets, title: "学習対象にカードがありません",
                                        message: "ホームでデッキ・タグなどの学習対象を確認できます。", suggestsScopeChange: true)
            }
            return ReviewEmptyState(reason: .modeExcluded, title: "このモードの学習対象にカードがありません",
                                    message: mode == .review ? "未学習カードは「新しく覚える」から学習できます。" : "復習カードは「復習する」から学習できます。新規学習で続ける短期復習は、このセッションで学んだカードだけです。",
                                    suggestsScopeChange: true)
        }
        if let progress = sessionCount, progress.limit > 0, !progress.isComplete {
            return ReviewEmptyState(reason: .complete, title: "今回はここまで",
                                    message: "\(progress.answered)回答を記録しました。現在、この条件で追加出題できるカードはありません。次回の復習は期限到来後に始められます。")
        }
        return ReviewEmptyState(reason: .complete, title: "今回の学習は完了しました",
                                message: mode == .new ? "今回出題できる新規カードの学習を終えました。今後の復習は期限到来後にホームから始められます。" : "現在復習できるカードはありません。今後の復習は期限到来後にホームから始められます。")
    }

}


extension StudyRepository {
    func achievementProgress(now: Date) throws -> AchievementProgress {
        try AchievementProgress.calculate(logs: logs().filter { ReviewGrade(rawValue: $0.grade) != nil }
            .map { ($0.cardID, $0.reviewedAt) }, now: now, calendar: calendar, startHour: settings().dayStartHour)
    }

    private func todayAchievementCardIDs(now: Date) throws -> Set<UUID> {
        let interval = StudyDay(calendar: calendar, startHour: try settings().dayStartHour).interval(containing: now)
        let start = interval.start, end = interval.end
        return Set(try context.fetch(FetchDescriptor<StudyReviewLog>(predicate: #Predicate {
            $0.reviewedAt >= start && $0.reviewedAt < end && $0.reviewedAt <= now
        })).filter { ReviewGrade(rawValue: $0.grade) != nil }.map(\.cardID))
    }

    // First rating of a day only: probe occupied days, never load the whole history
    // into the synchronous grade/queue hot path.
    private func consecutiveAchievementDays(now: Date, startHour: Int) throws -> Int {
        let day = StudyDay(calendar: calendar, startHour: startHour)
        var interval = day.interval(containing: now), count = 0
        while true {
            let start = interval.start, end = interval.end
            var fetch = FetchDescriptor<StudyReviewLog>(predicate: #Predicate {
                $0.reviewedAt >= start && $0.reviewedAt < end && $0.reviewedAt <= now && $0.grade >= 1 && $0.grade <= 4
            })
            fetch.fetchLimit = 1
            guard try !context.fetch(fetch).isEmpty else { return count }
            count += 1
            interval = day.interval(containing: calendar.date(byAdding: .day, value: -1, to: interval.start)!)
        }
    }

    func matureCardCount() throws -> Int {
        let scheduler = try ReviewScheduler()
        return try cards().filter { card in
            let summary = try scheduler.summary(snapshot(card))
            return MatureCards.contains(state: summary.state, stability: summary.stability, suspended: card.isSuspended)
        }.count
    }

    private func recordAchievementsInTransaction(log: StudyReviewLog, previousToday: Set<UUID>,
                                                 before: ScheduleSummary, after: ScheduleSummary, now: Date) throws -> [AchievementEvent] {
        let settings = try settings()
        var saved = try options()
        var records = saved.achievements ?? []
        let existingIDs = Set(records.map(\.id))
        let day = AchievementProgress.dayKey(now, calendar: calendar, startHour: settings.dayStartHour)
        func append(_ kind: AchievementKind, threshold: Int, value: Int) {
            // Daily achievements have one identity regardless of goal changes or Undo.
            // A mature threshold is once per lifetime, across all study days.
            let id = kind == .matureMilestone ? "mature:\(threshold)" : "\(day):\(kind.rawValue)"
            guard !records.contains(where: { $0.id == id }) else { return }
            records.append(AchievementRecord(id: id, kind: kind, studyDay: day, threshold: threshold,
                value: value, occurredAt: now, sourceLogID: log.id,
                timeZoneID: calendar.timeZone.identifier, startHour: settings.dayStartHour))
        }
        if previousToday.isEmpty {
            let streak = try consecutiveAchievementDays(now: now, startHour: settings.dayStartHour)
            append(.firstStudyToday, threshold: 1, value: 1)
            append(.streakAdvanced, threshold: AchievementProgress.streakMilestones.contains(streak) ? streak : 0,
                   value: streak)
        }
        let unique = previousToday.union([log.cardID]).count
        if let goal = settings.dailyGoal, goal > 0, unique >= goal {
            append(.dailyGoalReached, threshold: goal, value: unique)
        }
        if !MatureCards.contains(state: before.state, stability: before.stability, suspended: false),
           MatureCards.contains(state: after.state, stability: after.stability, suspended: false) {
            let count = try matureCardCount()
            var baseline = Set(saved.matureAchievementBaseline ?? [])
            // Imported/already mature cards do not create retrospective events.
            baseline.formUnion(AchievementProgress.matureMilestones.filter { $0 <= count - 1 })
            for threshold in AchievementProgress.matureMilestones where !baseline.contains(threshold) && count - 1 < threshold && count >= threshold {
                append(.matureMilestone, threshold: threshold, value: count)
            }
            saved.matureAchievementBaseline = baseline.sorted()
        }
        saved.achievements = records
        try writeOptionsInTransaction(saved)
        return records.filter { !existingIDs.contains($0.id) }.map { AchievementEvent(record: $0) }
    }

    // Read/reconcile after imports, deletes, restore and relaunch, without creating events.
    // Shown records stay as historical receipts; current progress always comes from logs.
    func achievementHistory() throws -> [AchievementRecord] {
        let records = try options().achievements ?? []
        guard !records.isEmpty else { return [] }
        let history = try logs().filter { ReviewGrade(rawValue: $0.grade) != nil }
        let ids = Set(history.map(\.id))
        var mature: Int?
        return try records.filter { record in
            if record.displayedAt != nil { return true }
            guard ids.contains(record.sourceLogID) else { return false }
            if record.kind == .matureMilestone {
                if mature == nil { mature = try matureCardCount() }
                return mature! >= record.threshold
            }
            var eventCalendar = calendar
            eventCalendar.timeZone = TimeZone(identifier: record.timeZoneID) ?? calendar.timeZone
            let progress = AchievementProgress.calculate(logs: history.map { ($0.cardID, $0.reviewedAt) },
                now: record.occurredAt, calendar: eventCalendar, startHour: record.startHour)
            switch record.kind {
            case .firstStudyToday: return progress.studiedToday
            case .streakAdvanced: return progress.studiedToday && progress.currentStreak >= record.value
            case .dailyGoalReached: return progress.uniqueCardsToday >= record.threshold
            case .matureMilestone: return false
            }
        }.sorted { $0.occurredAt > $1.occurredAt }
    }

    func pendingAchievementEvents() throws -> [AchievementEvent] {
        try achievementHistory().filter { $0.displayedAt == nil }.reversed().map { AchievementEvent(record: $0) }
    }

    // Returns nil on duplicate delivery. Save failure throws and leaves it available.
    func claimAchievementEvent(id: String, now: Date) throws -> AchievementEvent? {
        try transaction {
            guard let event = try pendingAchievementEvents().first(where: { $0.id == id }) else { return nil }
            var saved = try options()
            guard let index = saved.achievements?.firstIndex(where: { $0.id == id }) else { return nil }
            saved.achievements![index].displayedAt = now
            try writeOptionsInTransaction(saved)
            return event
        }
    }
}


extension StudyRepository {
    func customStudyPreview(_ condition: CustomStudyCondition, preferredIDs: [UUID]? = nil, now: Date) throws -> CustomStudyPreview {
        let interval = PerformanceProbe.begin("CustomStudy.preview")
        defer { PerformanceProbe.end(interval) }
        guard condition.valid else { throw StudyError.invalidContent }
        let deckIDs = Set(try decks().map(\.id)), tagIDs = Set(try tags().map(\.id))
        if condition.scope.deckID.map({ !deckIDs.contains($0) }) == true
            || !Set(condition.scope.tagIDs).isSubset(of: tagIDs) {
            return CustomStudyPreview(message: "選択したデッキまたはタグが削除されています。条件を選び直してください。")
        }
        let settings = try settings(), snapshot = try customStudyCandidates(settings: settings, now: now)
        let all = snapshot.cards, siblings = snapshot.siblings
        var candidates = try scopedQueueCards(condition.scope, cards: all).filter { card in
            guard !card.suspended, !card.isHidden(at: now) else { return false }
            if settings.siblingBuryEnabled, siblings.hasReviewedSibling(of: card) { return false }
            return !condition.official || (card.state != "new" && card.due <= now)
        }
        switch condition.criterion {
        case .todayAgain:
            let day = StudyDay(calendar: calendar, startHour: settings.dayStartHour).interval(containing: now)
            let start = day.start
            let ids = Set(try context.fetch(FetchDescriptor<StudyReviewLog>(predicate: #Predicate {
                $0.reviewedAt >= start && $0.reviewedAt <= now && $0.grade == 1
            })).map(\.cardID))
            candidates = candidates.filter { ids.contains($0.id) }.sorted { $0.due < $1.due }
        case .lowRecall:
            let scheduler = try ReviewScheduler(parameters: optimizationState().activeParameters)
            let scores = Dictionary(uniqueKeysWithValues: candidates.compactMap { card -> (UUID, Double)? in
                guard let state = queueStates[card.id]?.prediction, state.canRankReview else { return nil }
                let probability = scheduler.retrievability(state, now: now)
                guard probability.isFinite, probability >= 0, probability < 0.9 else { return nil }
                return (card.id, probability)
            })
            candidates = candidates.filter { scores[$0.id] != nil }.sorted {
                scores[$0.id]! == scores[$1.id]! ? $0.id.uuidString < $1.id.uuidString : scores[$0.id]! < scores[$1.id]!
            }
        case .due: candidates = candidates.filter { $0.state != "new" && $0.due <= now }.sorted { $0.due < $1.due }
        case .soon:
            let end = calendar.date(byAdding: .day, value: 7, to: now)!
            candidates = candidates.filter { $0.state != "new" && $0.due > now && $0.due <= end }.sorted { $0.due < $1.due }
        case .random: candidates.shuffle()
        }
        if let preferredIDs {
            guard Set(preferredIDs).count == preferredIDs.count else { throw StudyError.invalidContent }
            let ranks = Dictionary(uniqueKeysWithValues: preferredIDs.enumerated().map { ($0.element, $0.offset) })
            candidates = candidates.filter { ranks[$0.id] != nil }.sorted { ranks[$0.id]! < ranks[$1.id]! }
        }
        var notes = Set<UUID>()
        let selected = candidates.filter { card in
            guard settings.siblingBuryEnabled, let noteID = card.noteID else { return true }
            return notes.insert(noteID).inserted
        }
        let ids = Array(selected.prefix(condition.limit == 0 ? selected.count : condition.limit).map(\.id))
        return CustomStudyPreview(cardIDs: ids, message: ids.isEmpty ? "対象がありません。デッキ・タグ・出題条件を変更してください。停止・一時非表示・兄弟カード抑制も適用されます。正式復習は期限到来カードのみです。" : nil)
    }
    func saveCustomPreset(_ preset: CustomStudyPreset) throws {
        guard preset.condition.valid, !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StudyError.invalidContent }
        var saved = try options()
        var presets = saved.customStudyPresets ?? []
        if let index = presets.firstIndex(where: { $0.id == preset.id }) { presets[index] = preset }
        else { presets.append(preset) }
        saved.customStudyPresets = presets
        try updateOptions(saved)
    }
    func deleteCustomPreset(_ id: UUID) throws {
        var saved = try options(); saved.customStudyPresets?.removeAll { $0.id == id }; try updateOptions(saved)
    }
    func startCustomPractice(_ condition: CustomStudyCondition, ids: [UUID], now: Date) throws {
        guard !condition.official, condition.valid, try session() == nil,
              try options().customPractice == nil else { throw CustomStudyError.sessionActive }
        // Revalidate safety at start, keeping the exact preview order (including random).
        let available = try customStudyPreview(condition, preferredIDs: ids, now: now)
        let eligible = Set(available.cardIDs)
        let selected = ids.filter { eligible.contains($0) }
        guard !selected.isEmpty, Set(selected).count == selected.count else { throw StudyError.noAvailableCards }
        try writeCustomPractice(CustomPracticeProgress(condition: condition, cardIDs: selected))
    }
    func customPracticeCard(now: Date) throws -> NoteItem? {
        let interval = PerformanceProbe.begin("CustomStudy.practiceCard")
        defer { PerformanceProbe.end(interval) }
        guard let progress = try options().customPractice, progress.valid else { return nil }
        let settings = try settings(), snapshot = try customStudyCandidates(settings: settings, now: now)
        let answeredNotes = Set(progress.cardIDs.prefix(progress.index).compactMap { snapshot.cardsByID[$0]?.noteID })
        let eligible = Set(progress.cardIDs.dropFirst(progress.index).filter { id in
            guard let card = snapshot.cardsByID[id], !card.suspended, !card.isHidden(at: now) else { return false }
            return !settings.siblingBuryEnabled || (!snapshot.siblings.hasReviewedSibling(of: card)
                && !(card.noteID.map { answeredNotes.contains($0) } ?? false))
        })
        var updated = progress
        while updated.index < updated.cardIDs.count, !eligible.contains(updated.cardIDs[updated.index]) {
            updated.index += 1; updated.revealed = false
        }
        if updated != progress { try writeCustomPractice(updated) }
        guard updated.index < updated.cardIDs.count else { return nil }
        return try noteItems(cardID: updated.cardIDs[updated.index]).first
    }
    func advanceCustomPractice(revealOnly: Bool, now: Date) throws {
        guard try customPracticeCard(now: now) != nil else { return }
        guard var progress = try options().customPractice else { return }
        if revealOnly { progress.revealed = true }
        else if progress.revealed { progress.index += 1; progress.revealed = false }
        try writeCustomPractice(progress)
    }
    func finishCustomPractice() throws {
        try writeCustomPractice(nil)
    }
    private func writeCustomPractice(_ progress: CustomPracticeProgress?) throws {
        try transaction(preservingCustomStudyCache: true) {
            var saved = try options()
            saved.customPractice = progress
            try writeOptionsInTransaction(saved)
        }
    }
    // Prewarm the read-only history on its own actor/context. Managed models never cross actors.
    func prepareCustomStudyCandidates(now: Date) async throws {
        try Task.checkCancellation()
        let settings = try settings()
        let day = StudyDay(calendar: calendar, startHour: settings.dayStartHour).interval(containing: now)
        if !context.hasChanges, customStudyCache?.day == day { return }
        customStudyCache = nil
        guard !context.hasChanges else { throw CustomStudyError.dataChanged }
        let revision = mutationRevision
        // Yield to the reader before projecting cards so first Form layout and
        // the main-actor projection do not occupy the same uninterrupted UI turn.
        let reviewedIDs = try await CustomStudyHistoryReader(container: context.container).cardIDs(day: day)
        try Task.checkCancellation()
        guard revision == mutationRevision, !context.hasChanges else { throw CustomStudyError.dataChanged }
        let cards = try queueCards()
        let byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        let siblings = CustomStudySiblingIndex(cardIDs: reviewedIDs, cards: byID)
        customStudyCache = CustomStudyCandidateSnapshot(day: day, cards: cards, cardsByID: byID, siblings: siblings)
        customStudyIndexBuildCount += 1
    }
    private func customStudyCandidates(settings: StudySettings, now: Date) throws -> CustomStudyCandidateSnapshot {
        let day = StudyDay(calendar: calendar, startHour: settings.dayStartHour).interval(containing: now)
        if !context.hasChanges, let cached = customStudyCache, cached.day == day { return cached }
        customStudyCache = nil
        let cards = try queueCards(), start = day.start, end = day.end
        let byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        // Sibling eligibility needs IDs only, never FSRS payloads or quota backfills.
        var fetch = FetchDescriptor<StudyReviewLog>(predicate: #Predicate { $0.reviewedAt >= start && $0.reviewedAt < end })
        fetch.propertiesToFetch = [\.cardID]
        let siblings = CustomStudySiblingIndex(cardIDs: try context.fetch(fetch).map(\.cardID), cards: byID)
        let result = CustomStudyCandidateSnapshot(day: day, cards: cards, cardsByID: byID, siblings: siblings)
        customStudyIndexBuildCount += 1
        if !context.hasChanges { customStudyCache = result }
        return result
    }
}


// Value-only index: O(history) to build and O(1) per card, including repeated
// ratings of the same card. A card's own history must never bury that card.
private struct CustomStudySiblingIndex: Sendable {
    private var reviewedByNote: [UUID: Set<UUID>] = [:]
    init(cardIDs: [UUID], cards: [UUID: QueueCard]) {
        for id in cardIDs {
            if let noteID = cards[id]?.noteID { reviewedByNote[noteID, default: []].insert(id) }
        }
    }
    func hasReviewedSibling(of card: QueueCard) -> Bool {
        guard let noteID = card.noteID, let reviewed = reviewedByNote[noteID] else { return false }
        return reviewed.count > 1 || !reviewed.contains(card.id)
    }
}

private struct CustomStudyCandidateSnapshot: Sendable {
    let day: DateInterval
    let cards: [QueueCard]
    let cardsByID: [UUID: QueueCard]
    let siblings: CustomStudySiblingIndex
}

private actor CustomStudyHistoryReader {
    let container: ModelContainer
    init(container: ModelContainer) { self.container = container }
    func cardIDs(day: DateInterval) throws -> [UUID] {
        let interval = PerformanceProbe.begin("CustomStudy.historyRead")
        defer { PerformanceProbe.end(interval) }
        try Task.checkCancellation()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let start = day.start, end = day.end
        var fetch = FetchDescriptor<StudyReviewLog>(predicate: #Predicate { $0.reviewedAt >= start && $0.reviewedAt < end })
        fetch.propertiesToFetch = [\.cardID]
        let ids = try context.fetch(fetch).map(\.cardID)
        try Task.checkCancellation()
        return ids
    }
}


extension StudyRepository {
    func widgetStreakDays(now: Date, settings: StudySettings) throws -> [WidgetStreakDay] {
        let day = StudyDay(calendar: calendar, startHour: settings.dayStartHour)
        let today = day.interval(containing: now).start
        let start = calendar.date(byAdding: .day, value: -6, to: today)!
        // Only seven days of logs, plus the existing occupied-day probes for
        // the unbounded streak. Never fetch all cards or all review history.
        let recent = try context.fetch(FetchDescriptor<StudyReviewLog>(predicate: #Predicate {
            $0.reviewedAt >= start && $0.reviewedAt <= now && $0.grade >= 1 && $0.grade <= 4
        })).map { (cardID: $0.cardID, date: $0.reviewedAt) }
        let progress = AchievementProgress.calculate(logs: recent, now: now, calendar: calendar, startHour: settings.dayStartHour)
        let anchor = progress.studiedToday ? now : today.addingTimeInterval(-1)
        let streak = try consecutiveAchievementDays(now: anchor, startHour: settings.dayStartHour)
        let occupied = Set(recent.map { day.interval(containing: $0.date).start })
        return (0..<8).map { offset in
            let date = day.interval(containing: calendar.date(byAdding: .day, value: offset, to: today)!).start
            let markers = (-6...0).map { delta in
                occupied.contains(day.interval(containing: calendar.date(byAdding: .day, value: delta, to: date)!).start)
            }
            return WidgetStreakDay(date: date,
                streak: offset == 0 ? streak : (offset == 1 && progress.studiedToday ? streak : 0),
                cards: offset == 0 ? progress.uniqueCardsToday : 0, recent: markers)
        }
    }
}
