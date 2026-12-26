import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    static let studyDeck = UTType(exportedAs: "dev.shoug.studydeck", conformingTo: .zip)
    static let ankiPackage = UTType(importedAs: "dev.shoug.anki-package", conformingTo: .zip)
}
struct DeckFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.studyDeck] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw BackupError.invalidArchive }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct DeckExportRequest: Identifiable {
    let id = UUID()
    let rootID: UUID
    let saveToFiles: Bool
    let title: String
    private let repositoryID: ObjectIdentifier
    private let revision: Int
    private let mutation: Int

    @MainActor init(rootID: UUID, store: StudyStore, saveToFiles: Bool = false) {
        self.rootID = rootID
        self.saveToFiles = saveToFiles
        title = store.decks.first { $0.id == rootID }?.shortName ?? "デッキ"
        repositoryID = ObjectIdentifier(store.repository)
        revision = store.dataRevision
        mutation = store.repository.mutationRevision
    }

    @MainActor func isCurrent(in store: StudyStore) -> Bool {
        repositoryID == ObjectIdentifier(store.repository) && revision == store.dataRevision &&
        mutation == store.repository.mutationRevision && store.decks.contains { $0.id == rootID }
    }

    var filename: String {
        // A deck name can contain slashes, control characters and arbitrary Unicode.
        // Limit scalars, not grapheme clusters, to keep the UTF-8 filename bounded.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let safe = String(String.UnicodeScalarView(title.unicodeScalars.filter { allowed.contains($0) }.prefix(36)))
            .trimmingCharacters(in: .whitespaces)
        return "\(safe.isEmpty ? "Deck" : safe)-\(rootID.uuidString.prefix(8))"
    }
}

private final class DeckShareFile: Sendable {
    let url: URL
    init(bytes: Data, filename: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DeckShare-\(UUID().uuidString)")
        url = directory.appendingPathComponent(filename).appendingPathExtension("studydeck")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do { try bytes.write(to: url, options: .atomic) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
    }

    func remove() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    deinit { remove() }
}

private struct DeckShareSheet: UIViewControllerRepresentable {
    let file: DeckShareFile
    let finished: @MainActor (Bool, Error?) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in
            Task { @MainActor in finished(completed, error) }
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Both the folder menu and the full export form start a new request. Never use a
/// previous deck's preview or share URL as the source of the next export.
struct DeckExportPresentation: ViewModifier {
    let store: StudyStore
    @Binding var request: DeckExportRequest?
    @Environment(\.dismiss) private var dismiss
    @State private var file: DeckShareFile?
    @State private var document: DeckFileDocument?
    @State private var sharing = false
    @State private var saving = false
    @State private var showingCompletion = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .disabled(request != nil)
            .interactiveDismissDisabled(request != nil)
            .overlay {
                if request != nil && file == nil {
                    ImportProcessingOverlay(phase: .exporting) { request = nil }
                }
            }
            .task(id: request?.id) {
                guard let request, file == nil else { return }
                await prepare(request)
            }
            .onDisappear {
                if file == nil { request = nil }
            }
            .sheet(isPresented: $sharing, onDismiss: clear) {
                if let file, let request {
                    DeckShareSheet(file: file) { completed, error in
                        guard self.request?.id == request.id else { return }
                        sharing = false
                        if let error {
                            if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription }
                        } else if completed {
                            store.haptics.play(.importCompleted, mode: store.settings.hapticsMode)
                            UIAccessibility.post(notification: .announcement, argument: "\(request.title)の共有操作が完了しました。")
                        }
                    }
                }
            }
            .fileExporter(isPresented: $saving, document: document, contentTypes: [.studyDeck],
                          defaultFilename: request?.filename) { outcome in
                document = nil
                switch outcome {
                case .success:
                    showingCompletion = true
                    store.haptics.play(.importCompleted, mode: store.settings.hapticsMode)
                case .failure(let error):
                    clear()
                    if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription }
                }
            } onCancellation: { clear() }
            .sheet(isPresented: $showingCompletion, onDismiss: clear) {
                if let file, let request {
                    NavigationStack {
                        DeckExchangeCompletionView(store: store, completion: .exported(name: request.title, url: file.url),
                            retry: { showingCompletion = false }, continueImport: { showingCompletion = false },
                            close: { showingCompletion = false; dismiss() })
                    }
                }
            }
            .alert("デッキを書き出せません", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) { Button("閉じる", role: .cancel) {} } message: { Text(failure ?? "") }
    }

    @MainActor private func prepare(_ target: DeckExportRequest) async {
        do {
            try Task.checkCancellation()
            guard target.isCurrent(in: store) else { throw StudyError.missingRecord }
            let bytes = try await DeckExchange.export(repository: store.repository, rootID: target.rootID)
            try Task.checkCancellation()
            let prepared = try await Task.detached(priority: .utility) {
                try DeckShareFile(bytes: bytes, filename: target.filename)
            }.value
            try Task.checkCancellation()
            guard target.id == request?.id else { return }
            guard target.isCurrent(in: store) else {
                failure = "書き出し中にデータが変更されました。対象を確認してやり直してください。"
                clear()
                return
            }
            file = prepared
            if target.saveToFiles {
                document = DeckFileDocument(data: bytes)
                saving = true
            } else {
                sharing = true
            }
        } catch {
            guard target.id == request?.id else { return }
            if !Task.isCancelled && !(error is CancellationError) { failure = error.localizedDescription }
            clear()
        }
    }

    private func clear() {
        file?.remove()
        file = nil
        document = nil
        request = nil
    }
}

struct DeckExchangeView: View {
    @Bindable var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    @State private var rootID: UUID?
    @State private var request: DeckExportRequest?
    @State private var preview: DeckExportPreview?
    @State private var previewRevision: Int?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var page = 0
    @State private var expanded = false

    init(store: StudyStore, initialDeckID: UUID? = nil) {
        self.store = store
        _rootID = State(initialValue: initialDeckID ?? store.decks.first?.id)
    }

    private struct PreviewKey: Equatable {
        let rootID: UUID?
        let revision: Int
        let attempt: Int
    }
    private var key: PreviewKey { PreviewKey(rootID: rootID, revision: store.dataRevision, attempt: attempt) }
    private var current: DeckExportPreview? {
        preview?.package.rootID == rootID && previewRevision == store.dataRevision ? preview : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DeckSelectionField("対象デッキ", decks: store.decks, selection: $rootID, includesDescendants: true)
                        .accessibilityIdentifier("exchangeDeckPicker")
                    if let deck = store.decks.first(where: { $0.id == rootID }), deck.name != deck.shortName {
                        Text(deck.name).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let current {
                        let package = current.package
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(package.decks.count)デッキ・\(package.notes.count)ノート・生成カード\(current.cardCount)枚")
                            Text("画像・音声 \(package.media.count)件").foregroundStyle(.secondary)
                        }.font(.subheadline).accessibilityIdentifier("deckExportCounts")
                    } else if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                        Button("再読み込み") { attempt += 1 }
                    } else if rootID != nil {
                        ProgressView("対象を確認中")
                    }
                } footer: {
                    Text("子デッキを含む教材を .studydeck で書き出します。履歴も移行する場合は、設定から完全バックアップ（.studybackup）を作成してください。")
                }
                if let current {
                    Section {
                        DisclosureGroup("共有内容を確認", isExpanded: $expanded) {
                            previewRows(current)
                        }.accessibilityIdentifier("previewDeckExport")
                    }
                    Button("「ファイル」に直接保存", systemImage: "folder") { start(saveToFiles: true) }
                        .accessibilityIdentifier("saveDeckToFiles")
                }
            }
            .navigationTitle("デッキを書き出す")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                BottomActionArea {
                    Button { start(saveToFiles: false) } label: {
                        Label("ファイルを書き出す", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryActionStyle())
                    .disabled(current == nil || request != nil)
                    .accessibilityIdentifier("exportDeckFile")
                }
            }
            .task(id: key) {
                let wanted = key
                failure = nil; preview = nil; page = 0; expanded = false
                guard let rootID else { return }
                do {
                    let value = try await DeckExchange.preview(repository: store.repository, rootID: rootID)
                    guard !Task.isCancelled, key == wanted else { return }
                    preview = value
                    previewRevision = wanted.revision
                } catch {
                    guard !Task.isCancelled, key == wanted else { return }
                    failure = error.localizedDescription
                }
            }
        }
        .modifier(DeckExportPresentation(store: store, request: $request))
    }

    private func start(saveToFiles: Bool) {
        guard let rootID, request == nil, current != nil else { return }
        request = DeckExportRequest(rootID: rootID, store: store, saveToFiles: saveToFiles)
    }

    @ViewBuilder private func previewRows(_ preview: DeckExportPreview) -> some View {
        Text("ノート・タグ・画像・音声を含みます。回答履歴、FSRS状態、個人設定、下書き、別のデッキは含みません。")
            .font(.footnote).foregroundStyle(.secondary)
        ForEach(preview.paths.indices, id: \.self) { index in
            Text(preview.paths[index]).font(.subheadline)
        }
        let notes = preview.package.notes
        ForEach(Array(notes.dropFirst(page * 100).prefix(100)), id: \.id) { note in
            VStack(alignment: .leading, spacing: 3) {
                Text(note.content.question).lineLimit(3)
                Text(note.content.answer).lineLimit(3).foregroundStyle(.secondary)
                Text("\(note.kind.title)・\(note.tags.joined(separator: ", "))").font(.caption)
            }
        }
        if notes.count > 100 {
            HStack {
                Button("前へ") { page -= 1 }.disabled(page == 0)
                Spacer()
                Text("\(page + 1)ページ")
                Spacer()
                Button("次へ") { page += 1 }.disabled((page + 1) * 100 >= notes.count)
            }.buttonStyle(.borderless)
        }
    }
}

struct DeckPackagePreviewView: View {
    @Bindable var store: StudyStore
    @State private var destinationMode = 0
    @State private var destinationID: UUID?
    @State private var selected: ValidatedDeckPackage?
    @State private var preview: DeckImportPreview?
    @State private var skipDuplicates = true
    @State private var updates: [UUID: DeckNoteUpdateConsent] = [:]
    @State private var expandedUpdates = Set<UUID>()
    @State private var ankiPreview: AnkiImportPreview?
    @State private var skippedPage = 0
    @State private var warningPage = 0
    @State private var confirmation = false
    @State private var working = false
    @State private var operationPhase: ImportOperationPhase?
    @State private var operation: Task<Void, Never>?
    @State private var failure: String?
    @State private var completion: DeckExchangeCompletion?
    @State private var showingCompletion = false
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    let chooseFile: (() -> Void)?
    let continueImport: (() -> Void)?
    let busyChanged: (Bool) -> Void

    init(store: StudyStore, package: ValidatedDeckPackage, anki: AnkiImportPreview? = nil,
         initialDeckID: UUID? = nil, chooseFile: (() -> Void)? = nil,
         continueImport: (() -> Void)? = nil, busyChanged: @escaping (Bool) -> Void = { _ in }) {
        self.store = store
        _selected = State(initialValue: package)
        _ankiPreview = State(initialValue: anki)
        _destinationID = State(initialValue: initialDeckID ?? store.decks.first?.id)
        _destinationMode = State(initialValue: initialDeckID == nil ? 0 : 1)
        self.chooseFile = chooseFile; self.continueImport = continueImport; self.busyChanged = busyChanged
    }

    var body: some View {
        Form {
            if let chooseFile {
                Section { ImportFileSelectionButton(action: chooseFile) }
            }
            if let ankiPreview {
                Section("Ankiの移行結果") {
                    DisclosureGroup("対応形式と変更点") {
                        Text("最新.apkg（anki21b・schema 18）と旧形式（anki2/anki21・schema 11）に対応します。")
                        Text("基本・逆方向・穴埋め、安全なフィールド参照の多フィールドテンプレートに対応。画像は問題面にJPEG/PNG1枚、音声は各面1本です。")
                        Text("任意HTML/JS・画像遮蔽・動画・LaTeX・複数メディア等は未対応です。AnkiのFSRS・復習予定・回答履歴は引き継ぎません。")
                    }.font(.footnote)
                    LabeledContent("元ノート", value: "\(ankiPreview.sourceNotes)")
                    LabeledContent("元カード", value: "\(ankiPreview.sourceCards)")
                    LabeledContent("未対応ノート", value: "\(ankiPreview.skipped.count)").accessibilityIdentifier("ankiSkippedCount")
                    Text("学習済みカード\(ankiPreview.scheduledCards)件・回答履歴\(ankiPreview.reviewLogs)件は取り込みません。すべて新規学習として開始します。文字装飾やテンプレートの配置も移行しません。")
                        .font(.footnote).accessibilityIdentifier("ankiHistoryPolicy")
                    if !ankiPreview.warnings.isEmpty {
                        LabeledContent("本文のみ移行・フィールド省略の警告", value: "\(ankiPreview.warnings.count)")
                        Text("欠落音声は追加しません。以下の変更を確認してから取り込んでください。").font(.footnote)
                        ForEach(Array(ankiPreview.warnings.dropFirst(warningPage * 100).prefix(100))) { item in
                            Text("ノート\(item.id)：\(item.reason)").font(.footnote)
                        }
                        if ankiPreview.warnings.count > 100 {
                            HStack {
                                Button("警告の前へ") { warningPage -= 1 }.disabled(warningPage == 0)
                                Button("警告の次へ") { warningPage += 1 }.disabled((warningPage + 1) * 100 >= ankiPreview.warnings.count)
                            }
                        }
                    }
                    ForEach(Array(ankiPreview.skipped.dropFirst(skippedPage * 100).prefix(100))) { item in
                        Text("ノート\(item.id)：\(item.reason)").font(.footnote)
                    }
                    if ankiPreview.skipped.count > 100 {
                        HStack {
                            Button("未対応の前へ") { skippedPage -= 1 }.disabled(skippedPage == 0)
                            Button("未対応の次へ") { skippedPage += 1 }.disabled((skippedPage + 1) * 100 >= ankiPreview.skipped.count)
                        }
                    }
                }
            }
            if let selected {
                Section("取込プレビュー") {
                    LabeledContent("デッキ", value: "\(selected.package.decks.count)")
                    LabeledContent("ノート", value: "\(selected.package.notes.count)")
                    LabeledContent("生成カード", value: "\(selected.cardCount)")
                    LabeledContent("画像・音声", value: "\(selected.package.media.count)")
                    ForEach(selected.package.decks, id: \.id) { deck in
                        Text(deckPath(deck.id, in: selected.package)).font(.footnote)
                    }
                    if let preview {
                        Picker("取込方法", selection: $destinationMode) {
                            Text("新規デッキとして追加").tag(0)
                            Text("既存デッキの下へ追加").tag(1)
                            Text("選択した既存デッキに統合").tag(2)
                        }.disabled(working).accessibilityIdentifier("deckImportMode")
                        if destinationMode != 0 {
                            DeckSelectionField("取込先", decks: store.decks, selection: $destinationID)
                                .disabled(working).accessibilityIdentifier("deckImportDestination")
                        }
                        LabeledContent("取込先", value: preview.destinationName)
                        LabeledContent("追加デッキ", value: "\(preview.mappings.filter { !$0.reused }.count)")
                        LabeledContent("再利用デッキ", value: "\(preview.mappings.filter(\.reused).count)")
                        DisclosureGroup("階層の変更を確認") {
                            ForEach(preview.mappings) { mapping in
                                Text("\(mapping.sourcePath) → \(mapping.destinationPath)（\(mapping.reused ? "再利用" : "追加")）")
                                    .font(.footnote)
                            }
                        }
                        LabeledContent("追加ノート", value: "\(selected.package.notes.filter { updates[$0.id] == nil && (!skipDuplicates || !preview.duplicates.contains($0.id)) }.count)")
                        LabeledContent("追加カード", value: "\(selected.package.notes.filter { updates[$0.id] == nil && (!skipDuplicates || !preview.duplicates.contains($0.id)) }.reduce(0) { $0 + ((try? CardGeneration.variants(kind: $1.kind, content: $1.content).count) ?? 0) })")
                        LabeledContent("更新ノート", value: "\(updates.count)（リセット \(updates.values.filter { $0 == .resetSchedule }.count)）")
                        LabeledContent("スキップノート", value: "\(skipDuplicates ? preview.duplicates.filter { updates[$0] == nil }.count : 0)")
                        LabeledContent("重複ノート", value: "\(preview.duplicates.count)")
                        Toggle("重複をスキップ", isOn: $skipDuplicates).accessibilityIdentifier("skipDeckDuplicates")
                        Text("本文・形式・画像/音声の内容が同じノートを重複として扱います。タグや回答方法の違いは重複判定に含みません。更新はUUIDが一致し、統合先・カード構成を確認できるノートだけ選択できます。")
                            .font(.footnote)

                    }
                    Button("プレビューを閉じる") { continueImport?() }.disabled(working).accessibilityIdentifier("cancelDeckPreview")
                }
                Section("内容（\(page + 1)ページ）") {
                    ForEach(Array(selected.package.notes.dropFirst(page * 100).prefix(100)), id: \.id) { note in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.content.question).lineLimit(3)
                            Text(note.content.answer).lineLimit(3).foregroundStyle(.secondary)
                            Text("\(note.kind.rawValue)・\(note.tags.joined(separator: ", "))").font(.caption)
                            if preview?.duplicates.contains(note.id) == true { Text("重複・更新候補").font(.caption) }
                        }
                        if let candidate = preview?.updates.first(where: { $0.id == note.id }) {
                            noteUpdateReview(candidate)
                        } else if let reason = preview?.updateBlocked[note.id] {
                            Text(reason).font(.footnote).foregroundStyle(.orange)
                        } else if ankiPreview == nil {
                            Text("安全な更新候補なし（UUID・取込先・カード構成の一致、変更ありの場合のみ更新可）").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Button("前へ") { page -= 1 }.disabled(page == 0)
                        Button("次へ") { page += 1 }.disabled((page + 1) * 100 >= selected.package.notes.count)
                    }
                }
            }
        }
        .disabled(working)
        .navigationBarBackButtonHidden(working)
        .interactiveDismissDisabled(working)
        .overlay {
            if let operationPhase {
                ImportProcessingOverlay(phase: operationPhase, cancel: operationPhase.canCancel ? { operation?.cancel() } : nil)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selected, let preview, !showingCompletion {
                ImportConfirmationButton(identifier: "confirmDeckImport", disabled: working ||
                    !selected.package.notes.contains { updates[$0.id] != nil || !skipDuplicates || !preview.duplicates.contains($0.id) }) {
                    confirmation = true
                }
            }
        }
        .navigationTitle("インポート")
        .onChange(of: working) { _, value in busyChanged(value) }
        .onAppear { if destinationID == nil { destinationID = store.decks.first?.id }; refreshImportPreview() }
        .onChange(of: destinationMode) { _, _ in refreshImportPreview() }
        .onChange(of: destinationID) { _, _ in refreshImportPreview() }
        .onDisappear { operation?.cancel() }
        .sheet(isPresented: $showingCompletion, onDismiss: { completion = nil }) {
            if let completion {
                NavigationStack {
                    DeckExchangeCompletionView(store: store, completion: completion,
                        retry: { showingCompletion = false; self.completion = nil },
                        continueImport: { showingCompletion = false; continueImport?() },
                        close: { showingCompletion = false; clearPreview(); dismiss() })
                }
            }
        }
        .confirmationDialog("追加・更新を確定しますか？", isPresented: $confirmation, titleVisibility: .visible) {
            Button("取り込む") {
                guard !working, completion == nil, let selected else { return }
                run(phase: .restorePoint) {
                    try Task.checkCancellation()
                    try await store.createRestorePoint("デッキ・APKGの取り込み")
                    try Task.checkCancellation()
                    operationPhase = .saving
                    await ImportOperationPhase.allowDisplay()
                    var receipt = try store.repository.importDeckPackageReceipt(selected, skipDuplicates: skipDuplicates, now: store.clock(), destination: importDestination, expectedPreview: preview, updates: updates)
                    receipt.skipped = ankiPreview?.skipped ?? []
                    receipt.warnings = ankiPreview?.warnings ?? []
                    var warning: String?
                    if receipt.createdNotes + receipt.updatedNotes > 0 {
                        operationPhase = .refreshing
                        await ImportOperationPhase.allowDisplay()
                        do { try store.reload() }
                        catch { warning = "保存は完了しましたが、表示を更新できません。再取り込みせず、アプリを開き直してください。\n" + error.localizedDescription }
                        clearPreview()
                    }
                    completion = .imported(receipt, reloadWarning: warning); showingCompletion = true
                    if receipt.outcome == .complete { store.haptics.play(.importCompleted, mode: store.settings.hapticsMode) }
                }
            }.accessibilityIdentifier("commitDeckImport")
        } message: { Text("\(preview?.destinationName ?? "")へ取り込みます。更新 \(updates.count)ノート、未学習リセット \(updates.values.filter { $0 == .resetSchedule }.count)ノート。リセット対象のFSRS・復習予定を初期化します。過去の回答履歴とUUIDは保持します。確定時に再検証します。\(ankiPreview == nil ? "" : " Ankiの履歴は移行せず、未対応ノートを除外し、装飾はプレーンテキストになります。")") }
        .alert("デッキファイルを処理できません", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("閉じる", role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
    }
    private var importDestination: DeckImportDestination {
        guard let destinationID else { return .newRoot }
        switch destinationMode {
        case 1: return .childOf(destinationID)
        case 2: return .mergeInto(destinationID)
        default: return .newRoot
        }
    }
    private func refreshImportPreview() {
        guard let selected else { return }
        updates = [:] // Consent applies only to the reviewed destination and snapshot.
        expandedUpdates = []
        do { preview = try store.repository.previewDeckImport(selected, destination: importDestination) }
        catch { preview = nil; failure = error.localizedDescription }
    }
    private func noteUpdateReview(_ candidate: DeckNoteUpdate) -> some View {
        DisclosureGroup("更新差分を確認", isExpanded: Binding(
            get: { expandedUpdates.contains(candidate.id) },
            set: { expanded in
                if expanded { expandedUpdates.insert(candidate.id) }
                else { expandedUpdates.remove(candidate.id) }
            })) {
            VStack(alignment: .leading, spacing: 12) {
                Text("既存ノートUUID：\(candidate.id.uuidString)").font(.caption).textSelection(.enabled)
                Text("カード \(candidate.cards.count) → \(candidate.cards.count)枚。生成・削除なし。出題の対応とカードIDを維持。")
                    .font(.footnote)
                Text("変更なし：" + ["問題", "解答", "ヒント", "タグ", "画像", "問題音声", "解答音声"].filter { name in !candidate.changes.contains { $0.id == name } }.joined(separator: "、"))
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(candidate.changes) { change in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(change.id).font(.subheadline.bold())
                        Text("変更前：" + change.before).foregroundStyle(.secondary)
                        Text("変更後：" + change.after)
                        if change.id == "画像" { imageDifference(candidate) }
                    }.font(.footnote).textSelection(.enabled)
                }
                Text(candidate.requiresReset ?
                     "出題・解答に影響する変更です。更新には未学習リセットの同意が必要です。学習状態と復習予定を初期化し、過去の回答履歴・カードID・停止状態は保持します。" :
                     "出題・解答とカード構成は同一です。学習状態・復習予定・回答履歴・カードID・停止状態を保持して更新します。")
                    .font(.footnote).foregroundStyle(candidate.requiresReset ? .orange : .secondary)
                Toggle(candidate.requiresReset ? "未学習リセットに同意して更新" : "学習履歴を保持して更新", isOn: Binding(
                    get: { updates[candidate.id] != nil },
                    set: { consent in
                        if consent { updates[candidate.id] = candidate.requiresReset ? .resetSchedule : .preserveHistory }
                        else { updates.removeValue(forKey: candidate.id) }
                    }))
                    .toggleStyle(.switch)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("deckUpdateConsent-" + candidate.id.uuidString)
                Text("選択しない場合は重複方針に従ってスキップ／別ノート追加します。取り込み前に復元ポイントを保存します。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
        }.buttonStyle(.borderless)
    }

    private func imageDifference(_ candidate: DeckNoteUpdate) -> some View {
        let oldImage = candidate.beforeContent.imageID.flatMap { try? store.repository.assetURL(id: $0) }
            .flatMap { UIImage(contentsOfFile: $0.path) }
        let newImage = candidate.incoming.content.imageID.flatMap { selected?.bytes[$0] }
            .flatMap { UIImage(data: $0) }
        return HStack(alignment: .top) {
            imageDifferenceSide("変更前", image: oldImage)
            imageDifferenceSide("変更後", image: newImage)
        }
    }
    private func imageDifferenceSide(_ label: String, image: UIImage?) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 120)
                    .accessibilityLabel(label + "の画像")
            } else { Text("画像なし").foregroundStyle(.secondary).frame(maxWidth: .infinity) }
        }
    }

    private func run(phase: ImportOperationPhase, _ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true; operationPhase = phase; completion = nil
        operation = Task { @MainActor in
            defer { working = false; operationPhase = nil }
            do { await ImportOperationPhase.allowDisplay(); try await action() } catch is CancellationError {} catch { refreshImportPreview(); failure = error.localizedDescription }
        }
    }
    private func clearPreview() { updates = [:]; expandedUpdates = []; ankiPreview = nil; skippedPage = 0; warningPage = 0; selected = nil; preview = nil; completion = nil; page = 0 }
    private func deckPath(_ id: UUID, in package: DeckPackage) -> String {
        var cursor: UUID? = id, names: [String] = []
        let byID = Dictionary(uniqueKeysWithValues: package.decks.map { ($0.id, $0) })
        while let id = cursor, let deck = byID[id] { names.append(deck.name); cursor = deck.parentID }
        return names.reversed().joined(separator: " / ")
    }
}

enum DeckExchangeCompletion {
    case imported(DeckImportReceipt, reloadWarning: String?)
    case exported(name: String, url: URL)

    var title: String {
        switch self {
        case .imported(let receipt, _): return receipt.title
        case .exported: return "デッキファイルを書き出しました"
        }
    }
    var isSuccess: Bool {
        switch self {
        case .imported(let receipt, _): return receipt.outcome == .complete
        case .exported: return true
        }
    }
    var isExported: Bool {
        if case .exported = self { return true }; return false
    }
    var canRetry: Bool {
        if case .imported(let receipt, _) = self { return receipt.outcome == .empty }
        return false
    }
}

private struct DeckExchangeCompletionView: View {
    @Bindable var store: StudyStore
    let completion: DeckExchangeCompletion
    let retry: () -> Void
    let continueImport: () -> Void
    let close: () -> Void
    @State private var announced = false
    @State private var skippedPage = 0
    @State private var warningPage = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                ImportCompletionHeader(title: completion.title, complete: completion.isSuccess)
                switch completion {
                case .imported(let receipt, let warning):
                    Text(receipt.summary).accessibilityIdentifier("deckExchangeResult")
                    if let name = receipt.destinationName { Text("保存先：" + name) }
                    if receipt.outcome == .empty {
                        Text("保存したノートはありません。重複・未対応の理由を確認してください。プレビューを保持しているので再試行できます。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("追加カードは未学習で開始します。更新は選択した履歴方針を適用しました。過去の回答履歴・UUIDと対象外の復習状態は保持されています。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let warning { Text(warning).foregroundStyle(.orange).accessibilityIdentifier("deckImportCommittedWarning") }
                    if !receipt.skipped.isEmpty {
                        reasons("未対応ノートの理由", items: receipt.skipped, page: $skippedPage)
                    }
                    if !receipt.warnings.isEmpty {
                        reasons("本文・メディア変更の理由", items: receipt.warnings, page: $warningPage)
                    }
                case .exported(let name, _):
                    Text(name).accessibilityIdentifier("deckExchangeResult")
                    Text("Filesへの保存が完了しました。相手への共有はまだ行っていません。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomActionArea {
                switch completion {
                case .imported(let receipt, let warning):
                    if completion.canRetry {
                        Button("プレビューに戻って再試行", action: retry).buttonStyle(PrimaryActionStyle())
                            .accessibilityIdentifier("retryDeckImport")
                    } else if let deckID = receipt.rootDeckID, warning == nil {
                        NavigationLink {
                            ShortcutDeckContentsView(store: store, deckID: deckID)
                        } label: { Text("取り込んだデッキを見る").frame(maxWidth: .infinity) }
                        .buttonStyle(PrimaryActionStyle())
                        .accessibilityIdentifier("viewImportedDeck")
                    }
                case .exported(_, let url):
                    ShareLink(item: url) { Label("共有する", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                        .buttonStyle(PrimaryActionStyle()).accessibilityIdentifier("shareExportedDeck")
                }
                HStack {
                    Button(completion.isExported ? "書き出し画面に戻る" : "続けて取り込む", action: continueImport)
                        .buttonStyle(SecondaryActionStyle()).accessibilityIdentifier("continueDeckImport")
                    Button("閉じる", action: close).buttonStyle(SecondaryActionStyle())
                        .accessibilityIdentifier("closeDeckCompletion")
                }
            }
        }
        .onAppear {
            guard !announced else { return }
            announced = true
            let summary: String
            switch completion {
            case .imported(let receipt, _): summary = receipt.summary
            case .exported(let name, _): summary = name + "。共有はまだ行っていません。"
            }
            UIAccessibility.post(notification: .announcement, argument: completion.title + "。" + summary)
        }
    }
    private func reasons(_ title: String, items: [AnkiSkippedNote], page: Binding<Int>) -> some View {
        DisclosureGroup("\(title)（\(items.count)件）") {
            ForEach(Array(items.dropFirst(page.wrappedValue * 100).prefix(100))) { item in
                Text("ノート\(item.id)：\(item.reason)").font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if items.count > 100 {
                HStack {
                    Button("前へ") { page.wrappedValue -= 1 }.disabled(page.wrappedValue == 0)
                    Button("次へ") { page.wrappedValue += 1 }.disabled((page.wrappedValue + 1) * 100 >= items.count)
                }
            }
        }
    }
}
