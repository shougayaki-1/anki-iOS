import SwiftUI
import SwiftData
import UIKit

struct SettingsView: View {
    @Bindable var store: StudyStore
    let probeContainer: ModelContainer
    @Environment(\.openURL) private var openURL
    @State private var requestingNotification = false
    @State private var backup = false
    @State private var widgetRefreshRequested = false
    @State private var lastWidgetRefreshFeedbackAt: Date?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "暗記ノート")
                                .font(.headline).accessibilityIdentifier("appDisplayName")
                            Text("覚える、思い出す、少しずつ。")
                                .font(.subheadline).foregroundStyle(Color("SecondaryText"))
                        }
                    } icon: {
                        Image(systemName: "rectangle.on.rectangle").foregroundStyle(Color("AccentColor"))
                            .accessibilityHidden(true)
                    }
                    Text("カードと学習履歴は端末内に保存します。機種変更の前にバックアップを書き出してください。")
                        .font(.footnote).foregroundStyle(Color("SecondaryText"))
                }
                StudySettingsSection(store: store)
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
                Section("タイピング回答") {
                    NavigationLink("回答の保存設定") { TypedAnswerSettingsView(store: store) }
                        .accessibilityIdentifier("typedAnswerSettings")
                }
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
                Section {
                    Toggle("復習が必要な日だけ通知", isOn: Binding(get: { store.settings.notification.enabled }, set: { enabled in
                        Task {
                            requestingNotification = true
                            defer { requestingNotification = false }
                            await store.setNotificationEnabled(enabled)
                        }
                    })).disabled(requestingNotification).accessibilityIdentifier("notificationToggle")
                    LabeledContent("予約通知", value: "\(store.scheduledNotificationCount)件").accessibilityIdentifier("notificationCount")
                    DatePicker("通知時刻", selection: Binding(get: {
                        Calendar.current.date(bySettingHour: store.settings.notification.hour, minute: store.settings.notification.minute, second: 0, of: store.clock()) ?? store.clock()
                    }, set: { date in
                        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                        update { $0.notification.hour = parts.hour ?? 20; $0.notification.minute = parts.minute ?? 0 }
                    }), displayedComponents: .hourAndMinute)
                    if store.settings.notification.enabled && store.notificationPermission == .denied {
                        Text("通知権限がありません。設定アプリで許可してください。")
                        Button("設定アプリを開く") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                    }
                    if let failure = store.notificationFailure {
                        Text(failure).foregroundStyle(.red)
                        Button("通知を再計画", action: store.scheduleNotifications)
                    }
                    Text("新規カードだけでは通知しません。今後30日分を予約し、学習・Undo・予定変更・起動時に更新します。長期間アプリを開かない場合の補充や、iOSの配信時刻は保証されません。")
                        .font(.footnote).foregroundStyle(Color("SecondaryText"))
                } header: { Text("通知").foregroundStyle(Color("SecondaryText")) }.headerProminence(.increased)
                Section {
                    Picker("フィードバック", selection: Binding(get: { store.settings.hapticsMode }, set: { value in update { $0.hapticsMode = value } })) {
                        ForEach(HapticsMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text("答え表示・評価・Undo・保存完了などで控えめに反応します。「豊か」は対応実機で今回の最大回答回数に達したときだけカスタムパターンを使います。日次目標の達成では鳴りません。「オフ」はアプリ独自の触覚を止めます。")
                        .font(.footnote).foregroundStyle(Color("SecondaryText"))
                } header: { Text("触覚").foregroundStyle(Color("SecondaryText")) }.headerProminence(.increased)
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
                    Text("解答の表示順は答え表示後に適用します。答え表示後、スクロール不要なカードはカード上で上下左右、スクロールが必要なカードは本文上で左右・下部操作領域で上下左右にスワイプ評価できます。長文の本文上下操作はスクロール専用です。スワイプをオフにした場合やVoiceOver使用中は評価ボタンを使えます。画像マスクは常に表示し、端末の文字サイズと「視差効果を減らす」設定を反映します。")
                        .fixedSize(horizontal: false, vertical: true)
                        .font(.footnote).foregroundStyle(Color("SecondaryText"))
                } header: { Text("学習画面").foregroundStyle(Color("SecondaryText")) }.headerProminence(.increased)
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
                    Text("既存デッキはすべてオフです。音声はiOS標準機能を使い、消音スイッチを尊重します。再生速度は倍率ではありません。")
                        .font(.footnote).foregroundStyle(Color("SecondaryText"))
                } header: { Text("英文読み上げ") }.headerProminence(.increased)
                Section { Button("バックアップ・復元") { backup = true }.accessibilityIdentifier("openBackup") } header: { Text("データ").foregroundStyle(Color("SecondaryText")) }.headerProminence(.increased)
                #if DEBUG
                Section {
                    NavigationLink("Phase 0検証") { Phase0View().modelContainer(probeContainer) }
                } header: { Text("開発検証").foregroundStyle(Color("SecondaryText")).accessibilityIdentifier("settingsDevelopmentHeader") }.headerProminence(.increased)
                #endif
            }.scrollDismissesKeyboard(.interactively).navigationTitle("設定")
                .sheet(isPresented: $backup) { BackupView(store: store) }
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

struct StudySettingsSection: View {
    @Bindable var store: StudyStore
    @State private var lastGoal = 20
    var body: some View {
        Section {
            NumericSettingRow(title: "1日の新規上限", value: String(store.settings.dailyNewLimit), unit: "枚", identifier: "dailyNewLimit") { text in
                save(text, range: StudySettings.newLimitRange) { $0.dailyNewLimit = $1 }
            }
            Text("0〜500枚。0枚では新規カードを学習しません。")
                .font(.footnote).foregroundStyle(Color("SecondaryText"))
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
            Text("目標は1〜500枚。オフにすると未確定の入力を取り消し、この画面では直前の保存値でオンに戻します。再訪時は20枚です。目標達成後も学習できます。")
                .font(.footnote).foregroundStyle(Color("SecondaryText"))
            NumericSettingRow(title: "学習日切替", value: String(store.settings.dayStartHour), unit: "時", identifier: "dayStartHour") { text in
                save(text, range: StudySettings.dayStartRange) { $0.dayStartHour = $1 }
            }
            Text("0〜23時（0＝午前0時、23＝午後11時）。学習日の境界で、通知時刻とは別です。")
                .font(.footnote).foregroundStyle(Color("SecondaryText"))
            Text("数値は「完了」で保存します。キャンセル・別の欄への移動・画面離脱では未確定の入力を取り消します。")
                .font(.footnote).foregroundStyle(Color("SecondaryText"))
        } header: { Text("学習").foregroundStyle(Color("SecondaryText")) }.headerProminence(.increased)
            .onAppear { lastGoal = store.settings.dailyGoal ?? 20 }
    }
    private func save(_ text: String, range: ClosedRange<Int>, edit: (inout StudySettings, Int) -> Void) -> NumericSettingError? {
        guard let value = NumericSettingsInput.integer(text, in: range) else {
            return .invalid("\(range.lowerBound)〜\(range.upperBound)の整数を入力してください。")
        }
        return store.updateSettings { edit(&$0, value) } ? nil : .saveFailed
    }
}

struct StudySettingsView: View {
    @Bindable var store: StudyStore
    var body: some View {
        Form {
            StudySettingsSection(store: store)
            Section {
                Text("新規上限は全デッキ・全モード共通です。変更しても今日の学習履歴は保持します。学習目標の達成後も学習できます。")
            }
        }.scrollDismissesKeyboard(.interactively).navigationTitle("学習設定")
    }
}


/// Kept out of DeckManagerView to avoid coupling speech with folder-tree edits.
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
