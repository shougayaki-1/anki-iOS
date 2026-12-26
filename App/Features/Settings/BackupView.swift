import SwiftUI
import UniformTypeIdentifiers

extension UTType { static let studyBackup = UTType(exportedAs: "dev.shoug.studybackup", conformingTo: .zip) }

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.studyBackup, .zip] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BackupError.invalidArchive }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

enum BackupExportResult {
    case saved, cancelled
    var message: String {
        self == .saved ? "バックアップを書き出しました。" : "書き出しを取り消しました。保存は完了していません。"
    }
    var icon: String { self == .saved ? "checkmark.circle.fill" : "arrow.uturn.backward" }
}

struct BackupView: View {
    @Bindable var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var activity: String?
    @State private var selected: ValidatedBackup?
    @State private var sourceName = ""
    @State private var confirmation = false
    @State private var failure: String?
    @State private var exportResult: BackupExportResult?
    @State private var restored: BackupRestoreOutcome?
    @State private var showingPoints = false
    @State private var diskBytes: Int64?

    private var busy: Bool { activity != nil || exporting || importing || store.snapshotWorking }

    var body: some View {
        NavigationStack {
            Group {
                if let restored { restoreCompletion(restored) }
                else if let selected { restorePreview(selected) }
                else { backupForm }
            }
            .navigationTitle(selected == nil ? "データとバックアップ" : "復元内容の確認")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { store.refreshSnapshots() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selected != nil {
                        Button("キャンセル") { selected = nil; sourceName = "" }
                            .accessibilityIdentifier("cancelRestorePreview")
                            .disabled(busy)
                    } else { Button("閉じる") { dismiss() }.disabled(busy) }
                }
            }
            .interactiveDismissDisabled(busy)
            .safeAreaInset(edge: .bottom) {
                if let message = activity ?? (store.snapshotWorking ? "復元ポイントを作成中" : nil) {
                    HStack { ProgressView(); Text(message) }
                        .font(.subheadline).padding().frame(maxWidth: .infinity).background(.bar)
                }
            }
            .fileExporter(isPresented: $exporting, document: document, contentTypes: [.studyBackup],
                          defaultFilename: "Study-\(store.clock().formatted(.iso8601.year().month().day().dateSeparator(.dash)))") { outcome in
                document = nil
                switch outcome {
                case .success:
                    exportResult = .saved
                    store.haptics.play(.backupCompleted, mode: store.settings.hapticsMode)
                    UIAccessibility.post(notification: .announcement, argument: exportResult?.message)
                case .failure(let error):
                    if (error as? CocoaError)?.code == .userCancelled { exportResult = .cancelled }
                    else { failure = "書き出しを完了できませんでした。\n" + error.localizedDescription }
                }
            } onCancellation: {
                document = nil
                exportResult = .cancelled
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.studyBackup, .zip]) { result in
                switch result {
                case .success(let url):
                    validate(name: url.lastPathComponent) { try await BackupService.read(url) }
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { failure = error.localizedDescription }
                }
            }
            .alert("現在のデータをすべて置き換えますか？", isPresented: $confirmation) {
                Button("キャンセル", role: .cancel) {}
                Button("置換して復元", role: .destructive) { restore() }.accessibilityIdentifier("confirmRestoreBackup")
            } message: {
                Text("現在のカード・履歴・設定・メディアなどを置き換えます。直前の復元ポイントを作成し、新しい保存領域への復元に成功した場合だけ切り替えます。")
            }
            .alert("バックアップ処理に失敗しました", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("閉じる", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
    }

    private var backupForm: some View {
        Form {
            Section {
                Button("完全バックアップを書き出す", systemImage: "square.and.arrow.up", action: export)
                    .buttonStyle(PrimaryActionStyle())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("exportBackup")
            } header: { Text("機種変更・紛失への備え") } footer: {
                Text("カード・学習履歴・FSRSの状態・設定・下書き・画像・音声などを1つの .studybackup に保存します。機種変更に備えて、保存先にはこのiPhoneの外を選んでください。")
            }
            if let exportResult {
                Section {
                    Label(exportResult.message, systemImage: exportResult.icon)
                        .accessibilityIdentifier("backupResult")
                    if exportResult == .saved {
                        Text("「ファイル」で選んだ場所に保存しました。端末の外でも開ける場所に保管してください。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button("ファイルから復元", systemImage: "doc.badge.arrow.up") {
                    guard !busy else { return }
                    exportResult = nil
                    importing = true
                }.accessibilityIdentifier("importBackup")
            } footer: {
                Text("ファイルを選ぶと、置き換える前に内容を確認できます。教材の共有用ファイル（.studydeck）はライブラリで取り込みます。")
            }
            Section {
                if let error = store.snapshotFailure {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                        .accessibilityIdentifier("snapshotWarning")
                    Button("一覧と設定を再読み込み") { store.refreshSnapshots() }
                }
                DisclosureGroup(isExpanded: $showingPoints) {
                    pointControls
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("このiPhoneの復元ポイント")
                        Text(pointStatus).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.accessibilityIdentifier("localSnapshots")
            } footer: {
                Text("この端末だけに保存します。端末の故障・紛失には、完全バックアップの書き出しが必要です。")
            }
            Section("タイピング回答") {
                NavigationLink("回答の保存設定") { TypedAnswerSettingsView(store: store) }
                    .accessibilityIdentifier("typedAnswerSettings")
            }
        }
        .disabled(busy)
    }

    private var pointStatus: String {
        guard store.snapshotListFailure == nil else { return "一覧を要確認" }
        let state = store.snapshotPolicyFailure != nil ? "自動作成を要確認" :
            (store.snapshotPolicy.enabled ? "自動作成オン" : "自動作成オフ")
        guard let last = store.snapshots.first else {
            return store.snapshotFailure == nil ? "\(state)・未作成" : "\(state)・要確認"
        }
        let condition = store.snapshotValidationFailed(last) ? "・検証に失敗" : ""
        return "\(last.createdAt.formatted())（\(last.kind.title)）\(condition)\n\(state)"
    }

    @ViewBuilder private var pointControls: some View {
        if store.snapshotPolicyFailure == nil {
            Toggle("自動作成", isOn: Binding(get: { store.snapshotPolicy.enabled }, set: {
                var value = store.snapshotPolicy; value.enabled = $0; store.setSnapshotPolicy(value)
            })).accessibilityIdentifier("automaticSnapshot")
            if store.snapshotPolicy.enabled {
                Picker("作成間隔", selection: Binding(get: { store.snapshotPolicy.intervalHours }, set: {
                    var value = store.snapshotPolicy; value.intervalHours = $0; store.setSnapshotPolicy(value)
                })) {
                    ForEach([6, 12, 24, 48], id: \.self) { Text("\($0)時間").tag($0) }
                }
                if store.snapshotListFailure == nil {
                    if let last = store.snapshots.first(where: { $0.kind == .automatic }) {
                        if store.snapshotValidationFailed(last) {
                            Label("前回の自動作成分は検証に失敗しました。", systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.orange)
                        } else {
                            LabeledContent("前回の自動作成", value: last.createdAt.formatted())
                        }
                        LabeledContent("次の対象目安", value: last.createdAt.addingTimeInterval(store.snapshotPolicy.interval).formatted())
                    } else { Text("自動作成の記録はありません").font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        Button("今の復元ポイントを作成", action: createPoint)
            .accessibilityIdentifier("createSnapshot")
        if store.snapshotListFailure == nil {
            LabeledContent("使用容量", value: diskBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "確認中")
                .task(id: store.snapshots) {
                    let manager = store.localSnapshots
                    let bytes = await Task.detached(priority: .utility) { manager.diskBytes }.value
                    if !Task.isCancelled { diskBytes = bytes }
                }
            if !store.snapshots.isEmpty {
                Text("保存済みの世代を選ぶと、内容を検証します。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(store.snapshots) { entry in
                Button {
                    validate(name: "このiPhoneの復元ポイント（\(entry.kind.title)）") {
                        try await store.readSnapshot(entry)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.createdAt.formatted()).foregroundStyle(.primary)
                        if store.snapshotValidationFailed(entry) {
                            Label("検証に失敗・タップで再検証", systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                        Text("\(entry.kind.title) · \(entry.reason)").font(.caption)
                        Text("\(entry.decks)デッキ・\(entry.cards)カード · \(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.accessibilityIdentifier("snapshot-\(entry.id.uuidString)")
            }
        }
        Text("起動・画面復帰時に間隔を確認します。バックグラウンドでの作成は保証されません。画像・音声を含めて最大7世代、合計512MBまで保存します。変更前のポイントもこの枠に含み、新しい世代を保存できた後に古い世代を削除します。一覧情報を読めない世代・移行前の救済コピーは枠外です。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func restorePreview(_ backup: ValidatedBackup) -> some View {
        Form {
            Section {
                Label("検証済みのバックアップ", systemImage: "checkmark.shield")
                    .accessibilityIdentifier("verifiedBackup")
                Text(sourceName).font(.subheadline).foregroundStyle(.secondary)
                LabeledContent("作成日時", value: backup.manifest.createdAt.formatted())
                LabeledContent("アプリバージョン", value: backup.manifest.appVersion)
            } footer: {
                Text("ZIP構造・サイズ・チェックサム・データの参照関係を確認しました。現在のデータはまだ変更していません。")
            }
            Section("復元する内容") {
                LabeledContent("デッキ", value: "\(backup.data.decks.count)")
                LabeledContent("ノート", value: "\(backup.data.notes.count)")
                LabeledContent("カード", value: "\(backup.data.cards.count)")
                LabeledContent("回答履歴", value: "\(backup.data.logs.count)")
                LabeledContent("メディア（画像・音声）", value: "\(backup.data.media.count)")
            }
            Section {
                Text("現在のカード・履歴・設定・下書きなどをすべて置き換えます。直前の復元ポイントを作成できなければ復元を中止します。")
                    .font(.subheadline)
                Button("このバックアップで置換して復元", role: .destructive) {
                    guard !busy else { return }
                    confirmation = true
                }.accessibilityIdentifier("restoreBackup")
            }
        }
        .disabled(busy)
    }

    private func validate(name: String, read: @escaping @MainActor () async throws -> ValidatedBackup) {
        // Returning from Files can start an automatic snapshot. Read the selected
        // file now and keep replacement disabled until the snapshot has finished.
        guard activity == nil, !exporting, selected == nil, restored == nil else { return }
        exportResult = nil
        activity = "バックアップを検証中"
        Task {
            defer { activity = nil }
            do {
                let backup = try await read()
                sourceName = name
                selected = backup
            } catch {
                failure = "データは変更していません。別の世代またはファイルを選んでください。\n" + error.localizedDescription
            }
        }
    }

    private func createPoint() {
        guard !busy else { return }
        activity = "復元ポイントを作成中"
        Task {
            defer { activity = nil }
            do { try await store.createSnapshot(kind: .manual, reason: "手動復元ポイント") }
            catch { failure = error.localizedDescription }
        }
    }


    private func restoreCompletion(_ outcome: BackupRestoreOutcome) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 68)).foregroundStyle(.green).accessibilityHidden(true)
                Text("復元が完了しました").font(.title2.bold()).accessibilityIdentifier("backupResult")
                if let summary = outcome.summary {
                    Text(summary.description).multilineTextAlignment(.center).accessibilityIdentifier("restoredBackupCounts")
                }
                Text("カード・学習履歴・設定を復元しました。ホームから学習を再開できます。")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let warning = outcome.warning { Text(warning).font(.footnote).accessibilityIdentifier("backupCommittedWarning") }
                Button("ホームへ戻る") { dismiss(); store.selectedTab = 0 }
                    .buttonStyle(PrimaryActionStyle()).accessibilityIdentifier("backupReturnHome")
                Button("ライブラリで確認") { dismiss(); store.selectedTab = 1 }
                    .accessibilityIdentifier("backupOpenLibrary")
            }.padding(32).frame(maxWidth: .infinity)
        }
        .transition(.opacity)
        .task {
            UIAccessibility.post(notification: .announcement, argument: "復元が完了しました。" + (outcome.summary?.description ?? ""))
        }
    }
    private func export() {
        guard !busy else { return }
        activity = "完全バックアップを準備中"
        selected = nil; document = nil; exportResult = nil
        Task {
            defer { activity = nil }
            do {
                let bytes = try await BackupService.export(repository: store.repository, now: store.clock(),
                                                           appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                document = BackupDocument(data: bytes); exporting = true
            } catch { failure = error.localizedDescription }
        }
    }
    private func restore() {
        guard !busy, restored == nil, let selected else { return }
        activity = "復元ポイントを作成して復元中"
        Task {
            defer { activity = nil }
            await Task.yield()
            do {
                let outcome = try await store.restoreWithRestorePoint(selected)
                self.selected = nil; document = nil; exportResult = nil
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { restored = outcome }
                store.haptics.play(.backupCompleted, mode: store.settings.hapticsMode)
            } catch { failure = error.localizedDescription }
        }
    }
}

/// Available without a StudyStore: a migration/open error must not hide backups.
struct BackupRecoveryView: View {
    let location: StudyStorageLocation
    let recover: (ValidatedBackup) throws -> BackupRestoreOutcome
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [LocalSnapshot] = []
    @State private var selected: ValidatedBackup?
    @State private var working = false
    @State private var importing = false
    @State private var confirming = false
    @State private var failure: String?
    @State private var recoveryOutcome: BackupRestoreOutcome?
    @State private var rescueDocument: BackupDocument?
    @State private var exporting = false
    private var manager: LocalSnapshots { LocalSnapshots(location: location) }
    var body: some View {
        NavigationStack {
            Form {
                if let recoveryOutcome {
                    Section {
                        Label("復元が完了しました", systemImage: "checkmark.circle.fill")
                        if let summary = recoveryOutcome.summary { Text(summary.description) }
                        if let warning = recoveryOutcome.warning { Text(warning).foregroundStyle(.orange) }
                        Button("ホームへ戻る") { dismiss() }
                    }
                } else {
                Section {
                    Text("元の保存領域を開けないため、現在の完全復元ポイントは作成できません。正常なバックアップを検証して新しい保存領域へ復元し、成功した場合だけ切り替えます。元の保存領域は削除しません。")
                    Button("外部の.studybackupを選択") { selected = nil; importing = true }.disabled(working)
                    ForEach(entries) { entry in
                        Button("\(entry.createdAt.formatted()) · \(entry.kind.title) · \(entry.cards)カード") {
                            selected = nil; working = true
                            let manager = manager
                            Task {
                                defer { working = false }
                                do { selected = try await Task.detached(priority: .utility) { try manager.read(entry) }.value }
                                catch { failure = "この世代を読み込めません。他の世代を選んでください。\n" + error.localizedDescription }
                            }
                        }.disabled(working)
                    }
                }
                if let selected {
                    Section("検証済みの復元プレビュー") {
                        LabeledContent("作成日時", value: selected.manifest.createdAt.formatted())
                        Text("\(selected.data.decks.count)デッキ・\(selected.data.cards.count)カード・回答履歴\(selected.data.logs.count)件・メディア\(selected.data.media.count)件")
                        Text("全カード・FSRS状態・履歴・設定をこのバックアップの状態へ置換します。現在の開けないストアの変更は取り込まれません。")
                        Button("このバックアップから復元", role: .destructive) { confirming = true }.disabled(working)
                        Button("選択を取り消す", role: .cancel) { self.selected = nil }.disabled(working)
                    }
                }
                let rescues = MigrationRescue(location: location).archives
                if !rescues.isEmpty {
                    Section("移行前の救済ファイル") {
                        Text("SQLiteのWALを含めた整合コピーとメディアを保存しています。これは.studybackupではなく、旧アプリでの救済・調査用です。この画面からの完全復元は保証できません。")
                        ForEach(rescues, id: \.self) { url in
                            Button("\(url.lastPathComponent)を書き出す") {
                                working = true
                                Task {
                                    defer { working = false }
                                    do {
                                        let data = try await Task.detached(priority: .utility) { try Data(contentsOf: url, options: .mappedIfSafe) }.value
                                        rescueDocument = BackupDocument(data: data); exporting = true
                                    } catch { failure = error.localizedDescription }
                                }
                            }.disabled(working)
                        }
                    }
                }
                if working { ProgressView("検証・復元中") }
                }
            }
            .navigationTitle("バックアップから救済")
            .toolbar { Button("閉じる") { dismiss() }.disabled(working) }
            .interactiveDismissDisabled(working)
            .task {
                do { entries = try manager.list() }
                catch { failure = error.localizedDescription }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.studyBackup, .zip]) { result in
                do {
                    let url = try result.get(); working = true
                    Task {
                        defer { working = false }
                        do { selected = try await BackupService.read(url) }
                        catch { failure = error.localizedDescription }
                    }
                } catch { if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription } }
            }
            .fileExporter(isPresented: $exporting, document: rescueDocument, contentType: .zip, defaultFilename: "Study-Migration-Rescue") { result in
                if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription }
                rescueDocument = nil
            }
            .confirmationDialog("検証済みバックアップへ置換しますか？", isPresented: $confirming, titleVisibility: .visible) {
                Button("置換して復元", role: .destructive) {
                    guard let selected else { return }
                    working = true
                    Task { @MainActor in
                        defer { working = false }
                        await Task.yield()
                        do { recoveryOutcome = try recover(selected); self.selected = nil }
                        catch { failure = error.localizedDescription }
                    }
                }
            } message: { Text("元のストアを削除せず、検証済みの新しい保存領域へ切り替えます。") }
            .alert("救済処理に失敗しました", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("閉じる", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
    }
}
