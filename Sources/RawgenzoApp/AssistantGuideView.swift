import SwiftUI
import AppKit
import RAWCore

/// 「ヘルプ › AI アシスタントに尋ねる…」: Rawgenzo には通読するマニュアルが無い。
/// 利用者の AI アシスタントに渡す文面(このビルドのバージョンと、入口 `ASSISTANTS.md` の URL)を出し、コピーさせる。
struct AssistantGuideView: View {
    @State private var copied = false

    /// 起動中にバージョンと署名は変わらないので、1 回だけ作る
    private static let prompt = AssistantGuide.prompt(
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        released: AppUpdate.runningIsDeveloperID())

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rawgenzo には、通読するマニュアルがありません。お使いの AI アシスタントに次の文面を渡し、最後の行にしたいことを書き足してください。AI が、このバージョンの資料を読んで答えます。")
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.prompt)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("Web のページを読める AI アシスタントで使ってください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if copied {
                    Text("コピーしました")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(Self.prompt, forType: .string)
                } label: {
                    Label("文面をコピー", systemImage: "doc.on.doc")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        // 閉じたときに消すのではなく、時間で消す。Window を閉じても onDisappear は呼ばれず、
        // 開き直すと「コピーしました」が残っていた(2026-12-16、オーナーが確認)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }
    }
}

/// ヘルプメニューの項目
struct AssistantGuideMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("AI アシスタントに尋ねる…") {
            openWindow(id: AssistantGuideView.windowID)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

extension AssistantGuideView {
    static let windowID = "assistant-guide"
}
