import SwiftUI
import SwiftData
import UIKit

enum SettingsRoute: Hashable {
    case pace, appearance, speech, notifications, review
    case newLimit(Set<UUID>)
}

struct SettingsView: View {
    @Bindable var store: StudyStore
    let probeContainer: ModelContainer
    @State private var backup = false

    var body: some View {
        NavigationStack(path: $store.settingsPath) {
            List {
                Section {
                    NavigationLink(value: SettingsRoute.pace) {
                        row("学習ペース", "target", "\(goalSummary)・新規\(store.settings.dailyNewLimit)枚/日")
                    }.accessibilityIdentifier("settingsPace")
                    NavigationLink(value: SettingsRoute.appearance) {
                        row("カード表示と操作", "rectangle.on.rectangle",
                            "文字\(store.settings.reviewAppearance.textSize.title)・スワイプ\(store.settings.reviewAppearance.gesturesEnabled ? "オン" : "オフ")")
                    }.accessibilityIdentifier("settingsAppearance")
                    NavigationLink(value: SettingsRoute.speech) {
                        row("読み上げ", "speaker.wave.2", "\(store.settings.speech.accent.title)・\(store.settings.speech.pace.title)")
                    }.accessibilityIdentifier("settingsSpeech")
                    NavigationLink(value: SettingsRoute.notifications) {
                        row("通知とウィジェット", "bell", notificationSummary, warning: needsPermission || store.notificationFailure != nil || store.widgetFailure != nil)
                    }.accessibilityIdentifier("settingsNotifications")
                    Button { backup = true } label: {
                        HStack {
                            row("データとバックアップ", "externaldrive", backupSummary, warning: store.snapshotFailure != nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("openBackup")
                    NavigationLink(value: SettingsRoute.review) {
                        row("復習の詳細設定", "slider.horizontal.3", "目標保持率 \(Int((store.settings.desiredRetention * 100).rounded()))%")
                    }.accessibilityIdentifier("settingsReview")
                } footer: {
                    Text("カードと学習履歴はこの端末に保存します。機種変更の前に完全バックアップを書き出してください。")
                }
                #if DEBUG
                Section {
                    NavigationLink("Phase 0検証") { Phase0View().modelContainer(probeContainer) }
                } header: { Text("開発検証").foregroundStyle(Color("SecondaryText")).accessibilityIdentifier("settingsDevelopmentHeader") }.headerProminence(.increased)
                #endif
                Section {
                    LabeledContent {
                        Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    } label: {
                        Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "暗記ノート")
                            .accessibilityIdentifier("appDisplayName")
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("設定")
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .pace: StudySettingsView(store: store)
                case .appearance: appearance
                case .speech: speech
                case .notifications: NotificationSettingsView(store: store)
                case .review: advancedReview
                case .newLimit(let ids): NewLimitDestination(store: store, deckIDs: ids)
                }
            }
            .sheet(isPresented: $backup) { BackupView(store: store) }
        }
    }

    private func row(_ name: String, _ icon: String, _ value: String, warning: Bool = false) -> some View {
        Label {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(name).fixedSize()
                    Spacer(minLength: 8)
                    Text(value).font(.subheadline).foregroundStyle(warning ? Color.orange : Color.secondary).fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                    Text(value).font(.subheadline).foregroundStyle(warning ? Color.orange : Color.secondary)
                }
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(Color("AccentColor"))
        }
    }

    private var goalSummary: String {
        store.settings.dailyGoal.map { "目標\($0)枚" } ?? "目標オフ"
    }

    private var needsPermission: Bool {
        store.settings.notification.enabled && store.notificationPermission != .allowed
    }

    private var notificationSummary: String {
        if needsPermission { return "通知の許可が必要" }
        if store.notificationFailure != nil { return "通知を要確認" }
        if store.widgetFailure != nil { return "更新を要確認" }
        let value = store.settings.notification
        return value.enabled ? String(format: "通知 %02d:%02d", value.hour, value.minute) : "通知オフ"
    }

    private var backupSummary: String {
        if store.snapshotFailure != nil { return "復元ポイントを要確認" }
        if !store.snapshotPolicy.enabled { return "自動作成オフ" }
        return store.snapshots.first.map { "端末内 \($0.createdAt.formatted(.dateTime.month().day()))" } ?? "端末内に未作成"
    }

    private var appearance: some View {
        Form {
            Section {
                Toggle("スワイプ操作を有効にする", isOn: Binding(
                    get: { store.settings.reviewAppearance.gesturesEnabled },
                    set: { enabled in update { $0.reviewAppearance.gesturesEnabled = enabled } }
                )).accessibilityIdentifier("reviewGesturesToggle")
                Picker("文字サイズ", selection: Binding(
                    get: { store.settings.reviewAppearance.textSize },
                    set: { value in update { $0.reviewAppearance.textSize = value } }
                )) {
                    ForEach(ReviewTextSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("reviewTextSize")
                Picker("画像の表示", selection: Binding(
                    get: { store.settings.reviewAppearance.imageDisplay },
                    set: { value in update { $0.reviewAppearance.imageDisplay = value } }
                )) {
                    ForEach(ReviewImageDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("reviewImageDisplay")
                Toggle(isOn: Binding(
                    get: { store.settings.reviewAppearance.answerFirst },
                    set: { value in update { $0.reviewAppearance.answerFirst = value } }
                )) { Text("解答を先に表示").fixedSize(horizontal: false, vertical: true) }
                .accessibilityIdentifier("reviewAnswerFirst")
                Toggle("学習時のアニメーション", isOn: Binding(
                    get: { store.settings.reviewAppearance.animationsEnabled },
                    set: { value in update { $0.reviewAppearance.animationsEnabled = value } }
                )).accessibilityIdentifier("reviewAnimationsToggle")
                Text("解答の表示順は答えを開いた後に適用します。画像マスクは常に表示されます。")
                    .font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("スワイプ評価と表示のルール") {
                    Text("答えを開いた後、カード上で上下左右にスワイプして評価します。長文は上下にスクロールできます。本文上では左右、下部の操作領域では上下左右が使えます。")
                    Text("スワイプをオフにした場合やVoiceOver使用中は評価ボタンを使えます。文字サイズと「視差効果を減らす」は端末の設定も反映します。")
                }.font(.subheadline)
            } header: { Text("学習画面") }
            Section {
                Picker("フィードバック", selection: Binding(get: { store.settings.hapticsMode }, set: { value in update { $0.hapticsMode = value } })) {
                    ForEach(HapticsMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("答えの表示・評価・Undo・保存完了などで反応します。オフでアプリ独自の触覚を止めます。")
                    .font(.footnote).foregroundStyle(.secondary)
                if store.settings.hapticsMode == .rich {
                    Text("対応機種で今回の上限に達したときに特別な触覚を使います。日次目標の達成時には鳴りません。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("触覚") }
        }.navigationTitle("カード表示と操作").navigationBarTitleDisplayMode(.inline)
    }

    private var speech: some View {
        Form {
            Section {
                Picker("英語音声", selection: Binding(
                    get: { store.settings.speech.accent },
                    set: { accent in update { $0.speech.accent = accent } }
                )) {
                    ForEach(SpeechAccent.allCases) { accent in Text(accent.title).tag(accent) }
                }.accessibilityIdentifier("speechAccent")
                Picker("読み上げの速さ", selection: Binding(
                    get: { store.settings.speech.pace },
                    set: { pace in update { $0.speech.pace = pace } }
                )) {
                    ForEach(SpeechPace.allCases) { pace in Text(pace.title).tag(pace) }
                }.accessibilityIdentifier("speechPace")
                NavigationLink("デッキ別の自動読み上げ") { DeckSpeechSettingsView(store: store) }
            } footer: {
                Text("自動読み上げの初期値はオフです。カードの指定を優先し、子デッキには自動継承しません。iOS標準音声を使い、消音スイッチを尊重します。")
            }
        }.navigationTitle("読み上げ").navigationBarTitleDisplayMode(.inline)
    }

    private var advancedReview: some View {
        Form {
            Section {
                Toggle("同じノートの兄弟カードを同日抑制", isOn: Binding(
                    get: { store.settings.siblingBuryEnabled }, set: { value in update { $0.siblingBuryEnabled = value } }
                ))
                Text("短期学習・再学習は例外です。復習予定そのものは変更しません。")
                    .font(.footnote).foregroundStyle(Color("SecondaryText"))
            } header: { Text("関連カード").foregroundStyle(Color("SecondaryText")) }.headerProminence(.increased)
            Section {
                RetentionSettingControls(store: store)
                Text("復習間隔の目標です。変更は次の回答から適用され、既存の復習予定は変わりません。")
                    .font(.footnote).foregroundStyle(Color("SecondaryText"))
                NavigationLink("FSRS個人最適化") { FSRSOptimizationView(store: store) }
                    .accessibilityIdentifier("openFSRSOptimization")
            } header: { Text("FSRS-6").foregroundStyle(Color("SecondaryText")) }.headerProminence(.increased)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("復習の詳細設定").navigationBarTitleDisplayMode(.inline)
    }

    private func update(_ edit: (inout StudySettings) -> Void) {
        store.updateSettings(edit)
    }
}

private struct NotificationSettingsView: View {
    let store: StudyStore
    @Environment(\.openURL) private var openURL
    @State private var requestingNotification = false
    @State private var widgetRefreshRequested = false
    @State private var lastWidgetRefreshFeedbackAt: Date?

    var body: some View {
        Form {
            Section {
                Toggle("復習が必要な日だけ通知", isOn: Binding(
                    get: { store.settings.notification.enabled }, set: requestNotification
                )).disabled(requestingNotification).accessibilityIdentifier("notificationToggle")
                if store.settings.notification.enabled {
                    if store.notificationPermission != .allowed {
                        Label("通知の許可が必要です", systemImage: "exclamationmark.triangle")
                        if store.notificationPermission == .unknown {
                            Button("通知を許可する") { requestNotification(true) }.disabled(requestingNotification)
                        }
                        Button("設定アプリを開く") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                    LabeledContent("予約通知", value: "\(store.scheduledNotificationCount)件").accessibilityIdentifier("notificationCount")
                    DatePicker("通知時刻", selection: Binding(get: {
                        Calendar.current.date(bySettingHour: store.settings.notification.hour, minute: store.settings.notification.minute, second: 0, of: store.clock()) ?? store.clock()
                    }, set: { date in
                        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                        update { $0.notification.hour = parts.hour ?? 20; $0.notification.minute = parts.minute ?? 0 }
                    }), displayedComponents: .hourAndMinute)
                }
                if let failure = store.notificationFailure {
                    Text(failure).foregroundStyle(.red)
                    Button("通知を再計画", action: store.scheduleNotifications)
                }
            } header: { Text("通知") } footer: {
                Text("新規カードだけでは通知しません。今後30日分を予約し、起動時や学習・Undo・予定変更の後に更新します。配信時刻はiOSが管理します。")
            }
            Section("Live Activity") {
                Toggle("学習の進捗を表示", isOn: Binding(get: { store.liveActivityEnabled }, set: { store.setLiveActivityEnabled($0) }))
                    .accessibilityIdentifier("liveActivityEnabled")
                Text("ロック画面とDynamic Islandに現在のセッションを表示します。問題・答え・デッキ名・経過時間は表示しません。表示にはiOS側のLive Activity許可も必要です。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("ウィジェット") {
                Text("「今日の1枚」には問題文とデッキ名、「これからの復習」には問題文が表示されることがあります。進捗や連続日数の表示に問題文は含みません。答えはアプリで確認します。")
                    .font(.footnote)
                DisclosureGroup("このiPhoneで共有する情報") {
                    Text("ウィジェットを追加していなくても、学習の進捗や復習予定を端末内の共有領域に保存します。候補があればカードID・デッキ名・問題文も保存します。画像問題は定型文を使い、画像と答えは共有しません。外部サーバーには送信しません。")
                    Text("ホーム画面の追加メニューから「暗記ノート」を選べます。更新の頻度や時刻はiOSが管理します。")
                }
                .font(.subheadline)
                .accessibilityIdentifier("widgetSharingDetails")
                Button("ウィジェットの更新をリクエスト") { requestWidgetRefresh() }
                    .accessibilityIdentifier("refreshWidget")
                if let failure = store.widgetFailure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("widgetRefreshFailure")
                } else if widgetRefreshRequested {
                    Label("ウィジェットの更新をリクエストしました", systemImage: "arrow.clockwise.circle")
                        .font(.footnote)
                        .foregroundStyle(Color("SecondaryText"))
                        .accessibilityIdentifier("widgetRefreshRequested")
                    Text("表示への反映時刻はiOSが管理するため、すぐに変わらない場合があります。")
                        .font(.footnote)
                        .foregroundStyle(Color("SecondaryText"))
                }
            }
        }.navigationTitle("通知とウィジェット").navigationBarTitleDisplayMode(.inline)
    }

    private func requestNotification(_ enabled: Bool) {
        guard !requestingNotification else { return }
        requestingNotification = true
        Task {
            defer { requestingNotification = false }
            await store.setNotificationEnabled(enabled)
        }
    }

    private func requestWidgetRefresh() {
        let isRetry = store.widgetFailure != nil
        // Old asynchronous failures must not block acknowledgment of a new request.
        store.widgetFailure = nil
        widgetRefreshRequested = false
        guard store.refreshWidget(), store.widgetFailure == nil else { return }

        widgetRefreshRequested = true
        // The inline status represents request acceptance; only haptics and
        // VoiceOver announcements are throttled during rapid consecutive taps.
        let now = Date()
        if !isRetry, let last = lastWidgetRefreshFeedbackAt,
           now.timeIntervalSince(last) < 1 { return }
        lastWidgetRefreshFeedbackAt = now
        store.haptics.play(.widgetRefreshRequest, mode: store.settings.hapticsMode)
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement,
                                 argument: "ウィジェットの更新をリクエストしました。実際の反映時刻はiOSが管理します。")
        }
    }
    private func update(_ edit: (inout StudySettings) -> Void) {
        store.updateSettings(edit)
    }
}

private struct RetentionSettingControls: View {
    let store: StudyStore
    @FocusedValue(\.numericSettingEditing) private var editingNumber
    @Environment(\.scenePhase) private var scenePhase
    @State private var preview: Int?
    @State private var dragOrigin: Double?
    @State private var cancelled = false

    private var saved: Int { Int((store.settings.desiredRetention * 100).rounded()) }

    var body: some View {
        VStack(spacing: 8) {
            NumericSettingRow(title: "目標保持率", value: String(preview ?? saved), unit: "%", identifier: "desiredRetention") { text in
                guard let percent = NumericSettingsInput.integer(text, in: StudySettings.retentionPercentRange) else {
                    return .invalid("80〜97の整数を入力してください。")
                }
                return save(percent) ? nil : .saveFailed
            }
            .disabled(dragOrigin != nil)
            Slider(value: Binding(
                get: { Double(preview ?? saved) },
                set: { if !cancelled { preview = Int($0.rounded()) } }
            ), in: 80...97, step: 1, onEditingChanged: { editing in
                if editing {
                    cancelled = false
                    dragOrigin = store.settings.desiredRetention
                } else {
                    let canCommit = !cancelled && dragOrigin == store.settings.desiredRetention && scenePhase == .active
                    let final = preview
                    preview = nil
                    dragOrigin = nil
                    cancelled = false
                    if canCommit, let final { _ = save(final) }
                }
            }) { Text("目標保持率") }
            .disabled(editingNumber == true)
            .accessibilityIdentifier("desiredRetentionSlider")
            .accessibilityValue("\(preview ?? saved)%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: _ = save(min(StudySettings.retentionPercentRange.upperBound, saved + 1))
                case .decrement: _ = save(max(StudySettings.retentionPercentRange.lowerBound, saved - 1))
                @unknown default: break
                }
            }
        }
        .onChange(of: store.settings.desiredRetention) { _, _ in cancelDrag() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { cancelDrag() } }
        .onDisappear { cancelDrag() }
    }

    private func cancelDrag() {
        if dragOrigin != nil { cancelled = true }
        dragOrigin = nil
        preview = nil
    }

    private func save(_ percent: Int) -> Bool {
        guard percent != saved else { return true }
        return store.updateSettings { $0.desiredRetention = Double(percent) / 100 }
    }
}

struct StudySettingsView: View {
    let store: StudyStore
    @State private var lastGoal = 20

    var body: some View {
        Form {
            Section {
                Toggle("学習目標を有効にする", isOn: Binding(
                    get: { store.settings.dailyGoal != nil }, set: { enabled in
                        if let goal = store.settings.dailyGoal { lastGoal = goal }
                        store.updateSettings { $0.dailyGoal = enabled ? lastGoal : nil }
                    }
                )).accessibilityIdentifier("dailyGoalToggle")
                if let goal = store.settings.dailyGoal {
                    NumericSettingRow(title: "学習目標", value: String(goal), unit: "枚", identifier: "dailyGoal") { text in
                        save(text, range: StudySettings.goalRange) { $0.dailyGoal = $1 }
                    }
                }
            } header: { Text("1日の学習目標") } footer: {
                Text("1〜500枚。目標に達した後も学習できます。")
            }
            Section {
                NumericSettingRow(title: "1日の新規上限", value: String(store.settings.dailyNewLimit), unit: "枚", identifier: "dailyNewLimit") { text in
                    save(text, range: StudySettings.newLimitRange) { $0.dailyNewLimit = $1 }
                }
            } footer: {
                Text("初めて学ぶカードの1日分の枠です。0〜500枚。0枚でも復習できます。全体・親・デッキ別の枠がすべて適用されます。")
            }
            Section {
                NavigationLink {
                    SessionSettingsView(store: store)
                } label: {
                    Text(HomeStudyPresentation.sessionSummary(answerLimit: store.sessionAnswerLimit, responseMode: store.sessionResponseMode))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("openSessionAnswerLimit")
            } footer: {
                Text("回答形式と1回の上限は新しく始める学習から適用します。再開と「続ける」では開始時の条件を引き継ぎます。")
            }
            Section {
                NumericSettingRow(title: "学習日切替", value: String(store.settings.dayStartHour), unit: "時", identifier: "dayStartHour") { text in
                    save(text, range: StudySettings.dayStartRange) { $0.dayStartHour = $1 }
                }
            } footer: {
                Text("0〜23時。学習日が切り替わる時刻です。通知時刻とは別です。\n数値は「完了」で保存します。キャンセル、別の欄への移動、画面を離れる操作で未確定の入力を取り消します。")
            }
        }
        .onAppear { if let goal = store.settings.dailyGoal { lastGoal = goal } }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("学習ペース").navigationBarTitleDisplayMode(.inline)
    }

    private func save(_ text: String, range: ClosedRange<Int>, edit: (inout StudySettings, Int) -> Void) -> NumericSettingError? {
        guard let value = NumericSettingsInput.integer(text, in: range) else {
            return .invalid("\(range.lowerBound)〜\(range.upperBound)の整数を入力してください。")
        }
        return store.updateSettings { edit(&$0, value) } ? nil : .saveFailed
    }
}

struct NewLimitDestination: View {
    let store: StudyStore
    let deckIDs: Set<UUID>

    var body: some View {
        if deckIDs.isEmpty {
            StudySettingsView(store: store)
        } else if deckIDs.count == 1, let id = deckIDs.first, store.decks.contains(where: { $0.id == id }) {
            DeckEditorView(store: store, deckID: id)
        } else {
            List {
                Section {
                    ForEach(store.decks.filter { deckIDs.contains($0.id) }) { deck in
                        NavigationLink(deck.name) { DeckEditorView(store: store, deckID: deck.id) }
                    }
                } footer: {
                    Text("この画面を開いたときに新規上限に達していたデッキです。親デッキの上限は子デッキ全体で共有します。")
                }
            }.navigationTitle("デッキの新規上限").navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct DeckSpeechSettingsView: View {
    @Bindable var store: StudyStore
    var body: some View {
        Form {
            ForEach(store.decks) { deck in
                Picker(deck.name, selection: Binding(
                    get: { store.settings.speech.deckAutoplay[deck.id.uuidString] ?? .off },
                    set: { value in
                        _ = store.updateSettings {
                            if value == .off { $0.speech.deckAutoplay.removeValue(forKey: deck.id.uuidString) }
                            else { $0.speech.deckAutoplay[deck.id.uuidString] = value }
                        }
                    }
                )) {
                    ForEach(SpeechAutoplay.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .accessibilityIdentifier("deckSpeech-\(deck.id.uuidString)")
            }
            Text("デッキごとに独立して設定します。カードで個別設定した場合はそちらを優先します。子デッキには自動継承されません。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("デッキ別読み上げ")
    }
}
