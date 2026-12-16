import AppKit
import RAWCore
import SwiftUI

/// 「アップデートを確認…」のウインドウ。選ぶたびに一度確かめ、裏では何もしない(Kagitaba の作りを元にした)
struct UpdateView: View {
    static let windowID = "update"
    @ObservedObject var updater: UpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(20)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 状態ごとの表示を 1 つの switch に並べる(40 行を超えるが、状態と表示の対応を一目で見られるようにする)
    @ViewBuilder private var content: some View {
        switch updater.phase {
        case .idle:
            // 「ウインドウ」メニューから開いたときは、まだ確かめていない(起動時には問い合わせない)
            Text("GitHub で公開中の最新のバージョンを確かめます。")
            buttons {
                Button("閉じる", action: close)
                Button("確かめる") { updater.check() }.keyboardShortcut(.defaultAction)
            }
        case .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("GitHub で公開中のバージョンを確かめています…")
            }
            buttons { Button("閉じる", action: close) }
        case .upToDate(let version):
            header("最新のバージョンです", systemImage: "checkmark.circle.fill", color: .green)
            Text("お使いの Rawgenzo \(version) は、公開中の最新のバージョンと同じです。")
            buttons { Button("閉じる", action: close).keyboardShortcut(.defaultAction) }
        case .localNewer(let current, let latest):
            header("公開中のものより新しいバージョンです", systemImage: "hammer.circle.fill", color: .secondary)
            Text("お使いの Rawgenzo \(current) は、公開中の最新のバージョン \(latest) より新しいビルドです。")
            buttons { Button("閉じる", action: close).keyboardShortcut(.defaultAction) }
        case .failed(let reason):
            header("確かめられませんでした", systemImage: "exclamationmark.triangle.fill", color: .orange)
            Text(reason).textSelection(.enabled)
            buttons {
                Button("閉じる", action: close)
                Button("もう一度確かめる") { updater.check() }.keyboardShortcut(.defaultAction)
            }
        case .available(let release):
            found(release)
            if let reason = updater.installBlocker {
                Label(reason, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
            buttons(leading: true) {
                Button("リリースのページを開く") { NSWorkspace.shared.open(release.page) }
                Spacer()
                Button("閉じる", action: close)
                if updater.installBlocker == nil {
                    Button("ダウンロード") { updater.downloadAndStage(release) }.keyboardShortcut(.defaultAction)
                }
            }
        case .downloading(let release, let fraction):
            found(release)
            ProgressView(value: fraction) {
                Text("ダウンロードしています(\(ByteCountFormatter.string(fromByteCount: release.dmg.size, countStyle: .file)))…")
            }
            buttons { Button("中止") { updater.cancel() } }
        case .verifying(let release):
            found(release)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("署名と公証を確かめ、新しい Rawgenzo を用意しています…")
            }
            buttons { Button("中止") { updater.cancel() } }
        case .ready(let release):
            found(release)
            ReadyNotes(updater: updater)
            buttons(leading: true) {
                Button("中止") { updater.cancel() }
                Spacer()
                Button("インストールして再起動") { updater.installAndRelaunch() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func found(_ release: AppUpdate.Release) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header("新しいバージョンがあります", systemImage: "arrow.down.circle.fill", color: .accentColor)
            Text("お使いのバージョン \(updater.currentVersion) → 公開中のバージョン \(release.version.description)")
            ScrollView {
                Text(Self.notes(release.notes))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(height: 240)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func header(_ title: String, systemImage: String, color: Color) -> some View {
        Label(title, systemImage: systemImage).font(.headline).foregroundStyle(color)
    }

    /// ボタンは右に寄せる。leading のときは、content の中の Spacer より前のボタンが左に来る
    private func buttons(leading: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            if !leading { Spacer() }
            content()
        }
    }

    private func close() { NSApp.keyWindow?.performClose(nil) }

    /// リリースの説明(GitHub の Markdown)。行は保ち、見出しは太字にし、行の中の書式だけを解釈する。
    /// リンクは開けないようにする(リリースの説明は GitHub の側にあり、確かめていない)
    static func notes(_ markdown: String) -> AttributedString {
        let text = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let trimmed = line.drop { $0 == "#" }
            return trimmed.count < line.count ? "**\(trimmed.trimmingCharacters(in: .whitespaces))**" : String(line)
        }.joined(separator: "\n")
        var result = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        for run in result.runs where run.link != nil { result[run.range].link = nil }
        return result
    }
}

/// 用意ができたときの説明。待つもの(書き出し)と動いている rawdev は、2 秒ごとに見直す
/// (書き出しが終わったら、開き直さなくても押せるようにする)
private struct ReadyNotes: View {
    @ObservedObject var updater: UpdateController
    @State private var blockers: [String] = []
    @State private var rawdevCount = 0
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("SHA-256、Developer ID の署名、Apple の公証を確かめました。", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
            Text("「インストールして再起動」を押すと、調整を保存して Rawgenzo を終了してから入れ替え、新しい Rawgenzo を起動します。古い Rawgenzo はゴミ箱に移します。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !blockers.isEmpty {
                Text("入れ替える前に、次のものが終わるのを待ってください。").font(.callout)
                ForEach(blockers, id: \.self) { Text("・\($0)").font(.callout) }
            }
            if rawdevCount > 0 {
                Label("アプリに入っている rawdev が \(rawdevCount) 個動いています(MCP クライアントが起動したものなど)。入れ替えても止まらないので、入れ替えたあと MCP クライアントを開き直してください。",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = updater.notice {
                Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(.orange)
            }
        }
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private func refresh() {
        blockers = updater.blockers
        rawdevCount = updater.runningRawdevCount
    }
}

/// アプリケーションメニューの「アップデートを確認…」。選ぶたびに一度確かめる
struct CheckForUpdatesMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("アップデートを確認…") {
            UpdateController.shared.check()
            openWindow(id: UpdateView.windowID)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
