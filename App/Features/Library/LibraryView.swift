import SwiftUI
import UIKit

enum LibrarySheet: Identifiable {
    case edit(UUID), create(parent: UUID?), importing(UUID?), exporting(UUID?), editNote(NoteItem)

    var id: String {
        switch self {
        case .editNote(let item): return "note-\(item.noteID)"
        case .edit(let id): return "edit-\(id)"
        case .create(let parent): return "create-\(parent?.uuidString ?? "root")"
        case .importing(let id): return "import-\(id?.uuidString ?? "default")"
        case .exporting(let id): return "export-\(id?.uuidString ?? "default")"
        }
    }
}

private struct LibraryCardDestination: Hashable { let id: UUID }

struct LibraryView: View {
    @Bindable var store: StudyStore
    @Binding var shortcutDeck: ShortcutDeckDestination?
    var deckFilter: UUID? = nil
    private var activeDeckFilter: UUID? { conditions.deckID }
    private enum Destination: Hashable { case custom, weak, flagged }
    @State private var destination: Destination?
    @State private var practice: PracticeSession<LibraryCard>?
    @State private var filters = false
    @State private var conditions = LibrarySearchConditions()
    @State private var filteredCards: [LibraryCard] = []
    @State private var evaluatedAt = Date()
    @State private var explainingCounts = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingPausedDecks = false
    @State private var adding = false
    @State private var ocr = false
    @State private var librarySheet: LibrarySheet?
    @State private var exportRequest: DeckExportRequest?
    @State private var editMode = EditMode.inactive
    @State private var selection = Set<UUID>()
    @State private var replacing = false
    @State private var bulkEditing = false
    @State private var bulkCommitted = false

    @AppStorage("libraryExpandedDeckIDs") private var savedExpansion = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tree: LibraryTreeProjection?
    @State private var visibleRows: [LibraryTreeRow] = []
    @State private var projectionKey: ProjectionKey?
    @State private var shownExpansion = ""
    @State private var cardMarks: [UUID: CardMark] = [:]
    @State private var index: LibraryIndex?
    @State private var results = LibraryResults()
    @State private var loading = true
    @State private var libraryFailure: String?
    @State private var loadAttempt = 0

    init(store: StudyStore, shortcutDeck: Binding<ShortcutDeckDestination?>, deckFilter: UUID? = nil) {
        self.store = store
        _shortcutDeck = shortcutDeck
        self.deckFilter = deckFilter
        _conditions = State(initialValue: LibrarySearchConditions(deckID: deckFilter))
        _savedExpansion = AppStorage(wrappedValue: "", "libraryExpandedDeckIDs.\(store.storageLocation.canonicalStore.lastPathComponent)")
    }

    private var usesCardResults: Bool {
        guard conditions.hasFilters else { return false }
        var onlySidebar = LibrarySearchConditions(text: conditions.text)
        onlySidebar.deckID = deckFilter
        return conditions != onlySidebar
    }
    private var hasSearch: Bool { usesCardResults || !conditions.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canUseResults: Bool { !loading && libraryFailure == nil && projectionKey == request.key }
    private var validDeck: Bool { activeDeckFilter == nil || store.decks.contains { $0.id == activeDeckFilter } }

    private func clearSearch() {
        conditions = LibrarySearchConditions()
        selection.removeAll()
        editMode = .inactive
    }

    private var emptyLibrary: some View {
        let isFirstCard = (index?.cardCount ?? 0) == 0 && !hasSearch
        return ContentUnavailableView {
            Label(isFirstCard ? "カードがありません" : (hasSearch ? "検索結果がありません" : "このデッキにはカードがありません"),
                  systemImage: hasSearch && !isFirstCard ? "magnifyingglass" : "rectangle.on.rectangle")
        } description: {
            Text(isFirstCard ? "問題と解答を登録して、学習を始めましょう。" : (hasSearch ? "問題・解答・デッキ・タグの検索条件を変えてください。" : "このデッキと下位デッキにカードを追加できます。"))
        } actions: {
            if isFirstCard || !hasSearch {
                Button(activeDeckFilter == nil ? "カードを追加" : "このデッキにカードを追加") {
                    selection.removeAll(); editMode = .inactive; adding = true
                }
                .buttonStyle(PrimaryActionStyle()).disabled(!validDeck)
                .accessibilityIdentifier("emptyLibraryAdd")
                if isFirstCard {
                    Button("インポート") { selection.removeAll(); editMode = .inactive; librarySheet = .importing(activeDeckFilter) }
                        .buttonStyle(SecondaryActionStyle()).disabled(!validDeck).accessibilityIdentifier("emptyLibraryImport")
                }
            }
            if hasSearch {
                Button("検索条件をクリア", action: clearSearch)
                    .buttonStyle(SecondaryActionStyle()).accessibilityIdentifier("emptyLibraryClearSearch")
            }
            if activeDeckFilter != nil && !hasSearch {
                Button("デッキの絞り込みを解除", action: clearSearch)
                    .buttonStyle(SecondaryActionStyle()).accessibilityIdentifier("emptyLibraryClearDeck")
            }
        }
    }

    private struct Request: Equatable {
        let key: ProjectionKey
        let tab: Int
        let expansion: String
    }
    private struct ProjectionKey: Equatable {
        let revision: Int
        let conditions: LibrarySearchConditions
        let perCard: Bool
        let attempt: Int
    }
    private var request: Request {
        let key = ProjectionKey(revision: store.dataRevision, conditions: conditions,
                                perCard: usesCardResults, attempt: loadAttempt)
        return Request(key: key, tab: store.selectedTab, expansion: savedExpansion)
    }

    // Keep entire top-level subtrees together. Paused children of active roots
    // remain under their parent and use the existing per-deck disclosure.
    private var partitionedRows: (active: [LibraryTreeRow], paused: [LibraryTreeRow]) {
        guard projectionKey == request.key, libraryFailure == nil, !usesCardResults else { return ([], []) }
        guard !hasSearch, activeDeckFilter == nil else { return (visibleRows, []) }
        var active: [LibraryTreeRow] = [], paused: [LibraryTreeRow] = [], inPausedRoot = false
        for row in visibleRows {
            if row.depth == 0 { inPausedRoot = row.deck?.isStudyPaused == true }
            if inPausedRoot { paused.append(row) } else { active.append(row) }
        }
        return (active, paused)
    }
    private func libraryRows(_ rows: [LibraryTreeRow]) -> some View {
        ForEach(rows) { row in
            LibraryTreeRowView(row: row, store: store,
                cardRow: row.note.map { LibraryCardRow(card: $0.card, index: index,
                    flag: cardMarks[$0.card.id]?.flag, groupedCount: $0.cardIDs.count, groupedSuspended: $0.suspendedCount) },
                isEditing: editMode.isEditing, hasSearch: hasSearch,
                isSelected: row.note.map { $0.cardIDs.isSubset(of: selection) } ?? false,
                isPartiallySelected: row.note.map { !selection.isDisjoint(with: $0.cardIDs) } ?? false,
                savedExpansion: $savedExpansion, selection: $selection,
                librarySheet: $librarySheet, exportRequest: $exportRequest)
                .equatable()
        }
    }
    private func selectionBar(rows: (active: [LibraryTreeRow], paused: [LibraryTreeRow])) -> some View {
        let visible = rows.active.reduce(0) { $0 + ($1.note?.cardIDs.count ?? 0) }
            + (showingPausedDecks ? rows.paused.reduce(0) { $0 + ($1.note?.cardIDs.count ?? 0) } : 0)
        let hidden = usesCardResults ? 0 : results.cardCount - visible
        return VStack(spacing: 4) {
            LibrarySearchActions {
                HStack {
                    Text("選択: \(selection.count)枚")
                        .font(.subheadline).accessibilityIdentifier("searchSelectionCount")
                    Spacer()
                    Button("完了", action: finishSelection)
                        .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("finishSearchSelection")
                }
            }
            if canUseResults && hidden > 0 {
                Text("全選択には折り畳み内の\(hidden)枚も含まれます。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button("検索して置換") { replacing = true }.disabled(!canUseResults)
                Menu("選択", systemImage: "checkmark.circle") {
                    Button(hasSearch || activeDeckFilter != nil
                           ? "検索結果をすべて選択（\(results.cardCount)枚）" : "全\(results.cardCount)枚を選択") {
                        selection = results.cardIDs
                    }.disabled(!canUseResults).accessibilityIdentifier("selectAllLibraryCards")
                    Button("選択を解除") { selection.removeAll() }.disabled(selection.isEmpty)
                }
                Spacer()
                Button("一括操作") { bulkCommitted = false; bulkEditing = true }
                    .buttonStyle(.borderedProminent).tint(Color("PrimaryAction")).foregroundStyle(Color.white)
                    .disabled(selection.isEmpty || !canUseResults).accessibilityIdentifier("openBulkManagement")
            }.frame(minHeight: 44)
        }.padding(.horizontal).padding(.vertical, 8).background(.regularMaterial)
    }

    private func load(_ wanted: Request) async {
        guard wanted.tab == 1, wanted == request else { return }
        let key = wanted.key, revision = key.revision
        loading = true
        libraryFailure = nil
        defer { if !Task.isCancelled, wanted == request { loading = false } }
        do {
            let query = key.conditions.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty && projectionKey?.conditions.text != key.conditions.text {
                try await Task.sleep(for: .milliseconds(150))
            }
            try Task.checkCancellation()
            let found: LibraryResults, loaded: LibraryIndex
            var projection: LibraryTreeProjection?
            var rows: [LibraryTreeRow] = [], cards: [LibraryCard] = []
            let now = store.clock()
            if key.perCard {
                (found, cards, loaded) = try await store.libraryReader.filteredCards(
                    key.conditions, revision: revision, now: now, calendar: store.repository.calendar,
                    dayStartHour: store.settings.dayStartHour)
            } else {
                let current: LibraryTreeProjection
                if projectionKey == key, let tree {
                    found = results
                    current = tree
                } else {
                    let allowed = try key.conditions.deckID.map { try store.repository.descendants(of: $0) }
                    let decks = store.decks.filter { allowed?.contains($0.id) ?? true }
                    (found, current) = try await store.libraryReader.projection(
                        decks: decks, query: query, revision: revision, deckIDs: allowed)
                }
                projection = current
                let expanded = LibraryTreeProjection.expandedIDs(wanted.expansion)
                rows = try await store.libraryReader.rows(projection: current, expanded: expanded)
                let requested = query.isEmpty ? Set(rows.filter(\.expanded).compactMap { $0.deck?.id })
                                              : Set(found.cardsByDeck.keys)
                loaded = try await store.libraryReader.contents(revision: revision, deckIDs: requested)
            }
            try Task.checkCancellation()
            guard wanted == request else { return }
            let preparation = PerformanceProbe.begin("Library.preparePublish")
            let marks: [UUID: CardMark]
            let validSelection: Set<UUID>
            do {
                defer { PerformanceProbe.end(preparation) }
                marks = Dictionary(uniqueKeysWithValues: (try store.repository.options().cardMarks ?? []).map { ($0.cardID, $0) })
                validSelection = selection.isEmpty ? [] : selection.intersection(found.cardIDs)
            }
            let publish = PerformanceProbe.begin("Library.publish")
            defer { PerformanceProbe.end(publish) }
            let animate = projectionKey == key && shownExpansion != wanted.expansion
            cardMarks = marks
            index = loaded; results = found; tree = projection; projectionKey = key
            filteredCards = cards; evaluatedAt = now
            withAnimation(animate && !reduceMotion ? .easeInOut(duration: 0.18) : nil) { visibleRows = rows }
            shownExpansion = wanted.expansion
            if !hasSearch {
                let expanded = LibraryTreeProjection.expandedIDs(wanted.expansion)
                let valid = expanded.intersection(Set(store.decks.map(\.id)))
                if valid != expanded { savedExpansion = LibraryTreeProjection.saveExpanded(valid) }
            }
            selection = validSelection
        } catch is CancellationError { }
        catch { if !Task.isCancelled, wanted == request { libraryFailure = error.localizedDescription } }
    }

    private var searchHeader: some View {
        Section {
            HStack {
                Text("\(index?.noteCount ?? 0)ノート / \(index?.cardCount ?? 0)枚")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("libraryTotalCounts")
                Spacer(minLength: 4)
                Button("絞り込み", systemImage: conditions.hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                    filters = true
                }.buttonStyle(.borderless).accessibilityIdentifier("libraryFilters")
                // iPhone hides the navigation bar actions while search is active.
                LibrarySearchActions {
                    if !editMode.isEditing {
                        Menu("検索結果の操作", systemImage: "ellipsis.circle") {
                            practiceAction
                            cardActions
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("searchResultMenu")
                    }
                }
            }
            if conditions.hasFilters {
                LibraryFilterChips(store: store, conditions: $conditions, clearAll: clearSearch)
            }
            if hasSearch && canUseResults {
                VStack(alignment: .leading, spacing: 4) {
                    Text("検索結果 \(results.noteCount)ノート / \(results.cardCount)枚")
                        .accessibilityIdentifier("libraryFilteredCounts")
                    Text(usesCardResults ? "カード1枚ずつ表示" : "同じ問題のカードは1行にまとめて表示")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if conditions.usesCurrentTime {
                    HStack {
                        Text("評価時刻 " + evaluatedAt.formatted(date: .omitted, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("現在時刻で再評価") { loadAttempt += 1 }.font(.subheadline).buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    @ViewBuilder private var cardRows: some View {
        ForEach(filteredCards) { card in
            let row = LibraryCardRow(card: card, index: index, flag: cardMarks[card.id]?.flag)
            if editMode.isEditing {
                Button {
                    if !selection.insert(card.id).inserted { selection.remove(card.id) }
                } label: {
                    HStack {
                        Image(systemName: selection.contains(card.id) ? "checkmark.circle.fill" : "circle")
                        row.equatable()
                    }.foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(selection.contains(card.id) ? "選択中" : "未選択")
            } else {
                NavigationLink(value: LibraryCardDestination(id: card.id)) {
                    VStack(alignment: .leading, spacing: 3) {
                        row.equatable()
                        Text(index?.notes[card.noteID]?.deckName ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                }.modifier(LibraryQuickEdit(store: store, cardID: card.id, count: row.content.siblingCount) {
                    librarySheet = .editNote($0)
                })
            }
        }
    }

    private func startPractice() {
        guard canUseResults else { return }
        let now = store.clock()
        let paused = Set(store.decks.lazy.filter(\.isEffectivelyStudyPaused).map(\.id))
        // Keep result order and metadata only. A large search can include the
        // entire library, so load the question and answer one card at a time.
        let cards = usesCardResults ? filteredCards : store.decks.flatMap { results.cardsByDeck[$0.id] ?? [] }
        let eligible = cards.filter { card in
            !card.isSuspended && !paused.contains(card.deckID) &&
            (cardMarks[card.id]?.hiddenUntil ?? .distantPast) <= now
        }
        guard !eligible.isEmpty else { store.failure = StudyError.noAvailableCards.localizedDescription; return }
        practice = PracticeSession(cards: eligible)
    }

    private var shouldRefresh: Bool {
        conditions.usesCurrentTime && scenePhase == .active && store.selectedTab == 1 &&
            !editMode.isEditing && !filters && !replacing && !bulkEditing && practice == nil && librarySheet == nil
    }

    var body: some View {
        let interval = PerformanceProbe.begin("Library.listBody")
        defer { PerformanceProbe.end(interval) }
        let rows = partitionedRows
        let wanted = request
        return NavigationStack {
            List {
                searchHeader
                if let libraryFailure {
                    Label(libraryFailure, systemImage: "exclamationmark.triangle")
                    Button("再読み込み") { loadAttempt += 1 }
                } else if projectionKey != wanted.key {
                    ProgressView(hasSearch ? "検索中" : "カードを読み込み中")
                } else {
                    if results.cardCount == 0 { emptyLibrary }
                    if usesCardResults {
                        cardRows
                    } else {
                        libraryRows(rows.active)
                        if !rows.paused.isEmpty {
                            DisclosureGroup("休止中のデッキ", isExpanded: $showingPausedDecks) {
                                libraryRows(rows.paused)
                            }
                        }
                    }
                }
            }
            .task(id: wanted) { await load(wanted) }
            .task(id: shouldRefresh) {
                guard shouldRefresh else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    if shouldRefresh { loadAttempt += 1 }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && shouldRefresh { loadAttempt += 1 }
            }
            .onAppear {
                if store.sessionStudyPaused || store.homeStudyPaused ||
                    store.decks.contains(where: { $0.id == store.scope.deckID && $0.isEffectivelyStudyPaused }) {
                    showingPausedDecks = true
                }
            }
            .environment(\.editMode, $editMode)
            .onChange(of: deckFilter) { _, id in
                conditions.deckID = id; conditions.descendants = true
                selection.removeAll(); editMode = .inactive
            }
            .onChange(of: conditions) { _, _ in selection.removeAll() }
            .onChange(of: editMode) { _, mode in if !mode.isEditing { selection.removeAll() } }
            .safeAreaInset(edge: .bottom) {
                if editMode.isEditing {
                    selectionBar(rows: rows)
                }
            }
            .searchable(text: $conditions.text, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "問題・解答・デッキ・タグを検索")
            .navigationTitle(editMode.isEditing ? "カードを選択" : "ライブラリ")
            .onDisappear { selection.removeAll(); editMode = .inactive }
            .navigationDestination(item: $shortcutDeck) { destination in
                ShortcutDeckContentsView(store: store, deckID: destination.id)
            }
            .navigationDestination(for: LibraryCardDestination.self) { route in
                NoteDetailView(store: store, cardID: route.id)
            }
            .navigationDestination(item: $destination) { target in
                switch target {
                case .custom: CustomStudyView(store: store)
                case .weak: WeakCardListView(store: store)
                case .flagged: FlaggedCardsView(store: store)
                }
            }
            .toolbar { libraryToolbar }
            .sheet(isPresented: $filters) {
                LibraryFilterSheet(store: store, initial: conditions) { applied in
                    selection.removeAll()
                    conditions = applied
                    loadAttempt += 1
                }
            }
            .sheet(item: $practice) { session in
                WeakPracticeView(store: store, initial: session,
                                 conditions: "対象カード\(session.cards.count)枚・練習のみ", customSearch: true) { card in
                    guard let item = try store.repository.noteItems(cardID: card.id).first else { throw StudyError.missingRecord }
                    guard !item.isSuspended, (item.hiddenUntil ?? .distantPast) <= store.clock() else { throw StudyError.noAvailableCards }
                    return item
                }
            }
            .alert("登録枚数の見方", isPresented: $explainingCounts) {
                Button("閉じる", role: .cancel) {}
            } message: {
                Text("ノートは問題と解答のまとまり、カードは出題単位です。反転・穴埋め・画像マスクで1ノートから複数枚を作れます。登録枚数は今日の学習枚数や回答回数とは別です。")
            }
            .sheet(isPresented: $bulkEditing, onDismiss: {
                if bulkCommitted { selection.removeAll(); editMode = .inactive }
                if conditions.usesCurrentTime { loadAttempt += 1 }
            }) {
                BulkManagementView(store: store, selection: $selection, didCommit: { bulkCommitted = true }) { committed in
                    if committed { selection.removeAll(); editMode = .inactive }
                    bulkEditing = false
                }
            }
            .sheet(isPresented: $replacing) {
                TextReplacementView(store: store, resultIDs: results.cardIDs, selectedIDs: selection, initialDeckID: activeDeckFilter)
            }
            .sheet(isPresented: $adding) { NoteEditorView(store: store, item: nil, initialDeckID: activeDeckFilter) }
            .sheet(item: $librarySheet) { destination in
                switch destination {
                case .editNote(let item):
                    NoteEditorView(store: store, item: item)
                case .edit(let id):
                    NavigationStack { DeckEditorView(store: store, deckID: id) }
                case .create(let parent):
                    NavigationStack {
                        DeckEditorView(store: store, deckID: nil, initialParentID: parent) {
                            if let parent, !hasSearch {
                                let expanded = LibraryTreeProjection.expandedIDs(savedExpansion)
                                savedExpansion = LibraryTreeProjection.saveExpanded(expanded.union([parent]))
                            }
                        }
                    }
                case .importing(let id):
                    ImportView(store: store, initialDeckID: id)
                case .exporting(let id):
                    DeckExchangeView(store: store, initialDeckID: id)
                }
            }
            .sheet(isPresented: $ocr) { OCRImportView(store: store) }
        }
        .modifier(DeckExportPresentation(store: store, request: $exportRequest))
    }

    private func finishSelection() {
        selection.removeAll()
        editMode = .inactive
    }

    private var practiceAction: some View {
        Button(hasSearch ? "検索結果で練習" : "すべてのカードで練習", systemImage: "play") { startPractice() }
            .accessibilityIdentifier("libraryPractice").disabled(!canUseResults || results.cardCount == 0)
    }

    @ViewBuilder private var cardActions: some View {
        Button("検索して置換", systemImage: "text.magnifyingglass") { replacing = true }
            .disabled(!canUseResults)
        Button("カードを選択", systemImage: "checkmark.circle") {
            selection.removeAll(); editMode = .active
        }.disabled(results.cardCount == 0 || !canUseResults).accessibilityIdentifier("selectLibraryCards")
    }

    @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
        if editMode.isEditing {
            ToolbarItem(placement: .topBarLeading) {
                Text("選択: \(selection.count)枚").accessibilityIdentifier("bulkSelectionCount")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完了", action: finishSelection)
                    .accessibilityIdentifier("finishLibrarySelection")
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Menu("学習メニュー", systemImage: "books.vertical") {
                    Button("カスタム学習", systemImage: "rectangle.stack") { destination = .custom }
                    Button("苦手カード・重点練習", systemImage: "scope") { destination = .weak }
                        .accessibilityIdentifier("openWeakCards")
                    Button("フラグ付きカード", systemImage: "flag") { destination = .flagged }
                    practiceAction
                }.accessibilityIdentifier("libraryStudyMenu")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("ライブラリ操作", systemImage: "ellipsis.circle") {
                    Button("新規デッキを作成", systemImage: "folder.badge.plus") { librarySheet = .create(parent: nil) }
                        .accessibilityIdentifier("createLibraryDeck")
                    Button("文字認識", systemImage: "text.viewfinder") { ocr = true }.accessibilityIdentifier("openOCR")
                    Section {
                        Button("ファイルを取り込む", systemImage: "square.and.arrow.down") {
                            librarySheet = .importing(activeDeckFilter)
                        }.disabled(!validDeck).accessibilityIdentifier("openImport")
                        Button("デッキを書き出す", systemImage: "square.and.arrow.up") {
                            librarySheet = .exporting(activeDeckFilter)
                        }.disabled(store.decks.isEmpty).accessibilityIdentifier("openDeckExchange")
                    }
                    Section {
                        cardActions
                    }
                    Button("登録枚数の見方", systemImage: "info.circle") { explainingCounts = true }
                }.accessibilityIdentifier("libraryActions")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("カード追加", systemImage: "plus") { adding = true }.disabled(!validDeck).keyboardShortcut("n", modifiers: .command).accessibilityIdentifier("addNote")
            }
        }
    }
}

/// List creates row bodies on demand; hidden decks never render generated text.
// Compare only this row's presentation. Bindings keep actions connected to current state,
// while unrelated search text, loading, index entries and selection changes stay outside its body.
struct LibraryTreeRowView: View, Equatable {
    let row: LibraryTreeRow
    let store: StudyStore
    let cardRow: LibraryCardRow?
    let isEditing: Bool
    let hasSearch: Bool
    let isSelected: Bool
    let isPartiallySelected: Bool
    @Binding var savedExpansion: String
    @Binding var selection: Set<UUID>
    @Binding var librarySheet: LibrarySheet?
    @Binding var exportRequest: DeckExportRequest?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.row.id == rhs.row.id &&
        lhs.row.deck?.name == rhs.row.deck?.name &&
        lhs.row.deck?.isStudyPaused == rhs.row.deck?.isStudyPaused &&
        lhs.row.deck?.isDirectlyPaused == rhs.row.deck?.isDirectlyPaused &&
        lhs.row.note?.card.id == rhs.row.note?.card.id &&
        lhs.row.note?.cardIDs == rhs.row.note?.cardIDs &&
        lhs.row.depth == rhs.row.depth && lhs.row.cardCount == rhs.row.cardCount &&
        lhs.row.expanded == rhs.row.expanded && lhs.row.expandable == rhs.row.expandable &&
        lhs.cardRow == rhs.cardRow && lhs.isEditing == rhs.isEditing &&
        lhs.hasSearch == rhs.hasSearch && lhs.isSelected == rhs.isSelected &&
        lhs.isPartiallySelected == rhs.isPartiallySelected
    }

    var body: some View {
        let interval = PerformanceProbe.begin("Library.rowBody")
        defer { PerformanceProbe.end(interval) }
        return VStack(alignment: .leading, spacing: 0) {
            if let deck = row.deck {
                HStack(spacing: 2) {
                    if isEditing {
                        disclosure(deck)
                    } else {
                        disclosure(deck).contextMenu { deckActions(deck) }
                        Menu { deckActions(deck) } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(deck.name)の操作")
                        .accessibilityIdentifier("libraryDeckMenu-\(deck.id.uuidString)")
                    }
                }
            } else if let note = row.note {
                if isEditing {
                    Button {
                        if note.cardIDs.isSubset(of: selection) { selection.subtract(note.cardIDs) }
                        else { selection.formUnion(note.cardIDs) }
                    } label: {
                        HStack {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : (!isPartiallySelected ? "circle" : "minus.circle.fill"))
                            cardRow
                        }.foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isSelected ? "選択中" : "未選択")
                    .padding(.leading, CGFloat(min(row.depth, 5)) * 12)
                } else {
                    NavigationLink(value: LibraryCardDestination(id: note.card.id)) {
                        cardRow
                    }.padding(.leading, CGFloat(min(row.depth, 5)) * 12)
                    .modifier(LibraryQuickEdit(store: store, cardID: note.card.id,
                                               count: cardRow?.content.siblingCount ?? 1) { librarySheet = .editNote($0) })
                }
            }
        }
    }

    private func disclosure(_ deck: DeckTreeNode) -> some View {
        Button {
            guard row.expandable, !hasSearch else { return }
            var expanded = LibraryTreeProjection.expandedIDs(savedExpansion)
            if !expanded.insert(deck.id).inserted { expanded.remove(deck.id) }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                savedExpansion = LibraryTreeProjection.saveExpanded(expanded)
            }
            store.haptics.play(.reveal, mode: store.settings.hapticsMode)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: row.expandable ? (row.expanded ? "chevron.down" : "chevron.right") : "minus")
                    .font(.caption).frame(width: 12).accessibilityHidden(true)
                Image(systemName: row.expanded ? "folder.fill" : "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(deck.name).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    if deck.isStudyPaused {
                        Text(deck.isDirectlyPaused ? "休止中" : "親デッキが休止中").font(.caption).foregroundStyle(.secondary)
                    }
                    if row.depth >= 6 {
                        Text("第\(row.depth + 1)階層").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Text(row.cardCount == 0 ? "空" : "\(row.cardCount)枚").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            .padding(.leading, CGFloat(min(row.depth, 5)) * 12)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("階層\(row.depth + 1)、\(deck.name)、配下\(row.cardCount)枚")
        .accessibilityValue(row.expandable ? (row.expanded ? "展開中" : "折り畳み中") : "空のデッキ")
        .accessibilityHint(row.expandable ? (row.expanded ? "折り畳む" : "展開する") : "")
        .accessibilityIdentifier("libraryDeck-\(deck.id.uuidString)")
    }

    @ViewBuilder private func deckActions(_ deck: DeckTreeNode) -> some View {
        Button("デッキを編集", systemImage: "pencil") { librarySheet = .edit(deck.id) }
            .accessibilityIdentifier("deckEdit-\(deck.id.uuidString)")
        Button("子デッキを追加", systemImage: "folder.badge.plus") { librarySheet = .create(parent: deck.id) }
        if deck.isStudyPaused && !deck.isDirectlyPaused {
            Text("再開するには親デッキの休止を解除してください。")
        }
        Button(deck.isDirectlyPaused ? "学習を再開" : (deck.isStudyPaused ? "このデッキも休止" : "学習を休止"),
               systemImage: deck.isDirectlyPaused ? "play.circle" : "pause.circle") {
            store.toggleStudyPaused(deck.id)
        }
        Section {
            Button("このデッキに取り込む", systemImage: "square.and.arrow.down") { librarySheet = .importing(deck.id) }
            Button("このデッキを書き出す", systemImage: "square.and.arrow.up") {
                guard exportRequest == nil else { return }
                exportRequest = DeckExportRequest(rootID: deck.id, store: store)
            }.accessibilityIdentifier("quickDeckExport-\(deck.id.uuidString)")
        }
    }
}

private struct LibraryQuickEdit: ViewModifier {
    let store: StudyStore
    let cardID: UUID
    let count: Int
    let present: (NoteItem) -> Void

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing) {
                Button("編集", systemImage: "pencil", action: edit).tint(Color("PrimaryAction"))
            }
            .contextMenu {
                Button(count > 1 ? "問題を編集（全\(count)枚）" : "編集", systemImage: "pencil", action: edit)
            }
    }

    private func edit() {
        do {
            guard let item = try store.repository.noteItems(cardID: cardID).first else { throw StudyError.missingRecord }
            present(item)
        } catch { store.failure = error.localizedDescription }
    }
}

struct LibraryCardRow: View, Equatable {
    let content: LibraryRowContent
    var flag: CardFlag? = nil
    let groupedCount: Int?
    let groupedSuspended: Int

    init(card: LibraryCard, index: LibraryIndex?, flag: CardFlag? = nil,
         groupedCount: Int? = nil, groupedSuspended: Int = 0) {
        self.groupedCount = groupedCount
        self.groupedSuspended = groupedSuspended
        content = index?.rowContents[card.id] ?? LibraryRowContent(question: "カードを表示できません",
            kindTitle: index?.notes[card.noteID]?.kind.title ?? "", siblingCount: index?.siblingCounts[card.noteID] ?? 1,
            isSuspended: card.isSuspended)
        self.flag = flag
    }

    private var suspensionLabel: String {
        if let groupedCount, groupedCount > 1 {
            return groupedSuspended == 0 ? "" : " · \(groupedSuspended)枚停止中"
        }
        return content.isSuspended ? " · 停止中" : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let flag { CardFlagLabel(flag: flag) }
            Text(content.question).lineLimit(2)
            if let groupedCount, content.siblingCount > 1 {
                Text(groupedCount == content.siblingCount
                     ? "この問題から\(groupedCount)枚" : "一致 \(groupedCount)枚 / この問題から全\(content.siblingCount)枚")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(content.kindTitle + suspensionLabel)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct NoteDetailView: View {
    @Bindable var store: StudyStore
    let cardID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var deletion: Deletion?
    @State private var deleting = false
    @State private var item: NoteItem?
    @State private var siblings: [Sibling] = []
    private struct Sibling: Identifiable { let id: UUID; let title: String }
    private struct Deletion {
        let noteID: UUID
        let cardIDs: Set<UUID>
        let revision: Int
        let repository: StudyRepository
        var title: String { "この問題とカード\(cardIDs.count)枚を削除しますか？" }
    }
    @State private var detailFailure: String?

    var body: some View {
        Group {
            if let item {
                List {
                    if siblings.count > 1 {
                        Picker("表示するカード", selection: Binding(get: { item.cardID }, set: load)) {
                            ForEach(siblings) { sibling in Text(sibling.title).tag(sibling.id) }
                        }.accessibilityIdentifier("noteSiblingPicker")
                    }
                    Section("問題") { Text(item.content.question).textSelection(.enabled) }
                    if let id = item.sourceContent.imageID {
                        Section("画像") {
                            if let url = try? store.repository.assetURL(id: id) {
                                AsyncStudyImageView(file: url, namespace: store.mediaDisplayNamespace, revision: store.dataRevision, identity: id.uuidString, masks: item.kind == .imageOcclusion ? (item.sourceContent.masks ?? []) : [],
                                               targetID: UUID(uuidString: String(item.variantKey.dropFirst("image:".count))),
                                               hideAll: item.sourceContent.hideAllMasks ?? true, revealed: true)
                            } else { Label("画像を読み込めません。編集から写真を再選択してください。", systemImage: "exclamationmark.triangle") }
                        }
                    }
                    Section("解答") { Text(item.content.answer).textSelection(.enabled) }
                    if !item.content.explanation.isEmpty { Section("解説") { Text(item.content.explanation) } }
                    if !item.tagNames.isEmpty { Section("タグ") { Text(item.tagNames.joined(separator: "、")) } }
                    Section("このカードだけ") {
                        Toggle("無期限で停止", isOn: Binding(get: { item.isSuspended }, set: { value in
                            store.perform { try store.repository.setSuspended(cardID: item.cardID, value: value, now: store.clock()) }
                        })).accessibilityIdentifier("suspendNoteCard")
                        CardMarkControls(store: store, item: item)
                    }
                    Section("学習状態") {
                        LabeledContent("形式", value: item.kind.title)
                        LabeledContent("回答方法", value: item.responseMode.title)
                        LabeledContent("状態", value: LearningStatePresentation(state: item.summary.state).title)
                            .accessibilityIdentifier("noteState")
                        Text(LearningStatePresentation(state: item.summary.state).explanation)
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(LearningStatePresentation(state: item.summary.state).availability(suspended: item.isSuspended, due: item.summary.dueDate, now: store.clock()))
                            .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("noteAvailability")
                        LabeledContent("このカードの延べ回答回数", value: "\(item.summary.repetitions)回")
                        LabeledContent("忘却回数", value: "\(item.summary.lapses)")
                        if item.summary.state != "new" {
                            LabeledContent("次回復習", value: item.summary.dueDate.formatted())
                                .accessibilityIdentifier("noteDue")
                        }
                    }
                    Section {
                        if siblings.count > 1 {
                            Text("同じ問題から作った\(siblings.count)枚すべてが編集・削除の対象です。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("この問題とカード\(siblings.count)枚を削除", role: .destructive) {
                            deletion = Deletion(noteID: item.noteID, cardIDs: Set(siblings.map(\.id)),
                                                revision: store.repository.mutationRevision, repository: store.repository)
                        }.accessibilityIdentifier("deleteNote")
                    } header: { Text("問題全体") }
                }
                .disabled(deleting)
                .navigationBarBackButtonHidden(deleting)
                .navigationTitle(item.kind.title)
                .toolbar {
                    Button(siblings.count > 1 ? "編集（全\(siblings.count)枚）" : "編集") { editing = true }
                        .disabled(deleting).accessibilityIdentifier("editNote")
                }
                .sheet(isPresented: $editing) { NoteEditorView(store: store, item: item) }
                .confirmationDialog(deletion?.title ?? "", isPresented: Binding(
                    get: { deletion != nil }, set: { if !$0 { deletion = nil } }
                ), titleVisibility: .visible, presenting: deletion) { target in
                    Button("削除", role: .destructive) { delete(target) }
                    Button("キャンセル", role: .cancel) {}
                } message: { _ in
                    Text("関連する編集・回答下書きも削除されます。過去の回答履歴は残ります。")
                }
            } else if let detailFailure {
                ContentUnavailableView("カードを読み込めません", systemImage: "exclamationmark.triangle", description: Text(detailFailure))
            } else { ContentUnavailableView("カードがありません", systemImage: "rectangle") }
        }
        .task(id: store.dataRevision) {
            if !deleting { load(item?.cardID ?? cardID) }
        }
    }

    private func load(_ id: UUID) {
        do {
            let repository = store.repository
            var loaded = try repository.noteItems(cardID: id).first
            // Editing can remove the currently displayed reverse, mask or cloze.
            // Stay on the same note, never switch to an unrelated search result.
            if loaded == nil, let previous = item, let next = try repository.siblingVariants(noteID: previous.noteID).values.first {
                loaded = try repository.noteItems(cardID: next).first
            }
            guard let loaded else { item = nil; siblings = []; return }
            let ids = try repository.siblingVariants(noteID: loaded.noteID)
            let ordered = try CardGeneration.variants(kind: loaded.kind, content: loaded.sourceContent)
            let keys = ordered + Set(ids.keys).subtracting(ordered).sorted()
            siblings = keys.enumerated().compactMap { index, variant in
                guard let id = ids[variant] else { return nil }
                let title: String
                switch loaded.kind {
                case .basic, .written: title = variant == "basic:reverse" ? "裏から表" : "表から裏"
                case .cloze: title = "穴埋め \(variant.dropFirst("cloze:".count))"
                case .imageOcclusion: title = "マスク \(index + 1)"
                }
                return Sibling(id: id, title: title)
            }
            guard siblings.contains(where: { $0.id == loaded.cardID }) else { throw StudyError.missingRecord }
            item = loaded; detailFailure = nil
        } catch { detailFailure = error.localizedDescription; item = nil; siblings = [] }
    }

    private func delete(_ target: Deletion) {
        guard !deleting else { return }
        deleting = true
        Task {
            defer { deleting = false }
            do {
                guard target.repository === store.repository,
                      target.revision == store.repository.mutationRevision else { throw BulkEditError.staleSelection }
                try await store.createRestorePoint("問題の削除")
                var committed = false
                store.perform {
                    guard target.repository === store.repository,
                          target.revision == store.repository.mutationRevision else { throw BulkEditError.staleSelection }
                    try store.repository.deleteNote(id: target.noteID, expectedCardIDs: target.cardIDs)
                    committed = true
                }
                if committed { dismiss() } else { load(item?.cardID ?? cardID) }
            } catch {
                store.failure = error.localizedDescription
                load(item?.cardID ?? cardID)
            }
        }
    }
}


private enum BulkOperation: String, CaseIterable {
    case move, addTags, removeTags, suspend, resume, delete
    var title: String {
        switch self {
        case .move: return "デッキ移動"
        case .addTags: return "タグ追加"
        case .removeTags: return "タグ除去"
        case .suspend: return "停止"
        case .resume: return "再開"
        case .delete: return "ノート削除"
        }
    }
}

private struct BulkManagementView: View {
    @Bindable var store: StudyStore
    @Binding var selection: Set<UUID>
    let didCommit: () -> Void
    let close: (Bool) -> Void
    @State private var operation = BulkOperation.move
    @State private var destination: UUID?
    @State private var tagText = ""
    @State private var removedTags = Set<UUID>()
    @State private var preview: BulkEditPreview?
    @State private var result: LibraryOperationCompletion?
    @State private var failure: String?
    @State private var confirmDelete = false
    @State private var checkpointWorking = false
    private var action: BulkEditAction? {
        switch operation {
        case .move: return destination.map(BulkEditAction.move)
        case .addTags: return .addTags(tagText.components(separatedBy: CharacterSet(charactersIn: ",、\n")))
        case .removeTags: return .removeTags(removedTags)
        case .suspend: return .suspended(true)
        case .resume: return .suspended(false)
        case .delete: return .deleteNotes
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    LibraryOperationCompletionSection(store: store, result: result, identifier: "bulkResult")
                    Button("ライブラリへ戻る") { close(true) }.accessibilityIdentifier("closeBulkResult")
                } else {
                    Section {
                        Text("選択したカード \(selection.count)枚")
                        Picker("操作", selection: $operation) {
                            ForEach(BulkOperation.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.accessibilityIdentifier("bulkOperation")
                        if operation == .move {
                            DeckSelectionField("移動先", decks: store.decks, selection: $destination).accessibilityIdentifier("bulkDestination")
                        } else if operation == .addTags {
                            TextField("追加タグ（カンマ区切り）", text: $tagText).accessibilityIdentifier("bulkTagInput")
                        } else if operation == .removeTags {
                            if store.tags.isEmpty { Text("登録済みのタグがありません。") }
                            ForEach(store.tags) { tag in
                                Toggle(tag.name, isOn: Binding(get: { removedTags.contains(tag.id) }, set: { value in
                                    if value { removedTags.insert(tag.id) } else { removedTags.remove(tag.id) }
                                }))
                            }
                        }
                        Button("変更プレビュー") { prepare() }.disabled(action == nil).accessibilityIdentifier("previewBulkEdit")
                    }
                    if let preview {
                        Section("変更プレビュー") {
                            if preview.additionalCount > 0 {
                                Label("選択\(preview.selectedCount)枚 → 対象\(preview.targetCount)枚", systemImage: "exclamationmark.triangle")
                                    .font(.headline).accessibilityIdentifier("bulkExpandedCount")
                                Text("同じ問題から作った、選択していない\(preview.additionalCount)枚も対象です。")
                            }
                            if case .suspended = preview.action {
                                Text("対象 \(preview.targetCount)枚").accessibilityIdentifier("bulkTargetCounts")
                                Text("変更: \(preview.changedCount)枚").accessibilityIdentifier("bulkChangeCounts")
                            } else {
                                Text("対象 \(preview.notes.count)ノート・\(preview.targetCount)枚").accessibilityIdentifier("bulkTargetCounts")
                                Text("変更: \(preview.changedNotes.count)ノート・\(preview.changedCount)枚").accessibilityIdentifier("bulkChangeCounts")
                            }
                            Text(preview.detail)
                            if preview.changedCount == 0 { Text("変更対象はありません。すでに指定した状態です。") }
                            DisclosureGroup("対象ノートを確認（\(preview.rows.count)件）") {
                                ForEach(preview.rows) { row in
                                    VStack(alignment: .leading) {
                                        Text(row.question).lineLimit(3)
                                        Text("\(row.deck) · \(row.cardCount)枚").font(.caption)
                                    }
                                }
                            }
                            Button(preview.action.title, role: preview.action == .deleteNotes ? .destructive : nil) {
                                if preview.action == .deleteNotes { confirmDelete = true } else { commit(preview) }
                            }.disabled(preview.changedCount == 0).accessibilityIdentifier("applyBulkEdit")
                        }
                    }
                }
            }
            .disabled(checkpointWorking)
            .interactiveDismissDisabled(checkpointWorking)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("一括操作")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { close(result != nil) }.disabled(checkpointWorking).accessibilityIdentifier("closeBulkManagement") }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完了") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }.accessibilityIdentifier("dismissBulkKeyboard") }
            }
            .onChange(of: selection) { _, _ in
                confirmDelete = false
                preview = nil
            }
            .onChange(of: operation) { _, _ in preview = nil }
            .onChange(of: destination) { _, _ in preview = nil }
            .onChange(of: tagText) { _, _ in preview = nil }
            .onChange(of: removedTags) { _, _ in preview = nil }
            .confirmationDialog("対象ノートと兄弟カードを削除しますか？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("ノートを削除", role: .destructive) { if let preview { commit(preview) } }.accessibilityIdentifier("confirmBulkDelete")
                Button("キャンセル", role: .cancel) {}
            } message: { Text("\(preview?.notes.count ?? 0)ノート・\(preview?.cards.count ?? 0)枚と関連編集下書きが削除されます。過去の回答履歴は残ります。") }
            .alert("一括操作を確定できません", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("閉じる", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
    }
    private func prepare() {
        guard let action else { return }
        do { preview = try store.repository.previewBulkEdit(cardIDs: selection, action: action) }
        catch { preview = nil; failure = error.localizedDescription }
    }
    private func matchesSelection(_ value: BulkEditPreview) -> Bool {
        guard selection == value.selection, preview?.selection == value.selection else {
            preview = nil
            failure = "選択対象が変わりました。もう一度プレビューを確認してください。"
            return false
        }
        return true
    }
    private func commit(_ value: BulkEditPreview) {
        guard result == nil, !checkpointWorking, matchesSelection(value) else { return }
        checkpointWorking = true
        Task {
            defer { checkpointWorking = false }
            do { try await store.createRestorePoint("ライブラリの一括操作") }
            catch { failure = error.localizedDescription; return }
            // The restore point can suspend while the library refreshes its selection.
            guard matchesSelection(value) else { return }
            let targetName = operation == .move ? store.decks.first(where: { $0.id == destination })?.name : nil
            var receipt: BulkEditResult?
            let refreshed = store.perform { receipt = try store.repository.applyBulkEdit(value, now: store.clock()) }
            if let receipt {
                didCommit()
                result = LibraryOperationCompletion(operation: operation.title, notes: receipt.changedNotes,
                    cards: receipt.changedCards, targetName: targetName,
                    destinationID: operation == .move ? destination : nil,
                    warning: refreshed ? nil : "変更は保存済みですが、画面を更新できません。アプリを開き直してください。再実行は不要です。")
                if result?.isSuccess == true { store.haptics.play(.noteSaved, mode: store.settings.hapticsMode) }
                preview = nil
            } else { preview = nil; failure = store.failure ?? "変更は確定されていません。" }
            store.failure = nil
        }
    }
}


private struct WeakCardListView: View {
    @Bindable var store: StudyStore
    @State private var scope = LearningScope()
    @State private var days = 30
    @State private var rows: [WeakCardItem] = []
    @State private var failure: String?
    @State private var practice: WeakPracticeSession?

    var body: some View {
        List {
            Section("絞り込み") {
                DeckSelectionField("デッキ（子孫を含む）", decks: store.decks, selection: $scope.deckID, nilTitle: "すべてのデッキ", includesDescendants: true)
                Picker("履歴の期間", selection: $days) {
                    ForEach([7, 30, 90, 0], id: \.self) { Text($0 == 0 ? "全期間" : "\($0)日").tag($0) }
                }

            }
            ContextualTagFilterSections(store: store, scope: $scope)
            Section {
                Text("直近Again、Again2回以上、3回答以上でAgain割合30%以上・難易度8以上・推定想起確率75%未満を基準に抽出します。停止中・未学習は除外します。タグはすべて含む条件です。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("重点練習では復習予定・FSRS・回答履歴・今日の学習枚数を変更しません。正式な評価はホームの通常学習で行います。")
                    .font(.footnote)
                Button("重点練習を始める") {
                    do {
                        practice = try store.repository.weakPractice(scope: scope, days: days == 0 ? nil : days, now: store.clock())
                        failure = nil
                    } catch { failure = error.localizedDescription }
                }.disabled(rows.isEmpty).accessibilityIdentifier("startWeakPractice")
                Text("兄弟カードは通常の同日抑制に加え、練習内でも1ノート1枚に制限します（短期学習は例外）。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let failure { Section { Text(failure).foregroundStyle(.red); Button("再試行") { refresh() } } }
            if rows.isEmpty && failure == nil { Text("この条件の苦手カードはありません。期間やデッキ・タグを変更してください。") }
            Section("苦手カード：\(rows.count)枚") {
                ForEach(rows) { row in
                    NavigationLink { NoteDetailView(store: store, cardID: row.id) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.card.content.question).lineLimit(2)
                            Text(row.card.deckName).font(.caption).foregroundStyle(.secondary)
                            ForEach(row.evidence.reasons, id: \.self) { Text($0).font(.footnote) }
                        }
                    }
                }
            }
        }
        .navigationTitle("苦手カード")
        .task { refresh() }
        .onChange(of: scope) { _, _ in refresh() }
        .onChange(of: days) { _, _ in refresh() }
        .sheet(item: $practice, onDismiss: { refresh() }) { session in
            WeakPracticeView(store: store, initial: session, conditions: practiceConditions) { $0 }
        }
    }
    private var practiceConditions: String {
        let deck = scope.deckID.flatMap { id in store.decks.first { $0.id == id }?.name } ?? "すべてのデッキ"
        let period = days == 0 ? "全期間" : "直近\(days)日"
        let tags = scope.tagIDs.compactMap { id in store.tags.first { $0.id == id }?.name }
        let tagDescription = tags.isEmpty ? "タグ指定なし" : "タグ：" + tags.joined(separator: "、") + "（すべて含む）"
        return "\(deck)（子孫を含む）・\(period)・\(tagDescription)"
    }
    private func refresh() {
        do { rows = try store.repository.weakCards(scope: scope, days: days == 0 ? nil : days, now: store.clock()); failure = nil }
        catch { rows = []; failure = error.localizedDescription }
    }
}

private struct WeakPracticeView<Card: Identifiable>: View where Card.ID == UUID {
    @Bindable var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    @State private var session: PracticeSession<Card>
    @State private var item: NoteItem?
    @State private var failure: String?
    let conditions: String
    let customSearch: Bool
    let load: (Card) throws -> NoteItem
    init(store: StudyStore, initial: PracticeSession<Card>, conditions: String, customSearch: Bool = false,
         load: @escaping (Card) throws -> NoteItem) {
        self.load = load
        self.conditions = conditions
        self.customSearch = customSearch
        self.store = store; _session = State(initialValue: initial)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("練習のみ・復習予定と学習履歴は変更しません")
                        .font(.footnote).foregroundStyle(.secondary)
                    if session.current != nil, let failure {
                        Text(failure)
                        Button("再読み込み", action: showCurrentCard)
                    } else if let item, item.cardID == session.current?.id, store.decks.first(where: { $0.id == item.deckID })?.isEffectivelyStudyPaused == true {
                        Text("このデッキは学習を休止しています。下書きは保持しています。ライブラリのデッキ行の「…」から再開してください。")
                    } else if let item, item.cardID == session.current?.id {
                        Text("\(session.index + 1)／\(session.cards.count)枚")
                        Text(item.content.question).font(.title2).accessibilityIdentifier("weakPracticeQuestion")
                        if let id = item.sourceContent.imageID {
                            if let url = try? store.repository.assetURL(id: id) {
                                AsyncStudyImageView(file: url, namespace: store.mediaDisplayNamespace, revision: store.dataRevision, identity: id.uuidString, masks: item.kind == .imageOcclusion ? item.sourceContent.masks ?? [] : [],
                                    targetID: UUID(uuidString: String(item.variantKey.dropFirst("image:".count))),
                                    hideAll: item.sourceContent.hideAllMasks ?? true, revealed: session.revealed)
                            } else { Text("画像を読み込めません。ライブラリで画像を確認してください。") }
                        }
                        if session.revealed {
                            Text(item.content.answer).accessibilityIdentifier("weakPracticeAnswer")
                            if !item.content.explanation.isEmpty { Text(item.content.explanation).foregroundStyle(.secondary) }
                            Button("次のカード") {
                                session.next()
                                if session.phase == .completed { store.haptics.play(.reveal, mode: store.settings.hapticsMode) }
                            }.accessibilityIdentifier("nextWeakPractice")
                        } else {
                            StudyHintView(hint: item.content.hint).id(item.cardID)
                            Button("答えを表示") { session.reveal() }.accessibilityIdentifier("revealWeakPractice")
                        }
                        if session.index > 0 { Button("前のカード") { session.previous() } }
                    } else if session.phase == .practicing {
                        ProgressView("カードを読み込み中")
                    } else if session.phase == .completed {
                        VStack(spacing: 24) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 68)).foregroundStyle(.green).accessibilityHidden(true)
                            Text(customSearch ? "練習が完了しました" : "重点練習が完了しました").font(.title2.bold())
                                .accessibilityIdentifier("weakPracticeCompleted")
                            Text("練習したカード：\(session.completedCount)枚")
                                .accessibilityIdentifier("weakPracticeCompletedCount")
                            Text(conditions).font(.footnote).foregroundStyle(.secondary)
                            Text("練習のみです。FSRS・回答履歴・復習予定は変更されていません。正式な復習はホームから行えます。")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button("同じカードをもう一度練習する") { session.restart() }
                                .buttonStyle(.borderedProminent).controlSize(.large)
                                .accessibilityIdentifier("restartWeakPractice")
                            Button(customSearch ? "検索結果に戻る" : "苦手カード一覧に戻る") { dismiss() }.accessibilityIdentifier("finishWeakPractice")
                        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 24)
                    } else {
                        ContentUnavailableView("練習するカードがありません", systemImage: "rectangle.on.rectangle",
                                               description: Text("苦手カード一覧で対象条件を変更してください。"))
                        Button(customSearch ? "検索結果に戻る" : "苦手カード一覧に戻る") { dismiss() }.accessibilityIdentifier("finishWeakPractice")
                    }
                }.padding()
            }
            .navigationTitle(customSearch ? "検索結果で練習" : "重点練習")
            .toolbar { Button("終了") { dismiss() } }
            .onChange(of: session.current?.id, initial: true) { _, _ in showCurrentCard() }
        }
    }

    private func showCurrentCard() {
        item = nil; failure = nil
        guard let card = session.current else { return }
        do { item = try load(card) }
        catch { failure = error.localizedDescription }
    }
}

/// Shared completion layout. Feedback belongs to commit, never view appearance.
struct LibraryOperationCompletionSection: View {
    let store: StudyStore
    let result: LibraryOperationCompletion
    let identifier: String
    @State private var announced = false
    var body: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: result.isSuccess ? "checkmark.circle.fill" : "info.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(result.isSuccess ? Color.green : Color.orange)
                    .accessibilityHidden(true)
                Text(result.title).font(.headline)
                Text(result.summary).accessibilityIdentifier(identifier)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .accessibilityElement(children: .combine)
            if result.operation == "削除" || result.operation == "ノート削除" {
                Text("削除したカードは元に戻せません。過去の回答履歴は残ります。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let warning = result.warning {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let destination = result.destinationID {
                NavigationLink("移動先を見る") { ShortcutDeckContentsView(store: store, deckID: destination) }
            }
        }
        .task {
            guard !announced else { return }
            announced = true
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement,
                    argument: result.title + "。" + result.summary + "。" + (result.warning ?? ""))
            }
        }
    }
}

struct CardFlagLabel: View {
    let flag: CardFlag
    var body: some View {
        Label("フラグ: " + flag.title, systemImage: "flag.fill")
            .foregroundStyle(flag == .red ? Color.red : (flag == .blue ? Color.blue : Color.orange))
    }
}
struct CardMarkControls: View {
    @Bindable var store: StudyStore
    let item: NoteItem
    var body: some View {
        Picker("フラグ", selection: Binding<CardFlag?>(get: { item.flag }, set: { flag in
            store.perform { try store.repository.setFlags(cardIDs: [item.cardID], flag: flag) }
        })) {
            Text("なし").tag(Optional<CardFlag>.none)
            ForEach(CardFlag.allCases) { Text($0.title).tag(Optional($0)) }
        }
        if let flag = item.flag { CardFlagLabel(flag: flag) }
        if let until = item.hiddenUntil, store.clock() < until {
            Text("今日の出題対象外（" + until.formatted() + "まで）")
            Button("今日の出題対象に戻す") { store.perform { try store.repository.showToday(cardID: item.cardID) } }
        } else {
            Button("今日は表示しない") { store.perform { try store.repository.hideToday(cardID: item.cardID, now: store.clock()) } }
        }
        Text("フラグと当日非表示は評価を保存せず、復習予定を変更しません。")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
struct FlaggedCardsView: View {
    @Bindable var store: StudyStore
    @State private var items: [NoteItem] = []
    @State private var search = ""
    @State private var flag: CardFlag?
    @State private var selection: Set<UUID> = []
    @State private var failure: String?
    private var visible: [NoteItem] {
        items.filter { item in
            (flag == nil || item.flag == flag) && (search.isEmpty ||
                [item.content.question, item.content.answer, item.deckName].joined(separator: " ").localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        List(selection: $selection) {
            Section {
                Picker("フラグ", selection: $flag) {
                    Text("すべて").tag(Optional<CardFlag>.none)
                    ForEach(CardFlag.allCases) { Text($0.title).tag(Optional($0)) }
                }
                Text("フラグは色の目印です。色の用途は自由に決められます。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            if visible.isEmpty { Text("該当するフラグ付きカードはありません") }
            ForEach(visible) { item in
                NavigationLink { NoteDetailView(store: store, cardID: item.cardID) } label: {
                    VStack(alignment: .leading) {
                        Text(item.content.question).lineLimit(2)
                        if let flag = item.flag { CardFlagLabel(flag: flag) }
                        Text(item.deckName).font(.caption).foregroundStyle(.secondary)
                    }
                }.tag(item.cardID)
            }
        }
        .navigationTitle("フラグ付きカード")
        .searchable(text: $search, prompt: "問題・解答・デッキを検索")
        .toolbar { EditButton() }
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty {
                Button("選択した\(selection.count)枚のフラグを解除") {
                    if store.perform({ try store.repository.setFlags(cardIDs: selection, flag: nil) }) { selection.removeAll() }
                }.buttonStyle(.bordered).padding().background(.regularMaterial)
            }
        }
        .task(id: store.dataRevision) {
            do {
                let ids = (try store.repository.options().cardMarks ?? []).filter { $0.flag != nil }.map(\.cardID)
                items = try store.repository.noteItems(cardIDs: Set(ids))
                selection.formIntersection(Set(visible.map(\.cardID)))
                failure = nil
            } catch { failure = error.localizedDescription }
        }
        .onChange(of: search) { _, _ in selection.removeAll() }
        .onChange(of: flag) { _, _ in selection.removeAll() }
    }
}

private func stateTitle(_ state: LibrarySearchState) -> String {
    state == .suspended ? "停止" : (state == .all ? "すべて" : LearningStatePresentation(state: state.rawValue).title)
}

private struct LibrarySearchActions<Content: View>: View {
    @Environment(\.isSearching) private var isSearching
    @ViewBuilder let actions: () -> Content

    var body: some View {
        if isSearching { actions() }
    }
}

private struct LibraryFilterChips: View {
    let store: StudyStore
    @Binding var conditions: LibrarySearchConditions
    let clearAll: () -> Void
    var body: some View {
        HStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(chips, id: \.id) { chip in
                        Button { chip.clear() } label: { Label(chip.title, systemImage: "xmark.circle.fill") }
                            .buttonStyle(.bordered).accessibilityHint("この条件を解除します")
                            .accessibilityIdentifier("clearFilter-" + chip.id)
                    }
                }.frame(minHeight: 44)
            }
            Button("全解除", action: clearAll)
                .font(.subheadline).fixedSize().buttonStyle(.borderless)
                .frame(minWidth: 44, minHeight: 44).accessibilityLabel("検索条件をすべて解除")
                .accessibilityIdentifier("clearLibraryFilters")
        }
    }
    private struct Chip { let id: String; let title: String; let clear: () -> Void }
    private var chips: [Chip] {
        let c = conditions
        var values: [Chip] = []
        if let id = c.deckID { values.append(Chip(id: "deck", title: (store.decks.first { $0.id == id }?.name ?? "削除済みデッキ") + (c.descendants ? "" : "（直下）")) { conditions.deckID = nil; conditions.descendants = true }) }
        for id in c.tags { values.append(Chip(id: "tag-" + id.uuidString, title: "タグ: " + (store.tags.first { $0.id == id }?.name ?? "削除済み")) { conditions.tags.removeAll { $0 == id } }) }
        if c.state != .all { values.append(Chip(id: "state", title: stateTitle(c.state)) { conditions.state = .all }) }
        if c.dueOnly { values.append(Chip(id: "due", title: "期限到来") { conditions.dueOnly = false }) }
        if c.againToday { values.append(Chip(id: "again", title: "今日Again") { conditions.againToday = false }) }
        if c.reviewedDays > 0 { values.append(Chip(id: "days", title: "直近\(c.reviewedDays)学習日") { conditions.reviewedDays = 0 }) }
        if c.minimumLapses > 0 { values.append(Chip(id: "lapses", title: "忘却\(c.minimumLapses)回以上") { conditions.minimumLapses = 0 }) }
        if c.minimumDifficulty > 0 { values.append(Chip(id: "difficulty", title: "難易度\(Int(c.minimumDifficulty))以上") { conditions.minimumDifficulty = 0 }) }
        if c.maximumRecall < 1 { values.append(Chip(id: "recall", title: "想起確率\(Int(c.maximumRecall * 100))%以下") { conditions.maximumRecall = 1 }) }
        if c.missingFSRS { values.append(Chip(id: "missing", title: "未学習・FSRSデータなし") { conditions.missingFSRS = false }) }
        if let flag = c.flag { values.append(Chip(id: "flag", title: "フラグ: " + flag.title) { conditions.flag = nil }) }
        if c.anyTag && c.tags.count > 1 { values.append(Chip(id: "or", title: "いずれかのタグ") { conditions.anyTag = false }) }
        if c.oldestFirst { values.append(Chip(id: "sort", title: "古い順") { conditions.oldestFirst = false }) }
        return values
    }
}

private struct LibraryFilterSheet: View {
    @Bindable var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    let apply: (LibrarySearchConditions) -> Void
    @State private var draft: LibrarySearchConditions
    @State private var preferences: LibrarySearchPreferences?
    @State private var name = ""
    @State private var editingID: UUID?
    @State private var removing: SavedLibrarySearch?
    @State private var failure: String?
    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(store: StudyStore, initial: LibrarySearchConditions, apply: @escaping (LibrarySearchConditions) -> Void) {
        self.store = store
        self.apply = apply
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let preferences {
                    if editingID == nil {
                        savedSearches(preferences)
                    }
                    Section {
                        if editingID != nil {
                            TextField("検索語", text: $draft.text)
                        } else if !draft.text.isEmpty {
                            LabeledContent("検索語", value: draft.text)
                        }
                        TextField(editingID == nil ? "保存する場合は検索名を入力" : "検索名", text: $name)
                            .accessibilityIdentifier("librarySearchName")
                        if editingID != nil {
                            Button("新規保存に切り替える") { editingID = nil; name = "" }
                        }
                    } header: {
                        Text(editingID == nil ? "条件の保存" : "保存済み検索を編集")
                    }
                } else if failure != nil {
                    Button("保存済み検索を再読み込み", action: restore)
                }
                targets
                Section("状態・履歴") {
                    Picker("状態", selection: $draft.state) {
                        ForEach(LibrarySearchState.allCases, id: \.self) { Text(stateTitle($0)).tag($0) }
                    }
                    Toggle("期限到来（新規・停止中を除く）", isOn: $draft.dueOnly)
                    Toggle("今日Again", isOn: $draft.againToday)
                    Stepper("直近\(draft.reviewedDays)学習日に回答（0: 指定なし）", value: $draft.reviewedDays, in: 0...365)
                    Stepper("忘却\(draft.minimumLapses)回以上", value: $draft.minimumLapses, in: 0...100)
                    Picker("フラグ", selection: $draft.flag) {
                        Text("すべて").tag(Optional<CardFlag>.none)
                        ForEach(CardFlag.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                }
                Section("FSRS") {
                    Stepper("難易度\(Int(draft.minimumDifficulty))以上（0: 指定なし）", value: $draft.minimumDifficulty, in: 0...10)
                    Text("想起確率\(Int(draft.maximumRecall * 100))%以下（100: 指定なし）")
                    Slider(value: $draft.maximumRecall, in: 0...1, step: 0.05)
                    Toggle("未学習・データなし", isOn: $draft.missingFSRS)
                    Text("難易度・想起確率の数値条件は未学習とデータなしを除外します。欠損値を0として扱いません。") .font(.footnote)
                }
                Section("並び順") { Toggle("古い登録から表示", isOn: $draft.oldestFirst) }
            }
            .navigationTitle("絞り込み")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }.accessibilityIdentifier("cancelLibraryFilters")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(title.isEmpty ? "適用" : editingID == nil ? "保存して適用" : "更新して適用") {
                        commit(draft, savingName: title)
                    }.disabled(editingID != nil && title.isEmpty)
                        .accessibilityIdentifier("applyLibraryFilters")
                }
            }
            .onAppear { if preferences == nil { restore() } }
            .confirmationDialog("保存済み検索を削除しますか？", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { saved in
                Button("「\(saved.name)」を削除", role: .destructive) {
                    guard var changed = preferences else { return }
                    changed.saved.removeAll { $0.id == saved.id }
                    _ = persist(changed)
                }
                Button("キャンセル", role: .cancel) {}
            }
            .alert("検索条件を保存・取得できません", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    @ViewBuilder private func savedSearches(_ previous: LibrarySearchPreferences) -> some View {
        if !previous.saved.isEmpty || (previous.current != LibrarySearchConditions() && previous.current != draft) {
            Section("保存済み検索") {
                if previous.current != LibrarySearchConditions(), previous.current != draft {
                    Button("前回の絞り込みを適用") { commit(previous.current) }
                }
                ForEach(previous.saved) { saved in
                    HStack {
                        Button(saved.name) { commit(saved.conditions) }
                            .accessibilityIdentifier("runSavedSearch-" + saved.id.uuidString)
                        Spacer()
                        Menu("検索を管理", systemImage: "ellipsis.circle") {
                            Button("編集", systemImage: "pencil") {
                                editingID = saved.id
                                name = saved.name
                                draft = saved.conditions
                            }
                            Button("削除", systemImage: "trash", role: .destructive) { removing = saved }
                        }.labelStyle(.iconOnly).accessibilityLabel("「\(saved.name)」を管理")
                    }.buttonStyle(.borderless)
                }
            }
        }
    }

    private var targets: some View {
        Section("対象") {
            DeckSelectionField("デッキ", decks: store.decks, selection: $draft.deckID, nilTitle: "すべて",
                               includesDescendants: draft.descendants)
                .accessibilityIdentifier("libraryFilterDeck")
            if draft.deckID != nil {
                Toggle("子孫デッキを含む", isOn: $draft.descendants)
            }
            if !store.tags.isEmpty || !draft.tags.isEmpty {
                DisclosureGroup("タグ（\(draft.tags.count)件）") {
                    if draft.tags.count > 1 {
                        Toggle("いずれかのタグを含む", isOn: $draft.anyTag)
                        Text(draft.anyTag ? "選んだタグを1つでも含むカードを表示します。" : "選んだタグをすべて含むカードを表示します。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(store.tags) { tag in
                        Toggle(tag.name, isOn: Binding(get: { draft.tags.contains(tag.id) }, set: { selected in
                            draft.tags.removeAll { $0 == tag.id }
                            if selected { draft.tags.append(tag.id) }
                        }))
                    }
                    ForEach(draft.tags.filter { id in !store.tags.contains { $0.id == id } }, id: \.self) { id in
                        Button("削除済みタグを条件から外す") { draft.tags.removeAll { $0 == id } }
                    }
                }
            }
        }
    }

    private func restore() {
        do { preferences = try store.repository.options().librarySearch ?? LibrarySearchPreferences() }
        catch { failure = error.localizedDescription }
    }

    private func persist(_ changed: LibrarySearchPreferences) -> Bool {
        do {
            let current = try store.repository.options().librarySearch ?? LibrarySearchPreferences()
            guard current == preferences else {
                failure = "保存済み検索が変更されました。絞り込みを開き直してください。"
                return false
            }
            if current != changed { try store.repository.saveLibrarySearch(changed) }
            preferences = changed
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    private func commit(_ conditions: LibrarySearchConditions, savingName: String = "") {
        if var changed = preferences {
            changed.current = conditions
            if !savingName.isEmpty {
                if let editingID {
                    guard let position = changed.saved.firstIndex(where: { $0.id == editingID }) else { return }
                    changed.saved[position].name = savingName
                    changed.saved[position].conditions = conditions
                } else {
                    changed.saved.append(SavedLibrarySearch(name: savingName, conditions: conditions))
                }
            }
            guard persist(changed) else { return }
        }
        apply(conditions)
        dismiss()
    }
}
