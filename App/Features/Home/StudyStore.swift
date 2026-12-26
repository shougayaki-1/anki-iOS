import Foundation
import SwiftData
import Observation

struct NoteSaveNotice: Identifiable {
    let id = UUID()
    let message: String
}

struct BackupRestoreSummary: Equatable {
    let decks: Int
    let notes: Int
    let cards: Int
    let logs: Int
    let media: Int
    @MainActor init(context: ModelContext) throws {
        decks = try context.fetchCount(FetchDescriptor<Deck>())
        notes = try context.fetchCount(FetchDescriptor<Note>())
        cards = try context.fetchCount(FetchDescriptor<StudyCard>())
        logs = try context.fetchCount(FetchDescriptor<StudyReviewLog>())
        media = try context.fetchCount(FetchDescriptor<MediaAsset>())
    }
    var description: String { "\(decks)デッキ・\(notes)ノート・\(cards)カード・回答履歴\(logs)件・メディア\(media)件" }
}
struct BackupRestoreOutcome: Equatable {
    let summary: BackupRestoreSummary?
    let warning: String?
}

@MainActor @Observable
final class StudyStore {
    var repository: StudyRepository { didSet { gardenGrowth.removeAll() } }
    let storageLocation: StudyStorageLocation
    var snapshotPolicy = SnapshotPolicy()
    var snapshots: [LocalSnapshot] = []
    private(set) var snapshotListFailure: String?
    private(set) var snapshotPolicyFailure: String?
    private var snapshotPolicySaveFailure: String?
    private var snapshotCreationFailure: String?
    private var automaticSnapshotFailure: String?
    private var unreadableSnapshots = 0
    private var invalidSnapshots: Set<UUID> = []
    var snapshotFailure: String? {
        let count = unreadableSnapshots + invalidSnapshots.count
        return snapshotListFailure ?? snapshotPolicyFailure ?? snapshotPolicySaveFailure
            ?? automaticSnapshotFailure ?? snapshotCreationFailure
            ?? (count > 0 ? "\(count)件の復元ポイントを読み込めません。ほかの世代またはファイルを選んでください。" : nil)
    }
    func snapshotValidationFailed(_ entry: LocalSnapshot) -> Bool { invalidSnapshots.contains(entry.id) }
    var snapshotWorking = false
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    var localSnapshots: LocalSnapshots { LocalSnapshots(location: storageLocation) }
    var clock: () -> Date
    var scope = LearningScope()
    var tags: [TagItem] = []
    var decks: [DeckItem] = []
    @ObservationIgnored var libraryReader: LibraryReader
    var counts = HomeCounts()
    var globalCounts = HomeCounts()
    var nextShortDue: Date?
    var nextHomeRefresh = Date.distantFuture
    var newSlotsRemaining = 0
    var homeFailure: String?
    var hasCards = false
    var hasCustomPractice = false
    var homeMedianAnswerSeconds: Double?
    @ObservationIgnored private var homeCards: (repository: ObjectIdentifier, revision: Int, cards: [QueueCard])?
    @ObservationIgnored private var homeDayStart: Date?
    @ObservationIgnored private var homeTimeZone: String?
    var settings = StudySettings()
    var sessionAnswerLimit = 20
    var sessionResponseMode = SessionResponseMode.cardDefault
    var review: ReviewPresentation?
    var typedDraftSaveFailed = false
    @ObservationIgnored private var typedDraftJob: Task<Void, Never>?
    @ObservationIgnored private var typedDraftGeneration = 0
    @ObservationIgnored private var pendingTypedDraft: PendingTypedDraft?
    private struct PendingTypedDraft {
        let sessionID: PersistentIdentifier
        let cardID: UUID
        let text: String
    }
    var failure: String?
    var noteSaveNotice: NoteSaveNotice?
    var reviewRefreshFailed = false
    var showingReview = false
    var celebration: CelebrationSummary?
    var celebrationRequested = false
    var pendingCelebrationCount = 0
    @ObservationIgnored private var pendingCelebrationRevision: Int?
    @ObservationIgnored private var pendingCelebrationRepository: ObjectIdentifier?
    var achievementNotice: NoteSaveNotice?
    var showingAchievementHistory = false

    func refreshPendingCelebrations() {
        let identity = ObjectIdentifier(repository)
        guard pendingCelebrationRevision != repository.mutationRevision || pendingCelebrationRepository != identity else { return }
        do {
            pendingCelebrationCount = try repository.pendingAchievementEvents().count
            pendingCelebrationRevision = repository.mutationRevision
            pendingCelebrationRepository = identity
        } catch { pendingCelebrationCount = 0; pendingCelebrationRevision = nil }
    }

    // Claim only after the review cover has disappeared, and never on foreground alone.
    func presentCelebration() {
        guard !showingReview, celebration == nil else { return }
        celebrationRequested = false
        do {
            let pending = try repository.pendingAchievementEvents()
            var daysByID: [String: [CelebrationDay]] = [:]
            for event in pending { daysByID[event.id] = try celebrationDays(for: [event]) }
            var claimed: [AchievementEvent] = []
            for event in pending {
                do {
                    if let saved = try repository.claimAchievementEvent(id: event.id, now: clock()) { claimed.append(saved) }
                } catch {
                    failure = "達成の表示状態を保存できませんでした。未表示の達成はあとで確認できます。"
                    break
                }
            }
            // A partial failure shows only the successfully claimed subset.
            celebration = CelebrationSummary(events: claimed, days: CelebrationSummary(events: claimed).flatMap { daysByID[$0.primary.id] } ?? [])
            refreshPendingCelebrations()
        } catch { failure = error.localizedDescription }
    }

    private func celebrationDays(for events: [AchievementEvent]) throws -> [CelebrationDay] {
        guard let event = CelebrationSummary(events: events)?.primary, event.kind == .streakAdvanced else { return [] }
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: event.record.timeZoneID) ?? .current
        let day = StudyDay(calendar: calendar, startHour: event.record.startHour)
        let anchor = day.interval(containing: event.record.occurredAt).start
        return try (-6...0).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: anchor)!
            let interval = day.interval(containing: date)
            let start = interval.start, end = interval.end, now = clock()
            var fetch = FetchDescriptor<StudyReviewLog>(predicate: #Predicate {
                $0.reviewedAt >= start && $0.reviewedAt < end && $0.reviewedAt <= now && $0.grade >= 1 && $0.grade <= 4
            })
            fetch.fetchLimit = 1
            return CelebrationDay(date: start, studied: try !repository.context.fetch(fetch).isEmpty,
                                  label: String(calendar.component(.day, from: start)))
        }
    }

    var canContinueAfterCelebration: Bool {
        switch homePrimaryAction { case .start, .resume: return true; default: return false }
    }
    var selectedTab = 0
    var settingsPath: [SettingsRoute] = []
    var dataRevision = 0
    var mediaDisplayNamespace = UUID()
    var achievementProgress: AchievementProgress?
    var achievementHistory: [AchievementRecord] = []
    var statistics: StudyStatistics?
    var statisticsLoading = false
    var statisticsError: String?
    var statisticsScope = LearningScope() {
        didSet { if oldValue != statisticsScope { gardenGrowth.removeAll() } }
    }
    // Only this process's successfully saved answers are eligible. Never restore
    // delivery from counts, history, timestamps or achievement milestones.
    @ObservationIgnored private(set) var gardenGrowth: [GardenGrowth] = []

    func claimGardenGrowth(groups: [MemoryGrowthGroup]) -> GardenGrowth? {
        let candidates = gardenGrowth
        gardenGrowth.removeAll() // Claim before display; reopening cannot replay.
        for event in candidates.reversed() {
            guard groups.contains(where: { $0.stage == event.to && $0.cards.contains(where: { $0.id == event.cardID }) }) else { continue }
            let id = event.logID, cardID = event.cardID
            // Verify the source still exists and this is still the exact saved
            // after-state. Undo, later ratings and replacement cannot fake growth.
            guard let log = try? repository.context.fetch(FetchDescriptor<StudyReviewLog>(predicate: #Predicate { $0.id == id })).first,
                  let card = try? repository.context.fetch(FetchDescriptor<StudyCard>(predicate: #Predicate { $0.id == cardID })).first,
                  log.fsrsAfter == event.payload, card.fsrsPayload == event.payload else { continue }
            return event
        }
        return nil
    }

    private func captureGardenGrowth() {
        guard let id = try? repository.session()?.undoLogID,
              let log = try? repository.context.fetch(FetchDescriptor<StudyReviewLog>(predicate: #Predicate { $0.id == id })).first else { return }
        gardenGrowth.removeAll { $0.cardID == log.cardID }
        guard let scheduler = try? ReviewScheduler(),
              let before = try? JSONDecoder().decode(SchedulerSnapshot.self, from: log.fsrsBefore),
              let after = try? JSONDecoder().decode(SchedulerSnapshot.self, from: log.fsrsAfter),
              let old = try? scheduler.summary(before), let new = try? scheduler.summary(after) else { return }
        let from = GardenStage.classify(state: old.state, stability: old.stability)
        let to = GardenStage.classify(state: new.state, stability: new.stability)
        guard to.rawValue > from.rawValue else { return }
        gardenGrowth.append(GardenGrowth(logID: id, cardID: log.cardID, from: from, to: to, payload: log.fsrsAfter))
        if gardenGrowth.count > 32 { gardenGrowth.removeFirst() }
    }
    @ObservationIgnored private var statisticsReader: StatisticsReader
    @ObservationIgnored private var statisticsTask: Task<Void, Never>?
    @ObservationIgnored private var statisticsGeneration = 0
    @ObservationIgnored private var statisticsRevision = 0
    var notificationPermission = NotificationPermission.unknown
    @ObservationIgnored private let liveActivities: StudyActivityCoordinator?
    @ObservationIgnored private var activityForeground = false
    var liveActivityEnabled = UserDefaults.standard.object(forKey: "study.liveActivity.enabled") as? Bool ?? true
    func setLiveActivityEnabled(_ enabled: Bool) {
        liveActivityEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "study.liveActivity.enabled")
        syncLiveActivity(reconcile: true)
    }
    func syncLiveActivity(reconcile: Bool = false) {
        guard let liveActivities else { return }
        do {
            let snapshot = try repository.activitySnapshot(now: clock(), foreground: activityForeground)
            liveActivities.sync(snapshot, enabled: liveActivityEnabled, foreground: activityForeground, reconcile: reconcile)
        } catch {
            // A failed display read must not leave stale active progress on screen.
            liveActivities.sync(nil, enabled: liveActivityEnabled, foreground: activityForeground)
        }
    }
    func openActivitySession(_ id: String) {
        selectedTab = 0
        guard (try? repository.activitySessionID()) == id,
              (try? repository.activitySnapshot(now: clock(), foreground: activityForeground)) != nil else {
            syncLiveActivity(reconcile: true); return
        }
        if !showingReview { resume() }
        syncLiveActivity(reconcile: true)
    }
    var widgetFailure: String?
    @ObservationIgnored private let widgetSnapshots: WidgetSnapshotPublisher?
    var notificationFailure: String?
    let notifications: NotificationService
    var scheduledNotificationCount = 0
    let haptics = HapticsService()
    @ObservationIgnored private var notificationJob: Task<Void, Never>?

    init(container: ModelContainer, clock: @escaping () -> Date = Date.init, mediaStore: MediaStore = MediaStore(), storageLocation: StudyStorageLocation = StudyStorageLocation(canonicalStore: StudyStorageLocation.defaultStore), notifications: NotificationService? = nil, widgetSnapshots: WidgetSnapshotPublisher? = nil, liveActivities: StudyActivityCoordinator? = nil) throws {
        self.liveActivities = liveActivities
        self.widgetSnapshots = widgetSnapshots
        repository = StudyRepository(container: container, mediaStore: mediaStore)
        statisticsReader = StatisticsReader(container: container)
        libraryReader = LibraryReader(container: container)
        self.clock = clock
        self.storageLocation = storageLocation
        self.notifications = notifications ?? NotificationService()
        try repository.initialize(now: clock())
        scope = try repository.homeScope()
        refreshSnapshots()
        try reload()
    }

    func reload() throws { try refreshStudy(metadata: true) }

    var sessionStudyPaused = false
    var homeStudyPaused = false
    func toggleStudyPaused(_ id: UUID) {
        guard flushTypedDraft(), let deck = decks.first(where: { $0.id == id }) else { return }
        do { try repository.setStudyPaused(deckID: id, paused: !deck.isStudyPaused, now: clock()) }
        catch { failure = "休止設定を保存できませんでした。\n" + error.localizedDescription; return }
        do {
            try reload()
            let stillPaused = decks.first(where: { $0.id == id })?.isEffectivelyStudyPaused == true
            let resumed = stillPaused ? "このデッキの休止を解除しました。親デッキの休止は継続中です。" : "学習を再開しました。元の期限を過ぎたカードは復習対象になります。"
            noteSaveNotice = NoteSaveNotice(message: deck.isStudyPaused ? resumed : "学習を休止しました。カードと履歴、回答下書きとUndoは保持しています。")
        } catch { failure = "休止設定は保存済みですが、画面更新に失敗しました。\n" + error.localizedDescription }
    }


    private func refreshStudy(metadata: Bool = false, changed: Bool = true, forceWidget: Bool = false) throws {
        // Invalidate even if post-save display reads fail. A successful mutation
        // must never reuse the material from before that mutation.
        defer { syncLiveActivity() }
        homeCards = nil
        if changed { statisticsRevision += 1 }
        let interval = PerformanceProbe.begin("Store.refreshStudy")
        repository.recordPerformanceCounters("StudyRefresh.before")
        defer {
            repository.recordPerformanceCounters("StudyRefresh.after")
            PerformanceProbe.end(interval)
        }
        do {
            repository.calendar = .current
            let now = clock()
            let cards = try repository.queueCards()
            let savedSettings = metadata ? try repository.settings() : settings
            let logs = try repository.todayQueueLogs(cards: cards, settings: savedSettings, now: now)
            let snapshot = try repository.homeSnapshot(now: now, cards: cards, logs: logs)
            if metadata {
                let deckModels = try repository.decks()
                let paths = LibraryIndex.deckPaths(deckModels)
                let paused = DeckStudyEligibility.pausedIDs(deckModels.map { ($0.id, $0.parentID, $0.isStudyPaused) })
                let decks = deckModels.map { model in
                    var item = DeckItem(id: model.id, name: paths[model.id] ?? model.name, shortName: model.name, parentID: model.parentID)
                    item.isStudyPaused = model.isStudyPaused
                    item.isEffectivelyStudyPaused = paused.contains(model.id)
                    return item
                }
                let tags = try repository.tags().map { TagItem(id: $0.id, name: $0.name) }
                let settings = try repository.settings()
                let answerLimit = try repository.options().sessionAnswerLimit ?? 20
                let review = try repository.presentation(now: now, cards: cards, logs: logs)
                // History scans and FSRS predictions belong to the statistics actor,
                // never to the review/save/home reload path.
                // Publish together only after all reads succeed.
                self.decks = decks; self.tags = tags
                self.sessionResponseMode = try repository.options().sessionResponseMode ?? .cardDefault
                self.settings = settings; self.sessionAnswerLimit = answerLimit; self.review = review
            } else { review = try repository.presentation(now: now, cards: cards, logs: logs) }
            sessionStudyPaused = try repository.session()?.cardID.map { id in cards.first(where: { $0.id == id })?.studyPaused == true } ?? false
            applyPendingTypedDraft()
            if changed {
                statisticsTask?.cancel()
                statisticsGeneration += 1
                statistics = nil
                achievementProgress = nil; achievementHistory = []
                statisticsLoading = false
                statisticsError = nil
                // A visible statistics tab must reload after grade/Undo, edits and restore.
                // Off-screen reports remain lazy so review saves never await the history actor.
                statisticsScope.deckID = statisticsScope.deckID.flatMap { id in decks.contains { $0.id == id } ? id : nil }
                statisticsScope.tagIDs.removeAll { id in !tags.contains { $0.id == id } }
                if selectedTab == 2 { refreshStatistics() }
                dataRevision += 1
            }
            reviewRefreshFailed = false
            homeCards = (ObjectIdentifier(repository), repository.mutationRevision, cards)
            applyHomeSnapshot(snapshot)
            publishWidget(snapshot, force: forceWidget, cards: cards, logs: logs)
            if changed { scheduleNotifications(cards: cards) }
        } catch { homeFailure = error.localizedDescription; throw error }
    }
    private func applyHomeSnapshot(_ snapshot: HomeSnapshot) {
        homeStudyPaused = snapshot.studyPaused
        hasCustomPractice = snapshot.hasCustomPractice
        homeMedianAnswerSeconds = snapshot.medianAnswerSeconds
        if scope != snapshot.scope { scope = snapshot.scope }
        if counts != snapshot.counts { counts = snapshot.counts }
        if globalCounts != snapshot.globalCounts { globalCounts = snapshot.globalCounts }
        if nextShortDue != snapshot.nextShortDue { nextShortDue = snapshot.nextShortDue }
        if newSlotsRemaining != snapshot.newSlotsRemaining { newSlotsRemaining = snapshot.newSlotsRemaining }
        if hasCards != snapshot.hasCards { hasCards = snapshot.hasCards }
        if nextHomeRefresh != snapshot.nextRefresh { nextHomeRefresh = snapshot.nextRefresh }
        homeDayStart = snapshot.dayStart; homeTimeZone = repository.calendar.timeZone.identifier
        homeFailure = nil
    }
    func refreshHome(reconcileNotifications: Bool = false, at referenceDate: Date? = nil) {
        refreshPendingCelebrations()
        let interval = PerformanceProbe.begin("Store.refreshHome")
        defer { PerformanceProbe.end(interval) }
        do {
            repository.calendar = .current
            let now = referenceDate ?? clock()
            let cards: [QueueCard]
            if let cached = homeCards, cached.repository == ObjectIdentifier(repository),
               cached.revision == repository.mutationRevision, !repository.context.hasChanges {
                cards = cached.cards
            } else { cards = try repository.queueCards() }
            // A waiting session only writes when a next card becomes available.
            if try repository.advanceWaitingSession(now: now, cards: cards, active: showingReview) {
                review = try repository.presentation(now: now)
            }

            let logs = try repository.todayQueueLogs(cards: cards, settings: settings, now: now)
            let snapshot = try repository.homeSnapshot(now: now, cards: cards, logs: logs)
            let changed = homeDayStart != snapshot.dayStart || homeTimeZone != repository.calendar.timeZone.identifier
                || globalCounts.due != snapshot.globalCounts.due
            homeCards = (ObjectIdentifier(repository), repository.mutationRevision, cards)
            applyHomeSnapshot(snapshot)
            publishWidget(snapshot, force: false, cards: cards, logs: logs)
            if reconcileNotifications || changed { scheduleNotifications(cards: cards) }
        } catch { homeCards = nil; homeFailure = error.localizedDescription }
    }
    private func publishWidget(_ snapshot: HomeSnapshot, force: Bool, cards: [QueueCard]? = nil, logs: [QueueLog]? = nil) {
        widgetSnapshots?.publish(repository: repository, snapshot: snapshot, settings: settings, now: clock(), force: force, cards: cards, logs: logs) { [weak self] message in
            self?.widgetFailure = message
        }
    }
    @discardableResult
    func refreshWidget() -> Bool {
        do { try refreshStudy(metadata: true, changed: false, forceWidget: true); return true }
        catch { failure = error.localizedDescription; return false }
    }
    func refreshStatistics() {
        statisticsTask?.cancel()
        statisticsGeneration += 1
        let generation = statisticsGeneration
        statisticsLoading = true
        statisticsError = nil
        let reader = statisticsReader
        let now = clock()
        let calendar = Calendar.current
        let startHour = settings.dayStartHour
        let scope = statisticsScope
        // Includes direct repository writes such as claiming an event, in addition
        // to Store refreshes and failures after a successful save.
        let revision = statisticsRevision &+ repository.mutationRevision
        statisticsTask = Task { [weak self] in
            do {
                let report = try await reader.load(now: now, calendar: calendar,
                                                   startHour: startHour, scope: scope, revision: revision)
                guard !Task.isCancelled, self?.statisticsGeneration == generation else { return }
                self?.statistics = report
                self?.achievementProgress = report.achievements?.progress
                self?.achievementHistory = report.achievements?.history ?? []
                self?.statisticsLoading = false
            } catch {
                guard !Task.isCancelled, self?.statisticsGeneration == generation else { return }
                self?.statisticsError = error.localizedDescription
                self?.achievementProgress = nil
                self?.achievementHistory = []
                self?.statisticsLoading = false
            }
        }
    }

    func updateStatisticsScope(_ scope: LearningScope) {
        statisticsScope = scope
        refreshStatistics()
    }
    func refreshSnapshots() {
        let manager = localSnapshots
        do {
            snapshots = try manager.list()
            invalidSnapshots.formIntersection(snapshots.map(\.id))
            unreadableSnapshots = manager.unreadableCount(entries: snapshots)
            snapshotListFailure = nil
        } catch {
            snapshotListFailure = "復元ポイントの一覧を読み込めません。\n" + error.localizedDescription
        }
        do {
            snapshotPolicy = try manager.policy()
            snapshotPolicyFailure = nil
        } catch {
            snapshotPolicy.enabled = false
            snapshotPolicyFailure = "自動作成の設定を読み込めません。\n" + error.localizedDescription
        }
    }
    func readSnapshot(_ entry: LocalSnapshot) async throws -> ValidatedBackup {
        let manager = localSnapshots
        do {
            let result = try await Task.detached(priority: .utility) { try manager.read(entry) }.value
            invalidSnapshots.remove(entry.id)
            return result
        } catch {
            if snapshots.contains(entry) { invalidSnapshots.insert(entry.id) }
            throw error
        }
    }
    func setSnapshotPolicy(_ value: SnapshotPolicy) {
        guard value != snapshotPolicy, snapshotPolicyFailure == nil else { return }
        do {
            try localSnapshots.savePolicy(value)
            snapshotPolicy = value
            snapshotPolicySaveFailure = nil
        } catch { snapshotPolicySaveFailure = "自動作成の設定を保存できません。\n" + error.localizedDescription }
    }
    func automaticSnapshotIfDue() {
        guard snapshotTask == nil, !snapshotWorking, snapshotListFailure == nil, snapshotPolicyFailure == nil,
              localSnapshots.isDue(now: clock(), policy: snapshotPolicy, entries: snapshots) else { return }
        snapshotTask = Task { [weak self] in
            guard let self else { return }
            defer { snapshotTask = nil }
            // createSnapshot records any failure for the settings screen.
            try? await createSnapshot(kind: .automatic, reason: "起動・画面復帰")
        }
    }
    /// Call before the mutation; a failed point aborts the operation, leaving the store untouched.
    func createRestorePoint(_ reason: String) async throws {
        if let task = snapshotTask { await task.value }
        try Task.checkCancellation()
        try await createSnapshot(kind: .beforeChange, reason: reason)
    }
    func createSnapshot(kind: SnapshotKind, reason: String) async throws {
        guard !snapshotWorking else { throw SnapshotBusyError() }
        snapshotWorking = true
        defer { snapshotWorking = false }
        do {
            try await writeSnapshot(kind: kind, reason: reason)
            if kind == .automatic { automaticSnapshotFailure = nil }
            else { snapshotCreationFailure = nil }
            refreshSnapshots()
        } catch {
            if !(error is CancellationError) {
                let message = "\(kind.title)の復元ポイントを作成できませんでした。\n" + error.localizedDescription
                if kind == .automatic { automaticSnapshotFailure = message }
                else { snapshotCreationFailure = message }
            }
            throw error
        }
    }
    private func writeSnapshot(kind: SnapshotKind, reason: String) async throws {
        let now = clock(), manager = localSnapshots
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let bytes: Data
        if kind == .automatic {
            let source = repository
            let revision = source.mutationRevision
            let displayRevision = dataRevision
            bytes = try await BackupService.exportCommitted(container: repository.context.container,
                mediaStore: repository.mediaStore, now: now, appVersion: version)
            // Discard a read spanning a save or store replacement. The next due check retries.
            guard repository === source, source.mutationRevision == revision, dataRevision == displayRevision else { throw CancellationError() }
        } else {
            bytes = try await BackupService.export(repository: repository, now: now,
                appVersion: version, pruneExpiredAnswers: false)
        }
        try Task.checkCancellation()
        let job = Task.detached(priority: .utility) { try manager.save(bytes, kind: kind, reason: reason, now: now) }
        _ = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    func sceneChanged(active: Bool) {
        activityForeground = active
        defer { syncLiveActivity(reconcile: true) }
        if !active { Task { await libraryReader.clearContents() } }
        if !active {
            let reader = statisticsReader
            Task { await reader.clearCache() }
        }
        if !active, !flushTypedDraft() { return }
        do {
            if let draft = try repository.session(), (draft.activeSince != nil) != (active && showingReview && draft.cardID != nil) {
                try repository.setSessionActive(active && showingReview, now: clock())
            }
            if active {
                // Shortcuts can save through another context while the app is absent.
                homeCards = nil
                automaticSnapshotIfDue()
                refreshHome(reconcileNotifications: true)
                if selectedTab == 2 { refreshStatistics() }
                if showingReview {
                    if review?.card == nil { refreshSessionBoundary() }
                    else { refreshQueue() }
                }
            }
        } catch { failure = error.localizedDescription }
    }

    @discardableResult
    func updateSettings(_ edit: (inout StudySettings) -> Void) -> Bool {
        let previous = settings
        var value = previous
        edit(&value)
        guard previous != value else { return true }
        let cached = reusableHomeCards
        do { try repository.updateSettings(value) }
        catch { failure = error.localizedDescription; return false }
        // Publish the committed settings even if a later screen refresh fails.
        settings = value
        if previous.dailyNewLimit == value.dailyNewLimit, previous.dailyGoal == value.dailyGoal,
           previous.dayStartHour == value.dayStartHour, previous.siblingBuryEnabled == value.siblingBuryEnabled {
            // Appearance, speech and feedback don't change queue eligibility. Retention
            // affects future grades only. Preserve only a known-current projection.
            if let cached { homeCards = (ObjectIdentifier(repository), repository.mutationRevision, cached) }
            if previous.notification != value.notification { scheduleNotifications(cards: cached) }
            if previous.desiredRetention != value.desiredRetention {
                statisticsTask?.cancel()
                statisticsGeneration += 1
                statisticsLoading = false
                statistics = nil
                if selectedTab == 2 { refreshStatistics() }
            }
            return true
        }
        do { try reload() }
        catch {
            homeFailure = error.localizedDescription
            failure = "設定は保存しましたが画面を更新できません。再表示してください。\n" + error.localizedDescription
        }
        return true
    }

    @discardableResult
    func perform(metadata: Bool = true, changed: Bool = true, _ work: () throws -> Void) -> Bool {
        guard flushTypedDraft() else { return false }
        do { try work(); syncLiveActivity() }
        catch { failure = error.localizedDescription; return false }
        do { try refreshStudy(metadata: metadata, changed: changed); return true }
        catch { homeFailure = error.localizedDescription; failure = "処理は完了しましたが画面を更新できません。再表示してください。\n" + error.localizedDescription; return false }
    }
    func canStart(_ mode: StudyMode) -> Bool {
        guard homeFailure == nil else { return false }
        switch mode {
        case .review: return counts.due > 0
        case .new: return counts.newRemaining > 0
        case .mixed: return counts.due > 0 || counts.newRemaining > 0
        }
    }
    func homeCardCount(_ mode: StudyMode) -> Int {
        switch mode {
        case .review: return counts.due
        case .new: return counts.newRemaining
        case .mixed: return counts.due + counts.newRemaining
        }
    }
    private var reusableHomeCards: [QueueCard]? {
        guard let cached = homeCards, cached.repository == ObjectIdentifier(repository),
              cached.revision == repository.mutationRevision, !repository.context.hasChanges else { return nil }
        return cached.cards
    }
    func changeSessionResponseMode(_ mode: SessionResponseMode) {
        guard sessionResponseMode != mode, flushTypedDraft() else { return }
        let cached = reusableHomeCards
        do {
            var saved = try repository.options()
            saved.sessionResponseMode = mode
            try repository.updateOptions(saved)
        } catch { failure = error.localizedDescription; return }
        sessionResponseMode = mode
        // Update the next start only. Rebuilding/resuming the active draft here
        // could expose a different scope and disturb an interrupted session.
        do {
            let now = clock()
            let cards = try cached ?? repository.queueCards()
            let logs = try repository.todayQueueLogs(cards: cards, settings: settings, now: now)
            let snapshot = try repository.homeSnapshot(now: now, cards: cards, logs: logs)
            homeCards = (ObjectIdentifier(repository), repository.mutationRevision, cards)
            applyHomeSnapshot(snapshot)
            publishWidget(snapshot, force: false, cards: cards, logs: logs)
        } catch {
            homeFailure = error.localizedDescription
            failure = "回答形式は保存しましたが、ホームを更新できません。再表示してください。\n" + error.localizedDescription
        }
    }

    func changeSessionAnswerLimit(_ limit: Int) {
        guard [0, 10, 20, 30].contains(limit) else { failure = "回答数を選択し直してください。"; return }
        guard limit != sessionAnswerLimit, flushTypedDraft() else { return }
        let cached = reusableHomeCards
        do {
            var saved = try repository.options()
            saved.sessionAnswerLimit = limit
            try repository.updateOptions(saved)
            sessionAnswerLimit = limit
            if let cached { homeCards = (ObjectIdentifier(repository), repository.mutationRevision, cached) }
        } catch { failure = error.localizedDescription }
    }

    var homePrimaryAction: HomePrimaryAction {
        guard homeFailure == nil else { return .unavailable }
        if sessionStudyPaused { return .unavailable }
        if let review {
            if review.card != nil { return .resume(review.mode) }
            if review.sessionProgress?.isComplete == true { return .complete }
            if let next = review.nextShortDue { return .waiting(next) }
            return .complete
        }
        if hasCustomPractice { return .resumePractice }
        if !hasCards { return .addCards }
        if counts.due > 0 { return .start(.review, counts.due) }
        if counts.newRemaining > 0 { return .start(.new, counts.newRemaining) }
        return .unavailable
    }
    var homeRecommendation: HomeRecommendation? {
        guard case let .start(mode, count) = homePrimaryAction else { return nil }
        return HomeRecommendation(mode: mode, cardCount: count, answerLimit: sessionAnswerLimit, medianAnswerSeconds: homeMedianAnswerSeconds, scope: scope, responseMode: sessionResponseMode)
    }
    func startRecommended() {
        guard !showingReview, homeFailure == nil else { return }
        let interval = PerformanceProbe.begin("Store.startRecommended")
        defer { PerformanceProbe.end(interval) }
        repository.recordPerformanceCounters("Recommended.beforeHome")
        let previous = homeRecommendation
        let referenceDate = clock()
        refreshHome(at: referenceDate)
        repository.recordPerformanceCounters("Recommended.afterHome")
        guard homeFailure == nil, !hasCustomPractice else { return }
        let hasSession: Bool
        do {
            let checks = PerformanceProbe.begin("Store.recommendedChecks")
            defer { PerformanceProbe.end(checks) }
            let options = try repository.options()
            sessionAnswerLimit = options.sessionAnswerLimit ?? 20
            sessionResponseMode = options.sessionResponseMode ?? .cardDefault
            // Re-read the persisted draft before starting: never replace an interrupted session.
            hasSession = try repository.session() != nil
        } catch { failure = error.localizedDescription; return }
        guard !hasSession else { resume(); return }
        guard let current = homeRecommendation else { return }
        guard previous == current else {
            noteSaveNotice = NoteSaveNotice(message: "学習対象が更新されました。おすすめの内容を確認して開始してください。")
            return
        }
        repository.recordPerformanceCounters("Recommended.beforeStart")
        start(current.mode, policy: current.policy, followsRecommendation: true, at: referenceDate)
        repository.recordPerformanceCounters("Recommended.afterStart")
    }
    func completeSession(destination: Int = 0) {
        guard flushTypedDraft() else { return }
        let normalEnd = review?.emptyState?.reason == .complete
        do { try repository.completeSession(now: clock()) }
        catch { failure = error.localizedDescription; return }
        syncLiveActivity()
        review = nil; showingReview = false; selectedTab = destination
        celebrationRequested = normalEnd && destination == 0
        achievementNotice = nil
        refreshPendingCelebrations()
        do { try refreshStudy(changed: false) }
        catch { homeFailure = error.localizedDescription; failure = "学習は終了しましたが、ホームを更新できません。" }
    }
    func startAnotherSession(_ next: StudyContinuation) {
        guard showingReview, !sessionStudyPaused, !reviewRefreshFailed, review?.card == nil,
              review?.emptyState?.continuation == next, flushTypedDraft() else { return }
        repository.withStudyQueueReuse {
            do {
                // The first card is validated inside the same save as draft replacement.
                // Do not close the cover, claim achievements or invalidate the old UI early.
                review = try repository.startAnotherSession(now: clock(), expecting: next)
                achievementNotice = nil
                celebrationRequested = false
                syncLiveActivity()
            } catch StudyError.continuationChanged {
                do { review = try repository.presentation(now: clock()) }
                catch { reviewRefreshFailed = true }
                failure = StudyError.continuationChanged.localizedDescription
            } catch {
                failure = "次の学習を開始できませんでした。現在の学習は保持しています。\n" + error.localizedDescription
            }
        }
    }

    // A timer can wake an existing waiting queue. A new session always requires a tap.
    func refreshSessionBoundary() {
        guard showingReview, review?.card == nil, !sessionStudyPaused else { return }
        repository.withStudyQueueReuse {
            do {
                let now = clock()
                if try repository.advanceWaitingSession(now: now, active: true) { syncLiveActivity() }
                review = try repository.presentation(now: now)
                reviewRefreshFailed = false
            } catch {
                reviewRefreshFailed = true
                failure = error.localizedDescription
            }
        }
    }

    var isNewLimitReached: Bool {
        homeFailure == nil && counts.eligibleNew > 0 && counts.newRemaining == 0
    }
    var studyDayBoundaryMessage: String {
        let hour = settings.dayStartHour
        return "学習日の切替：\(hour < 12 ? "午前" : "午後")\(hour < 12 ? hour : hour - 12)時"
    }
    var newAvailabilityMessage: String {
        if counts.newRemaining > 0 { return "今日学べる新規カードは\(counts.newRemaining)枚です。" }
        if counts.totalNew == 0 {
            if counts.suspendedNew > 0 { return "現在のフィルター内の未学習カードは停止中です。ライブラリで停止を解除できます。" }
            if globalCounts.totalNew > 0 { return "ほかの学習対象に未学習カードがあります。" }
            if nextShortDue != nil { return "未学習カードはありません。短期復習の期限を待っています。" }
            return "未学習カードはありません。"
        }
        if counts.eligibleNew == 0 {
            return "現在のフィルター内の未学習カードは兄弟カードの同日抑制で待機中です。\(studyDayBoundaryMessage)"
        }
        if isNewLimitReached {
            if newSlotsRemaining > 0 { return "デッキまたは親デッキの新規上限に達しました。ライブラリのデッキ行の「…」→「デッキを編集」で確認できます。\(studyDayBoundaryMessage)" }
            return "今日の新規学習は上限（\(settings.dailyNewLimit)枚）に達しました。\(studyDayBoundaryMessage)"
        }
        return "今は新規カードを出題できません。"
    }
    var newLimitRemainingMessage: String {
        var message = "未学習カードはあと\(globalCounts.totalNew)枚（全デッキ・停止中を除く）。"
        if scope != LearningScope() {
            message += "現在のフィルター内は\(counts.totalNew)枚です。"
        }
        let buried = counts.totalNew - counts.eligibleNew
        if buried > 0 { message += "うち\(buried)枚は兄弟カードの同日抑制で待機中です。" }
        if counts.suspendedNew > 0 { message += "別に停止中の未学習カードが\(counts.suspendedNew)枚あります（現在のフィルター内）。" }
        return message
    }
    var mixedAvailabilityMessage: String {
        if counts.due > 0 && counts.newRemaining > 0 { return StudyMode.mixed.explanation }
        if counts.due > 0 { return "今は復習カードを学習します。" }
        if counts.newRemaining > 0 { return "今は新しいカードを学習します。" }
        return "今はこの条件で学習できるカードがありません。"
    }
    @discardableResult
    func applyScope(_ value: LearningScope) -> Bool {
        perform(metadata: false, changed: false) { try repository.applyHomeScope(value) }
    }
    func start(_ mode: StudyMode, policy: ReviewOrderPolicy = .traditional, followsRecommendation: Bool = false, at referenceDate: Date? = nil) {
        celebrationRequested = false
        repository.withStudyQueueReuse {
            let interval = PerformanceProbe.begin("Store.start")
            defer { PerformanceProbe.end(interval) }
            if perform(metadata: false, changed: false, {
                repository.recordPerformanceCounters("Start.beforeRepository")
                defer { repository.recordPerformanceCounters("Start.afterRepository") }
                try repository.start(mode: mode, scope: scope, policy: policy, followsRecommendation: followsRecommendation, now: referenceDate ?? clock())
            }) {
                let publish = PerformanceProbe.begin("Store.showReview")
                showingReview = true
                PerformanceProbe.end(publish)
                // This measures publication only. SwiftUI/AttributeGraph rendering
                // happens later and must be inspected in the Main Thread trace.
            }
        }
    }
    func resume() {
        guard !showingReview else { return }
        celebrationRequested = false
        repository.withStudyQueueReuse {
            if perform(metadata: false, changed: false, { try repository.resume(now: clock()) }) { showingReview = true }
        }
    }
    func grade(_ grade: ReviewGrade, swipePrepared: Bool = false) {
        repository.withStudyQueueReuse {
            let interval = PerformanceProbe.begin("Store.grade")
            defer { PerformanceProbe.end(interval) }
            guard flushTypedDraft() else { return }
            let previouslyComplete = review?.sessionProgress?.isComplete == true
            do { try repository.grade(grade, now: clock()) }
            catch { failure = "評価を保存できませんでした。評価は確定されていません。\n" + error.localizedDescription; return }
            syncLiveActivity()
            captureGardenGrowth()
            do { try refreshStudy() }
            catch { gardenGrowth.removeAll(); review = nil; showingReview = false; failure = "評価は保存済みですが画面を更新できません。再表示してください。\n" + error.localizedDescription; return }
            // The notification has already been persisted. Avoid loading all review
            // history on every answer merely to update an unobtrusive home badge.
            pendingCelebrationCount = (try? repository.options().achievements?.filter { $0.displayedAt == nil }.count) ?? 0
            let finishedSet = !previouslyComplete && review?.sessionProgress?.isComplete == true
            if finishedSet || !swipePrepared {
                haptics.play(finishedSet ? .sessionCompleted : .grade, mode: settings.hapticsMode)
            }
        }
    }
    func undo() {
        repository.withStudyQueueReuse {
            let interval = PerformanceProbe.begin("Store.undo")
            defer { PerformanceProbe.end(interval) }
            guard flushTypedDraft() else { return }
            achievementNotice = nil
            do { try repository.undo(now: clock()) }
            catch { failure = "評価を取り消せませんでした。学習状態は変更されていません。\n" + error.localizedDescription; return }
            syncLiveActivity()
            gardenGrowth.removeAll()
            do { try refreshStudy() }
            catch { review = nil; showingReview = false; failure = "評価は取り消し済みですが画面を更新できません。再表示してください。\n" + error.localizedDescription; return }
            refreshPendingCelebrations()
            haptics.play(.undo, mode: settings.hapticsMode)
        }
    }
    func draft(mode: ResponseMode? = nil, text: String? = nil, revealed: Bool? = nil, swipePrepared: Bool = false) {
        if let text, mode == nil, revealed == nil {
            bufferTypedDraft(text)
            return
        }
        guard flushTypedDraft() else { return }
        do {
            let wasRevealed = review?.answerRevealed == true
            try repository.updateDraft(mode: mode, text: text, revealed: revealed, now: clock())
            if mode != nil || revealed != nil {
                review = try repository.presentation(now: clock())
            }
            if revealed == true && !wasRevealed && !swipePrepared { haptics.play(.reveal, mode: settings.hapticsMode) }
        } catch { failure = error.localizedDescription }
    }
    private func bufferTypedDraft(_ text: String) {
        guard let cardID = review?.card?.cardID else { return }
        do {
            let sessionID: PersistentIdentifier
            if let pending = pendingTypedDraft, pending.cardID == cardID { sessionID = pending.sessionID }
            else {
                guard let session = try repository.session(), session.cardID == cardID else { throw StudyError.noSession }
                sessionID = session.persistentModelID
            }
            pendingTypedDraft = PendingTypedDraft(sessionID: sessionID, cardID: cardID, text: text)
            applyPendingTypedDraft()
            typedDraftJob?.cancel()
            typedDraftGeneration += 1
            let generation = typedDraftGeneration
            typedDraftJob = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                guard !Task.isCancelled, let self, self.typedDraftGeneration == generation else { return }
                self.flushTypedDraft()
            }
        } catch { failure = error.localizedDescription }
    }
    private func applyPendingTypedDraft() {
        guard let pending = pendingTypedDraft, review?.card?.cardID == pending.cardID else { return }
        review?.typedDraft = pending.text
    }
    @discardableResult
    func flushTypedDraft() -> Bool {
        typedDraftJob?.cancel(); typedDraftJob = nil
        typedDraftGeneration += 1
        guard let pending = pendingTypedDraft else { return true }
        do {
            guard let session = try repository.session(), session.persistentModelID == pending.sessionID,
                  session.cardID == pending.cardID else { throw StudyError.noSession }
            try repository.updateDraft(text: pending.text, now: clock())
            pendingTypedDraft = nil
            if typedDraftSaveFailed { failure = nil }
            typedDraftSaveFailed = false
            return true
        } catch {
            typedDraftSaveFailed = true
            applyPendingTypedDraft()
            failure = "入力した回答を保存できませんでした。入力は画面に保持しています。再試行してください。\n" + error.localizedDescription
            return false
        }
    }
    // Acknowledges a saved and displayed change for view feedback and announcements.
    @discardableResult
    func ordering(_ action: OrderingAction) -> Bool {
        guard flushTypedDraft() else { return false }
        do {
            let before = review?.answerRevealed == true
            let previousDraft = review?.ordering
            let previousAttempts = previousDraft?.attempts ?? 0
            try repository.updateOrdering(action, now: clock())
            review = try repository.presentation(now: clock())
            if case .check = action, let state = review?.ordering,
               state.attempts > previousAttempts, let result = state.result {
                // One persisted verdict = one distinct feedback; do not also fire reveal.
                haptics.play(result == .correct ? .orderingCorrect : .orderingIncorrect,
                             mode: settings.hapticsMode)
            } else if !before && review?.answerRevealed == true {
                haptics.play(.reveal, mode: settings.hapticsMode)
            }
            return review?.ordering != previousDraft
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
    func pause() {
        celebrationRequested = false
        achievementNotice = nil
        repository.withStudyQueueReuse {
            if perform(metadata: false, changed: false, { try repository.setSessionActive(false, now: clock()) }) { showingReview = false }
        }
    }
    /// Both file and local restores must preserve the exact state being replaced.
    func restoreWithRestorePoint(_ backup: ValidatedBackup) async throws -> BackupRestoreOutcome {
        guard !snapshotWorking else { throw SnapshotBusyError() }
        guard flushTypedDraft() else { throw StudyError.noSession }
        let source = repository, revision = repository.mutationRevision
        try await createRestorePoint("完全復元")
        try Task.checkCancellation()
        guard repository === source, source.mutationRevision == revision,
              !source.context.hasChanges, pendingTypedDraft == nil else { throw RestoreSourceChanged() }
        return try restoreBackup(backup)
    }
    @discardableResult
    func restoreBackup(_ backup: ValidatedBackup) throws -> BackupRestoreOutcome {
        guard flushTypedDraft() else { throw StudyError.noSession }
        notificationJob?.cancel()
        do {
            let container = try BackupService.restore(backup, location: storageLocation, mediaStore: repository.mediaStore, now: clock())
            statisticsTask?.cancel()
            statisticsGeneration += 1
            statistics = nil
            achievementProgress = nil; achievementHistory = []
            statisticsLoading = false
            statisticsError = nil
            statisticsScope = LearningScope()
            statisticsReader = StatisticsReader(container: container)
            libraryReader = LibraryReader(container: container)
            repository = StudyRepository(container: container, mediaStore: repository.mediaStore)
            mediaDisplayNamespace = UUID()
            Task { await DisplayImageLoader.shared.clearCache() }
            showingReview = false
            failure = nil
            var warning: String?
            do { scope = try repository.homeScope(); try reload() }
            catch { warning = "復元は保存済みですが、画面を更新できませんでした。ホームで再表示してください。\n" + error.localizedDescription }
            let summary: BackupRestoreSummary?
            do { summary = try BackupRestoreSummary(context: repository.context) }
            catch {
                summary = nil
                warning = (warning.map { $0 + "\n" } ?? "") + "復元は保存済みですが、件数を確認できませんでした。復元を繰り返す必要はありません。"
            }
            return BackupRestoreOutcome(summary: summary, warning: warning)
        } catch { scheduleNotifications(); throw error }
    }
    func setNotificationEnabled(_ enabled: Bool) async {
        let original = repository
        do {
            if enabled { _ = try await notifications.enablePermission() }
            guard original === repository, !Task.isCancelled else { return }
            if settings.notification.enabled == enabled { scheduleNotifications(cards: reusableHomeCards) }
            else { updateSettings { $0.notification.enabled = enabled } }
        } catch { notificationFailure = error.localizedDescription }
    }
    func scheduleNotifications() { scheduleNotifications(cards: nil) }
    private func scheduleNotifications(cards: [QueueCard]?) {
        notificationJob?.cancel()
        notificationJob = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                let notificationCards = settings.notification.enabled ? try cards ?? repository.queueCards() : []
                let permission = try await notifications.reconcile(cards: notificationCards, options: settings.notification,
                                                                    calendar: repository.calendar, now: clock())
                guard !Task.isCancelled else { return }
                notificationPermission = permission; notificationFailure = nil
                scheduledNotificationCount = notifications.scheduledCount
            } catch {
                if !Task.isCancelled { self?.notificationFailure = error.localizedDescription }
            }
        }
    }
    func refreshQueue() {
        let succeeded = perform(metadata: false, changed: false) {
            if let draft = try repository.session(), draft.cardID == nil {
                try repository.resume(now: clock())
            }
        }
        reviewRefreshFailed = !succeeded
    }
}

private struct SnapshotBusyError: LocalizedError {
    var errorDescription: String? { "バックアップを作成中です。完了後に再試行してください。変更は行っていません。" }
}

private struct RestoreSourceChanged: LocalizedError {
    var errorDescription: String? { "復元ポイントの作成中に学習データが変わりました。置き換えずに中止しました。内容を確認し、もう一度お試しください。" }
}
