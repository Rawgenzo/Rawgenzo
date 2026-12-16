import SwiftUI
import AppKit
import RAWCore

/// 一覧で選んだ写真をまとめて書き出す。
///
/// 1 枚ずつプレビューと同じ直列のキュー(renderQueue)に載せ、書き終えてから次の 1 枚を載せる。
/// 全部を一度に載せると、その間プレビューの描画が待たされるため。メモリに載るのも 1 枚分だけになる。
@MainActor
final class BatchExportController: ObservableObject {
    /// 書き出し中の進み具合(書き出していないときは nil)
    @Published private(set) var batch: BatchExport?
    /// 終わったときの知らせ(プレビュー下部)
    @Published private(set) var result: Result?

    struct Result: Equatable {
        let written: [URL]
        let total: Int
        let failureCount: Int
        let cancelled: Bool
    }

    var isRunning: Bool { batch != nil }
    private var cancelRequested = false
    private unowned let model: EditorModel

    init(model: EditorModel) {
        self.model = model
    }

    /// 書き出しを始める。対象は一覧の並び順にする
    func start() {
        afterViewUpdate { [weak self] in self?.begin() }   // 保存先のパネルを開くことがあるので
    }

    private func begin() {
        guard !isRunning, !model.isExporting else { return }
        let urls = model.files.filter(model.selection.contains)
        guard !urls.isEmpty else { return }
        model.flushSave()   // 編集中の写真の未保存の変更を、始めた時点の設定に含める

        let prefs = AppConfigStore.shared.config.export
        if let error = prefs.template.validate() {
            model.errorMessage = "ファイル名テンプレートに誤りがあります: \(error)\n設定の「書き出し」で直してください。"
            return
        }
        guard let directory = chooseDirectory(prefs: prefs, first: urls[0], count: urls.count) else { return }

        // 始めた時点の設定を控える(途中で編集しても今回の出力には入らない)。
        // 編集中の写真は画面の値を使う(サイドカーに保存できなかったときも、見えているとおりに書き出す)
        var settings: [URL: DevelopSettings] = [:]
        for url in urls { settings[url] = model.engine.sidecars.load(for: url)?.settings }
        if let editing = model.photo?.url, urls.contains(editing) {
            settings[editing] = model.settings
        }
        let job = BatchExport.Job(engine: model.engine, prefs: prefs, directory: directory, settings: settings)

        result = nil
        cancelRequested = false
        batch = BatchExport(urls: urls, template: prefs.template, firstSequence: prefs.nextSequence)
        exportNext(job)
    }

    /// 今書き出している 1 枚を終えてから止める。書き出したファイルは残す
    func cancel() { cancelRequested = true }

    func dismissResult() { result = nil }

    /// 「毎回保存ダイアログを表示」がオンなら、書き出し先のフォルダを 1 回だけ選ばせる。オフなら設定の保存先
    private func chooseDirectory(prefs: ExportPreferences, first: URL, count: Int) -> (@Sendable (URL) -> URL)? {
        guard prefs.showDialog else { return { prefs.directory(for: $0) } }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "書き出す"
        panel.message = "\(count) 枚の写真を書き出すフォルダを選んでください"
        // まだ無いサブフォルダは作らず、一番近い既存のフォルダを開く
        var dir = prefs.directory(for: first)
        while !FileManager.default.fileExists(atPath: dir.path), dir.pathComponents.count > 1 {
            dir = dir.deletingLastPathComponent()
        }
        panel.directoryURL = dir
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        return { _ in chosen }
    }

    private func exportNext(_ job: BatchExport.Job) {
        guard let batch else { return }
        guard !cancelRequested, let url = batch.next else { return finish() }
        let sequence = batch.sequence
        let reserved = batch.reserved
        model.enqueueRender { [weak self] in
            let outcome = Swift.Result { try job.export(url, sequence: sequence, reserved: reserved) }
            Task { @MainActor [weak self] in self?.finished(outcome, job) }
        }
    }

    private func finished(_ outcome: Swift.Result<URL, Error>, _ job: BatchExport.Job) {
        guard var batch else { return }
        switch outcome {
        case .success(let out):
            batch.succeeded(writing: out)
            // 連番と保存先を記憶(config.json に保存される)。連番は書き出せたときだけ進める
            let store = AppConfigStore.shared
            if batch.usesSequence { store.config.export.nextSequence = batch.sequence }
            store.config.export.lastDirectory = out.deletingLastPathComponent().path
        case .failure(let error):
            batch.failed(error)
        }
        self.batch = batch
        exportNext(job)
    }

    private func finish() {
        guard let batch else { return }
        result = Result(written: batch.written, total: batch.urls.count,
                        failureCount: batch.failures.count, cancelled: !batch.isFinished)
        self.batch = nil
        if !batch.failures.isEmpty {
            let lines = batch.failures.prefix(10).map { "・\($0.url.lastPathComponent): \($0.message)" }
            let more = batch.failures.count > 10 ? "\nほか \(batch.failures.count - 10) 枚" : ""
            model.errorMessage = "\(batch.failures.count) 枚を書き出せませんでした。\n" + lines.joined(separator: "\n") + more
        }
    }
}

/// メニューバーの「選択した写真を書き出す」(ショートカットはメニューバー側だけに付ける)
struct BatchExportMenuItem: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var batch: BatchExportController

    var body: some View {
        Button(model.selection.count >= 2 ? "選択した \(model.selection.count) 枚を書き出す…" : "選択した写真を書き出す…") {
            batch.start()
        }
        .keyboardShortcut("e", modifiers: [.command, .option])
        .disabled(model.selection.count < 2 || batch.isRunning || model.isExporting)
    }
}

/// 一括書き出しの進み具合と、終わったときの知らせ(プレビュー下部)
struct BatchExportNotice: View {
    @EnvironmentObject private var batch: BatchExportController

    var body: some View {
        Group {
            if let progress = batch.batch {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("書き出し中 \(progress.index + 1)/\(progress.urls.count) 枚")
                        .monospacedDigit()
                    if let url = progress.next {
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    Button("中止") { batch.cancel() }
                }
                .modifier(NoticeStyle())
            } else if let result = batch.result {
                HStack(spacing: 10) {
                    Image(systemName: result.failureCount > 0 || result.cancelled
                          ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(result.failureCount > 0 || result.cancelled ? .orange : .green)
                    Text(summary(result))
                    if !result.written.isEmpty {
                        Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting(result.written) }
                    }
                    Button { batch.dismissResult() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("閉じる")
                }
                .modifier(NoticeStyle())
            }
        }
        .animation(.easeOut(duration: 0.2), value: batch.isRunning)
        .animation(.easeOut(duration: 0.2), value: batch.result)
    }

    private func summary(_ r: BatchExportController.Result) -> String {
        var text = "\(r.total) 枚のうち \(r.written.count) 枚を書き出しました"
        if r.failureCount > 0 { text += "(失敗 \(r.failureCount) 枚)" }
        if r.cancelled { text += "(中止)" }
        return text
    }
}
