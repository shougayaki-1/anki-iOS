import SwiftUI
import SwiftData

struct MainTabs: View {
    @Bindable var store: StudyStore
    let probeContainer: ModelContainer
    var sceneActivity: ((Bool) -> Void)? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var shortcutNavigation = ShortcutNavigation.shared
    @State private var shortcutDeck: ShortcutDeckDestination?
    @State private var widgetCard: WidgetCardRoute?
    @State private var widgetNotice: NoteSaveNotice?
    @State private var shortcutNotice: String?
    @State private var editingSessionAnswerLimit = false

    @State private var celebrationDestination: CelebrationAction?
    @State private var sidebarDeck: UUID?
    @State private var expandedDecks = Set<UUID>()
    @State private var compactColumn = NavigationSplitViewColumn.detail

    private func sidebarButton(_ title: String, icon: String, tab: Int, key: KeyEquivalent) -> some View {
        Button {
            sidebarDeck = nil; store.selectedTab = tab; compactColumn = .detail
        } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading)
        }.keyboardShortcut(key, modifiers: .command)
            .accessibilityIdentifier("sidebarTab-\(tab)")
            .accessibilityAddTraits(store.selectedTab == tab && sidebarDeck == nil ? .isSelected : [])
    }

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom != .phone {
                NavigationSplitView(preferredCompactColumn: $compactColumn) {
                    List {
                        Section("暗記ノート") {
                            sidebarButton("ホーム", icon: "house", tab: 0, key: "1")
                            sidebarButton("ライブラリ", icon: "books.vertical", tab: 1, key: "2")
                            sidebarButton("記録", icon: "chart.bar", tab: 2, key: "3")
                            sidebarButton("設定", icon: "gearshape", tab: 3, key: "4")
                        }
                        Section("階層デッキ") {
                            ForEach(DeckTreeBuilder.visibleRows(roots: DeckTreeBuilder.roots(from: store.decks), expanded: expandedDecks)) { row in
                                HStack(spacing: 4) {
                                    if row.hasChildren {
                                        Button { if !expandedDecks.insert(row.id).inserted { expandedDecks.remove(row.id) } } label: {
                                            Image(systemName: expandedDecks.contains(row.id) ? "chevron.down" : "chevron.right")
                                                .frame(width: 32, height: 36)
                                        }.accessibilityLabel("\(row.path)の子デッキを開閉")
                                    }
                                    Button {
                                        sidebarDeck = row.id; store.selectedTab = 1; compactColumn = .detail
                                    } label: {
                                        Label(row.name, systemImage: "folder")
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }.accessibilityLabel(row.path)
                                        .accessibilityIdentifier("sidebarDeck-" + row.id.uuidString)
                                        .accessibilityAddTraits(sidebarDeck == row.id && store.selectedTab == 1 ? .isSelected : [])
                                }.padding(.leading, CGFloat(min(row.depth, 6)) * 12)
                            }
                        }
                    }.buttonStyle(.borderless)
                        .navigationTitle("暗記ノート")
                        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
                } detail: {
                    Group {
                        switch store.selectedTab {
                        case 1: LibraryView(store: store, shortcutDeck: $shortcutDeck, deckFilter: sidebarDeck)
                        case 2: StatisticsView(store: store)
                        case 3: SettingsView(store: store, probeContainer: probeContainer)
                        default: HomeView(store: store, editingSessionAnswerLimit: $editingSessionAnswerLimit)
                        }
                    }
                }.navigationSplitViewStyle(.balanced)
                    // SplitView owns its navigation container. Recreate that container
                    // when switching root destinations so a pushed note cannot cover Home.
                    .id("\(store.selectedTab)-\(sidebarDeck?.uuidString ?? "all")")
            } else {
                TabView(selection: $store.selectedTab) {
                    HomeView(store: store, editingSessionAnswerLimit: $editingSessionAnswerLimit)
                        .tabItem { Label("ホーム", systemImage: "house") }.tag(0)
                    LibraryView(store: store, shortcutDeck: $shortcutDeck)
                        .tabItem { Label("ライブラリ", systemImage: "books.vertical") }.tag(1)
                    StatisticsView(store: store).tabItem { Label("記録", systemImage: "chart.bar") }.tag(2)
                    SettingsView(store: store, probeContainer: probeContainer)
                        .tabItem { Label("設定", systemImage: "gearshape") }.tag(3)
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if let notice = store.noteSaveNotice {
                NoteSaveNoticeView(notice: notice) {
                    if store.noteSaveNotice?.id == notice.id { store.noteSaveNotice = nil }
                }
            }
        }
        .onOpenURL { url in
            if let id = StudyActivityLink.sessionID(url) { store.openActivitySession(id); return }
            guard let destination = WidgetDestination.parse(url) else { return }
            switch destination {
            case let .card(id, answer):
                guard !store.showingReview else {
                    widgetNotice = NoteSaveNotice(message: "現在の学習を継続しています。このカードは学習を終了してから開いてください。")
                    return
                }
                widgetCard = WidgetCardRoute(id: id, answer: answer)
            case .home:
                if store.showingReview { store.pause(); guard !store.showingReview else { return } }
                store.selectedTab = 0; store.refreshHome()
            case .review: shortcutNavigation.submit(.study(.review))
            case .progress: shortcutNavigation.submit(.progress)
            }
        }
        .sheet(item: $widgetCard) { route in
            WidgetCardPreview(store: store, route: route) { widgetCard = nil }
        }
        .fullScreenCover(isPresented: $store.showingReview, onDismiss: {
            widgetNotice = nil
            if scenePhase == .active, store.celebrationRequested { store.presentCelebration() }
        }) {
            ReviewView(store: store)
                .safeAreaInset(edge: .top) {
                    if let notice = widgetNotice {
                        NoteSaveNoticeView(notice: notice) {
                            if widgetNotice?.id == notice.id { widgetNotice = nil }
                        }
                    }
                }
        }
        .fullScreenCover(item: $store.celebration, onDismiss: {
            guard let destination = celebrationDestination else { return }
            celebrationDestination = nil
            switch destination {
            case .home: store.selectedTab = 0
            case .continueStudy: store.selectedTab = 0; store.startRecommended()
            case .records:
                store.selectedTab = 2; store.showingAchievementHistory = true; store.refreshStatistics()
            }
        }) { summary in
            CelebrationView(summary: summary, canContinue: store.canContinueAfterCelebration) { action in
                celebrationDestination = action
                store.celebration = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .studyAchievementEventsAvailable)) { notification in
            guard let repository = notification.object as? StudyRepository, repository === store.repository else { return }
            if store.showingReview { store.achievementNotice = NoteSaveNotice(message: "達成を記録しました。学習が終わったら確認できます。") }
        }
        // One alert presenter avoids two .alert modifiers competing on TabView.
        .alert(Text(store.failure != nil ? "処理に失敗しました" : "ショートカット"),
               isPresented: Binding(
                get: { !store.showingReview && !editingSessionAnswerLimit && (store.failure != nil || shortcutNotice != nil) },
                set: { if !$0 && !store.showingReview { store.failure = nil; shortcutNotice = nil } }
               )) {
            Button("閉じる", role: .cancel) { store.failure = nil; shortcutNotice = nil }
        } message: {
            Text(store.failure ?? shortcutNotice ?? "")
        }
        .onChange(of: shortcutNavigation.pending, initial: true) { _, _ in
            handleShortcut()
        }
        .onReceive(NotificationCenter.default.publisher(for: .studyNotificationOpened)) { _ in
            store.pause(); store.selectedTab = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await store.libraryReader.clearContents() }
        }
        .onChange(of: store.decks.map(\.id)) { _, ids in
            if let sidebarDeck, !ids.contains(sidebarDeck) { self.sidebarDeck = nil }
        }
        .onChange(of: store.selectedTab) { _, tab in
            if tab == 0 { store.refreshHome() }
            if tab == 2 { store.refreshHome(); store.refreshStatistics() }
        }
        .onAppear { sceneActivity?(scenePhase == .active) }
        .onDisappear { sceneActivity?(false) }
        .onChange(of: scenePhase) { _, phase in
            if let sceneActivity { sceneActivity(phase == .active) }
            else { store.sceneChanged(active: phase == .active) }
            if phase == .active {
                shortcutNavigation.syncFromDisk()
                handleShortcut()
            }
        }
    }

    private func handleShortcut() {
        guard let request = shortcutNavigation.take() else { return }

        // Follow the app's normal pause path when navigating away from study.
        if store.showingReview {
            if case .study = request {} else {
                store.pause()
                // Keep the study screen when pausing could not be saved/refreshed.
                guard !store.showingReview else { return }
            }
        }

        switch request {
        case let .study(mode):
            store.selectedTab = 0
            store.refreshHome()
            let decision = ShortcutStudyDecision.resolve(
                mode: mode, sessionExists: store.review != nil,
                canResume: store.review?.card != nil, canStart: store.canStart(mode))
            switch decision {
            case let .start(mode):
                store.start(mode)
            case .resume:
                if !store.showingReview { store.resume() }
            case .showExistingSession:
                shortcutNotice = "中断中の学習セッションがあります。ホームから再開・完了するか、明示的に切り替えてください。"
            case .unavailable:
                shortcutNotice = mode == .new ? store.newAvailabilityMessage :
                    (store.homeFailure ?? "今は復習できるカードがありません。学習対象を確認してください。")
            }
        case .progress:
            store.selectedTab = 2
            store.refreshHome()
            store.refreshStatistics()
        case let .deck(id):
            sidebarDeck = nil; compactColumn = .detail
            store.selectedTab = 1
            do { try store.reload() }
            catch {
                shortcutNotice = "デッキの読み込みに失敗しました。再度お試しください。"
                return
            }
            guard store.decks.contains(where: { $0.id == id }) else {
                shortcutDeck = nil
                shortcutNotice = "指定したデッキが見つかりません。削除または復元されている可能性があります。"
                return
            }
            shortcutDeck = ShortcutDeckDestination(id: id)
        }
    }
}

struct HomeView: View {
    @Bindable var store: StudyStore
    private struct Replacement {
        let mode: StudyMode
        let sessionID: PersistentIdentifier
    }
    @State private var replacingWith: Replacement?
    @State private var editingScope = false
    @State private var adding = false
    @State private var showingHelp = false
    @Binding var editingSessionAnswerLimit: Bool
    @State private var showingPractice = false
    @Environment(\.scenePhase) private var scenePhase

    private func start(_ mode: StudyMode, replacing confirmed: PersistentIdentifier? = nil) {
        guard !store.showingReview, store.canStart(mode) else { return }
        do {
            // A shortcut can have replaced the draft since the last home snapshot.
            if let session = try store.repository.session(), session.persistentModelID != confirmed {
                replacingWith = Replacement(mode: mode, sessionID: session.persistentModelID)
                return
            }
            store.start(mode)
        } catch { store.failure = error.localizedDescription }
    }
    private var refreshDeadline: Date? {
        store.selectedTab == 0 && !store.showingReview && scenePhase == .active ? store.nextHomeRefresh : nil
    }
    var body: some View {
        NavigationStack {
            List {
                if let error = store.homeFailure {
                    Section {
                        Label("学習情報を読み込めません", systemImage: "exclamationmark.triangle")
                        Text(error).font(.footnote)
                        Button("再試行") { store.perform { } }
                            .buttonStyle(PrimaryActionStyle()).accessibilityIdentifier("retryHome")
                    }
                } else {
                    DailyProgressSection(store: store)
                    ReviewHeroSection(store: store, editScope: { editingScope = true },
                                      editSession: { editingSessionAnswerLimit = true }) {
                        switch store.homePrimaryAction {
                        case .resume, .complete, .waiting: store.resume()
                        case .resumePractice: showingPractice = true
                        case .start: store.startRecommended()
                        case .addCards: adding = true
                        case .unavailable: break
                        }
                    }
                    if !store.hasCustomPractice, store.review?.isCustomStudy != true {
                        OtherStudyModesSection(store: store, editSession: { editingSessionAnswerLimit = true },
                                               start: { start($0) })
                    }
                    if store.pendingCelebrationCount > 0 {
                        Section {
                            Button { store.presentCelebration() } label: {
                                Label("今日の達成を見る", systemImage: "sparkles")
                            }.accessibilityIdentifier("showPendingCelebration")
                        }
                    }
                    ExamPlansHomeRow(store: store)
                }
            }
            .navigationTitle("ホーム")
            .navigationDestination(for: HomeLimitRoute.self) { route in
                NewLimitDestination(store: store, deckIDs: route.deckIDs)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { ExamPlansView(store: store) } label: { Label("試験・目標", systemImage: "calendar") }
                        .accessibilityIdentifier("openExamPlans")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("学習モードの説明", systemImage: "questionmark.circle") { showingHelp = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("カード追加", systemImage: "plus") { adding = true }.accessibilityIdentifier("addHomeNote")
                }
            }
            .sheet(isPresented: $editingScope) { LearningScopeSheet(store: store, initial: store.scope) }
            .sheet(isPresented: $editingSessionAnswerLimit) {
                NavigationStack {
                    SessionSettingsView(store: store)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("閉じる") { editingSessionAnswerLimit = false }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
                .alert("1回の学習", isPresented: Binding(
                    get: { store.failure != nil },
                    set: { if !$0 { store.failure = nil } }
                )) {
                    Button("閉じる", role: .cancel) { store.failure = nil }
                } message: { Text(store.failure ?? "") }
            }
            .sheet(isPresented: $showingPractice, onDismiss: { store.refreshHome() }) {
                CustomPracticeView(store: store)
            }
            .sheet(isPresented: $adding) { NoteEditorView(store: store, item: nil) }
            .sheet(isPresented: $showingHelp) {
                NavigationStack {
                    List {
                        ForEach(StudyMode.allCases) { mode in
                            Section(mode.title) { Text(mode.explanation) }
                        }
                        Section("1回の学習") {
                            Text(HomeStudyPresentation.explanation(answerLimit: store.sessionAnswerLimit))
                            Text("「1回の学習」の変更は次に始める学習に適用します。今日の学習は同じカードを1枚と数え、目標に達した後も続けられます。")
                        }
                        Section { Text("新規学習の短期復習も同じセッションで出題します。復習＋新規は復習3枚に新規1枚を基本に組み合わせます。新規枠は全デッキ・全モード共通です。") }
                    }.navigationTitle("学習モード")
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { showingHelp = false } } }
                }
            }
            .confirmationDialog("中断中の学習を切り替えますか？",
                                isPresented: Binding(get: { replacingWith != nil }, set: { if !$0 { replacingWith = nil } }),
                                titleVisibility: .visible, presenting: replacingWith) { replacement in
                Button("\(replacement.mode.title)へ切り替える", role: .destructive) {
                    start(replacement.mode, replacing: replacement.sessionID)
                }
                Button("キャンセル", role: .cancel) {}
            } message: { _ in
                Text("中断中の進捗と回答下書きを破棄し、直前の評価を取り消せなくなります。確定済みの履歴と復習予定は残ります。")
            }
            .onAppear { store.refreshHome() }
            .task(id: refreshDeadline) {
                guard let deadline = refreshDeadline else { return }
                do { try await Task.sleep(for: .seconds(max(0.01, deadline.timeIntervalSince(store.clock())))) }
                catch { return }
                guard !Task.isCancelled else { return }
                store.refreshHome()
            }
        }
    }
}

struct SessionSettingsView: View {
    let store: StudyStore
    var body: some View {
        List {
            Section {
                Picker("回答形式", selection: Binding(get: { store.sessionResponseMode }, set: { store.changeSessionResponseMode($0) })) {
                    ForEach(SessionResponseMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }.accessibilityIdentifier("sessionResponseMode")
            } footer: {
                Text("ホームから新しく始める学習に適用します。再開と「続ける」では開始時の条件を引き継ぎます。並び替えは対応する英文カードだけが対象です。")
            }
            Section {
                ForEach([10, 20, 30, 0], id: \.self) { count in
                    Button {
                        store.changeSessionAnswerLimit(count)
                    } label: {
                        HStack {
                            Text(count == 0 ? "回答上限なし" : "最大\(count)回答").foregroundStyle(.primary)
                            Spacer()
                            if store.sessionAnswerLimit == count { Image(systemName: "checkmark") }
                        }
                    }
                }
            } header: { Text("1回の上限") } footer: {
                Text("復習は開始時の対象を1枚ずつ、上限まで。新規・復習＋新規は同じカードへの再回答も数えます。")
            }
        }
        .navigationTitle("1回の学習")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension StudyStore {
    func scopeTitle(_ value: LearningScope) -> String {
        let deck = value.deckID.map { id in decks.first { $0.id == id }?.name ?? "削除済みデッキ" } ?? "全デッキ"
        let names = value.tagIDs.map { id in tags.first { $0.id == id }?.name ?? "削除済みタグ" }
        return names.isEmpty ? deck : "\(deck) · \(names.joined(separator: "、"))"
    }
}

struct LearningScopeSelector: View {
    let store: StudyStore
    let edit: () -> Void
    var body: some View {
        Button(action: edit) {
            HStack {
                Text(store.review == nil ? "学習対象" : "次に始める学習の対象")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(store.scopeTitle(store.scope)).foregroundStyle(Color("SecondaryText"))
                    .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down").font(.caption)
            }
        }.accessibilityIdentifier("openStudyFilter")
            .accessibilityHint("デッキとタグを変更します")
    }
}

struct ReviewHeroSection: View {
    let store: StudyStore
    let editScope: () -> Void
    let editSession: () -> Void
    let execute: () -> Void
    private var action: HomePrimaryAction { store.homePrimaryAction }
    private var showsPrimaryAction: Bool {
        switch action {
        case .waiting, .unavailable: return false
        default: return true
        }
    }

    var body: some View {
        Section {
            if store.review == nil && !store.hasCustomPractice {
                LearningScopeSelector(store: store, edit: editScope)
            }
            VStack(alignment: .leading, spacing: 12) {
                switch action {
                case .resume:
                    if let review = store.review {
                        Text(review.isCustomStudy ? "中断中のカスタム復習" : "中断中の学習").font(.headline)
                        Text(store.scopeTitle(review.scope)).font(.subheadline)
                        Text(review.sessionProgressLabel).font(.subheadline).foregroundStyle(.secondary)
                    }
                case .resumePractice:
                    Text("中断中のカスタム練習").font(.headline)
                    Text("学習履歴や復習予定には反映しません。途中で終了するには、ライブラリの「カスタム学習」を開いてください。")
                        .font(.subheadline).foregroundStyle(.secondary)
                case let .waiting(next):
                    Text(action.title).font(.headline)
                    Text("次の短期復習は\(next.formatted(date: .omitted, time: .shortened))です。")
                        .accessibilityIdentifier("nextShortReview")
                    Button("学習に戻る", action: execute)
                        .buttonStyle(SecondaryActionStyle()).accessibilityIdentifier("completeStudy")
                case .complete:
                    Text(store.review?.emptyState?.title ?? "今回の出題は完了しました").font(.headline)
                case .start:
                    if let recommendation = store.homeRecommendation {
                        HStack(alignment: .firstTextBaseline) {
                            Text(recommendation.firstStep).font(.title2.bold())
                                .accessibilityIdentifier(recommendation.mode == .review ? "dueCount" : "newCount")
                            Spacer()
                            if recommendation.medianAnswerSeconds != nil {
                                Text(recommendation.timeText).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                case .addCards:
                    Text("最初のカードを登録しましょう。").font(.headline)
                case .unavailable:
                    unavailable
                }
                if showsPrimaryAction {
                    Button(action.title, action: execute)
                        .buttonStyle(PrimaryActionStyle())
                        .accessibilityIdentifier(action.identifier)
                        .accessibilityLabel(store.homeRecommendation.map {
                            action.title + "。" + $0.firstStep + "。" + $0.poolText + "。" + $0.limitText + "。推定：" + $0.timeText
                        } ?? action.title)
                }
            }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
            if let recommendation = store.homeRecommendation {
                DisclosureGroup("おすすめの詳細") {
                    Text(recommendation.reason)
                    Text("\(recommendation.poolText)・\(recommendation.limitText)")
                    Text(HomeStudyPresentation.explanation(answerLimit: recommendation.answerLimit))
                    Text("所要時間の目安は\(recommendation.timeText)。\(recommendation.estimateExplanation)")
                }.font(.footnote).foregroundStyle(.secondary)
            }
            if action == .unavailable, !store.sessionStudyPaused, store.isNewLimitReached {
                HomeNewLimitRows(store: store)
            }
            if store.review != nil {
                LearningScopeSelector(store: store, edit: editScope)
            }
        }
    }

    @ViewBuilder private var unavailable: some View {
        if store.sessionStudyPaused || store.homeStudyPaused || store.decks.first(where: { $0.id == store.scope.deckID })?.isEffectivelyStudyPaused == true {
            Label("このデッキは学習を休止しています", systemImage: "pause.circle")
            Text("下書きは保持しています。親デッキが休止中の場合は親を再開してください。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("ライブラリで学習を再開") { store.selectedTab = 1 }
                .buttonStyle(PrimaryActionStyle())
        } else if store.isNewLimitReached {
            Text("新規カードの上限に達しました").font(.headline)
        } else if let next = store.nextShortDue {
            Text("次の短期復習は\(next.formatted(date: .omitted, time: .shortened))です。")
                .accessibilityIdentifier("nextShortReview")
        } else if store.sessionResponseMode == .ordering {
            Text("並び替えで学習できるカードがありません").font(.headline)
            Text("英文の一問一答・記述式が対象です。").font(.footnote).foregroundStyle(.secondary)
            Button("回答形式を変更", action: editSession).buttonStyle(PrimaryActionStyle())
        } else {
            Text(action.title).font(.headline)
            if store.globalCounts.due > 0 || store.globalCounts.newRemaining > 0 {
                Text("ほかの学習対象に学べるカードがあります。")
            } else if store.counts.suspendedNew > 0 || store.counts.totalNew > 0 {
                Text(store.newAvailabilityMessage)
                Button("ライブラリで確認") { store.selectedTab = 1 }.buttonStyle(SecondaryActionStyle())
            }
        }
    }
}

struct OtherStudyModesSection: View {
    let store: StudyStore
    let editSession: () -> Void
    let start: (StudyMode) -> Void
    var body: some View {
        Section {
            DisclosureGroup("学習方法を変更") {
                Button(action: editSession) {
                    Text(HomeStudyPresentation.sessionSummary(answerLimit: store.sessionAnswerLimit, responseMode: store.sessionResponseMode))
                        .fixedSize(horizontal: false, vertical: true)
                }.accessibilityIdentifier("openSessionAnswerLimit")
                    .accessibilityHint("次の学習の回答形式と1回の上限を変更します")
                ForEach(StudyMode.allCases) { mode in
                    Button { start(mode) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(mode.title).font(.headline).foregroundStyle(.primary)
                            Text(HomeStudyPresentation.cardPool(mode: mode, count: store.homeCardCount(mode)))
                                .font(.subheadline).foregroundStyle(Color("SecondaryText"))
                                .accessibilityIdentifier(mode == .new && store.homeRecommendation?.mode != .new ? "newCount" : "pool-\(mode.rawValue)")
                        }.padding(.vertical, 4)
                    }.accessibilityIdentifier("start-\(mode.rawValue)").disabled(!store.canStart(mode))
                        .accessibilityLabel((store.review == nil ? "" : "新しい学習：") + HomeStudyPresentation.startTitle(mode: mode, answerLimit: store.sessionAnswerLimit) + "。" + HomeStudyPresentation.cardPool(mode: mode, count: store.homeCardCount(mode)))
                        .accessibilityHint(mode == .new ? store.newAvailabilityMessage : mode.explanation)
                    if mode == .new && !store.canStart(.new) && store.homePrimaryAction != .unavailable {
                        if store.isNewLimitReached { HomeNewLimitRows(store: store) }
                        else { Text(store.newAvailabilityMessage).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }
}

private struct HomeLimitRoute: Hashable {
    let deckIDs: Set<UUID>
}

private struct HomeNewLimitRows: View {
    let store: StudyStore
    var body: some View {
        Text(store.newAvailabilityMessage).font(.footnote).foregroundStyle(.secondary)
            .accessibilityIdentifier("newAvailabilityMessage")
        Text(store.newLimitRemainingMessage).font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("newLimitRemaining")
        NavigationLink(store.counts.limitingDeckIDs.isEmpty ? "新規学習の上限を変更" : "デッキの上限を確認",
                       value: HomeLimitRoute(deckIDs: store.counts.limitingDeckIDs))
            .accessibilityIdentifier("changeNewLimit")
    }
}

struct DailyProgressSection: View {
    let store: StudyStore
    var body: some View {
        let count = store.counts.learnedToday
        Section {
            NavigationLink {
                StudySettingsView(store: store)
            } label: {
                if let goal = store.settings.dailyGoal, goal > 0 {
                    ProgressView(value: Double(min(goal, count)), total: Double(goal)) {
                        Text(HomeStudyPresentation.dailyProgress(count: count, goal: goal))
                    }.accessibilityIdentifier("goalProgress")
                        .accessibilityLabel("今日の学習、全デッキ、ユニークカード")
                        .accessibilityValue("\(count)枚、目標\(goal)枚")
                } else { Text(HomeStudyPresentation.dailyProgress(count: count, goal: nil)) }
            }
            .accessibilityHint("学習ペースを変更します")
            .accessibilityIdentifier("homePace")
        } header: { Text("今日の学習（全デッキ）").foregroundStyle(Color("SecondaryText")) }
    }
}

struct LearningScopeSheet: View {
    @Bindable var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LearningScope

    init(store: StudyStore, initial: LearningScope) {
        self.store = store; _draft = State(initialValue: initial)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("デッキ（子孫を含む）") {
                    DeckSelectionField("デッキ", decks: store.decks, selection: $draft.deckID, nilTitle: "すべてのデッキ", includesDescendants: true).accessibilityIdentifier("studyDeckPicker")
                    Button("リセット") { draft = LearningScope() }.accessibilityIdentifier("resetStudyFilter")
                }
                ContextualTagFilterSections(store: store, scope: $draft)
            }
            .navigationTitle("学習対象")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }.accessibilityIdentifier("cancelStudyFilter")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("適用") { if store.applyScope(draft) { dismiss() } }.accessibilityIdentifier("applyStudyFilter")
                }
            }
        }
    }
}

struct ContextualTagScopeSheet: View {
    @Bindable var store: StudyStore
    @Binding var scope: LearningScope
    @State private var draft: LearningScope
    @Environment(\.dismiss) private var dismiss
    init(store: StudyStore, scope: Binding<LearningScope>) {
        self.store = store; _scope = scope; _draft = State(initialValue: scope.wrappedValue)
    }
    var body: some View {
        Form { ContextualTagFilterSections(store: store, scope: $draft) }
            .navigationTitle("タグで絞り込む")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("適用") { scope = draft; dismiss() } }
            }
    }
}

struct ContextualTagFilterSections: View {
    @Bindable var store: StudyStore
    @Binding var scope: LearningScope
    @State private var index: TagFilterIndex?
    @State private var summary = TagFilterSummary()
    @State private var search = ""
    @State private var expandedGroups: Set<String> = []
    @State private var failure: String?
    private struct Request: Equatable {
        let revision: Int
        let repository: ObjectIdentifier
    }
    private var groups: [TagFilterGroup] {
        guard !search.isEmpty else { return summary.groups }
        return summary.groups.compactMap { group in
            let tags = group.tags.filter { $0.name.localizedCaseInsensitiveContains(search) }
            return tags.isEmpty ? nil : TagFilterGroup(id: group.id, title: group.title, tags: tags)
        }
    }
    var body: some View {
        Section("タグで絞り込む") {
            TextField("タグを検索", text: $search).accessibilityIdentifier("tagFilterSearch")
            Text("選択したすべてのタグを持つカードに絞り込みます。タグ未選択なら制限しません。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if !scope.tagIDs.isEmpty {
            Section("選択中") {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(scope.tagIDs, id: \.self) { id in
                            let name = store.tags.first { $0.id == id }?.name ?? "削除済みタグ"
                            Button { scope.tagIDs.removeAll { $0 == id } } label: { Label(name, systemImage: "xmark.circle") }
                                .buttonStyle(.bordered).accessibilityLabel("\(name)を解除")
                        }
                    }
                }
                Button("タグをすべて解除") { scope.tagIDs = [] }.accessibilityIdentifier("clearStudyTags")
                if !summary.unavailable.isEmpty {
                    Label("このデッキでは使われていない選択中タグがあります。選択は保持されています。", systemImage: "exclamationmark.triangle")
                        .font(.footnote).accessibilityIdentifier("unavailableStudyTags")
                }
            }
        }
        ForEach(groups) { group in
            Section(group.title) {
                if summary.groups.count > 4 && search.isEmpty {
                    DisclosureGroup(isExpanded: Binding(get: { expandedGroups.contains(group.id) }, set: { open in
                        if open { expandedGroups.insert(group.id) } else { expandedGroups.remove(group.id) }
                    })) {
                        tagRows(group)
                    } label: { Text("\(group.tags.count)タグ") }
                } else { tagRows(group) }
            }
        }
        Section("条件に一致する登録カード") {
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
            } else if index == nil { ProgressView("タグの使用状況を読み込み中") }
            else {
                Text("\(summary.cards)枚").accessibilityIdentifier("tagFilterCardCount")
                Text("停止中のカードも含む登録枚数です。今日出題できる枚数とは異なります。")
                    .font(.footnote).foregroundStyle(.secondary)
                if groups.isEmpty { Text(search.isEmpty ? "このデッキに使用中のタグはありません。" : "一致するタグ名がありません。") }
                if summary.cards == 0 {
                    Text(scope.tagIDs.isEmpty ? "このデッキに登録カードがありません。" : "選択したすべてのタグを持つカードがありません。")
                    if !scope.tagIDs.isEmpty { Button("タグ条件を解除") { scope.tagIDs = [] } }
                    if scope.deckID != nil { Button("すべてのデッキに戻す") { scope.deckID = nil } }
                }
            }
        }
        .task(id: Request(revision: store.dataRevision, repository: ObjectIdentifier(store.repository))) {
            do {
                let loaded = try await TagFilterReader(container: store.repository.context.container).load()
                try Task.checkCancellation()
                index = loaded; summary = loaded.summary(scope: scope); failure = nil
            } catch is CancellationError { }
            catch { failure = error.localizedDescription }
        }
        .onChange(of: scope) { _, scope in if let index { summary = index.summary(scope: scope) } }
    }
    private func tagRows(_ group: TagFilterGroup) -> some View {
        ForEach(group.tags) { tag in
            Toggle(isOn: Binding(get: { scope.tagIDs.contains(tag.id) }, set: { selected in
                if selected { if !scope.tagIDs.contains(tag.id) { scope.tagIDs.append(tag.id) } }
                else { scope.tagIDs.removeAll { $0 == tag.id } }
            })) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(tag.name); Spacer(); Text("\(tag.cards)枚").foregroundStyle(.secondary) }
                    if !search.isEmpty || group.id == "shared" {
                        Text(tag.paths.joined(separator: "、")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }.accessibilityIdentifier("studyTag-\(tag.name)")
        }
    }
}

/// Kept above the destination view so dismissing the editor does not lose feedback.
struct NoteSaveNoticeView: View {
    let notice: NoteSaveNotice
    let clear: () -> Void

    var body: some View {
        Label(notice.message, systemImage: "checkmark.circle.fill")
            .font(.subheadline)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.regularMaterial)
            .accessibilityIdentifier("noteSaveNotice")
            .task(id: notice.id) {
                do {
                    // Let the editor dismissal finish before VoiceOver announces success.
                    try await Task.sleep(for: .milliseconds(500))
                    UIAccessibility.post(notification: .announcement, argument: notice.message)
                    try await Task.sleep(for: .seconds(4))
                    clear()
                } catch { } // A replaced notice cancels its old expiry task.
            }
    }
}


private struct WidgetCardRoute: Identifiable, Equatable {
    let id: UUID
    let answer: Bool
}
private struct WidgetCardPreview: View {
    @Bindable var store: StudyStore
    let route: WidgetCardRoute
    let close: () -> Void
    @State private var item: NoteItem?
    @State private var revealed = false
    @State private var notice: String?
    @State private var startStudy = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let item {
                        Text(item.deckName).font(.subheadline).foregroundStyle(.secondary)
                        Text(item.kind == .imageOcclusion ? "画像の問題は学習画面で確認できます" : item.content.question).font(.title2.bold())
                        if item.kind != .imageOcclusion {
                            Button(revealed ? "答えを隠す" : "答えを見る") { revealed.toggle() }
                                .buttonStyle(SecondaryActionStyle())
                            if revealed {
                                Text(item.content.answer).font(.title3).textSelection(.enabled)
                                Text("思い出すきっかけになりましたね").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("学習記録は、学習画面で評価したときに保存されます。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text(notice ?? "カードを確認中…").foregroundStyle(.secondary) }
                    if item != nil, let notice { Text(notice).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            .safeAreaInset(edge: .bottom) {
                if item != nil {
                    BottomActionArea {
                        Button("このカードを正式に復習") {
                            do {
                                try store.repository.startWidgetCard(route.id, now: Date())
                                store.refreshHome()
                                startStudy = true
                                close()
                            } catch { notice = error.localizedDescription }
                        }.buttonStyle(PrimaryActionStyle())
                    }
                }
            }
            .navigationTitle("今日の1枚").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる", action: close) } }
            .task(id: route) {
                do {
                    item = try store.repository.widgetCard(route.id, now: Date())
                    revealed = route.answer
                    if item == nil { notice = "このカードは今の学習対象ではありません。ホームで最新のカードを確認してください。" }
                } catch { notice = error.localizedDescription }
            }
        }
        .onDisappear {
            if startStudy { store.resume() }
        }
    }
}
