import SwiftUI
import AppKit
import RAWCore

@main
struct RawgenzoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // 設定を先に読み込んでから編集モデルを作る(前回のフォルダを開き直すため)
    @StateObject private var prefs = AppConfigStore.shared
    @StateObject private var model = EditorModel()

    var body: some Scene {
        WindowGroup("Rawgenzo") {
            ContentView()
                .environmentObject(model)
                .environmentObject(prefs)
                .environmentObject(model.batchExport)
                .frame(minWidth: 1100, minHeight: 700)
                // 入れ替えを待たせる条件(書き出し)と、終了前の保存に使う
                .onAppear {
                    UpdateController.shared.model = model
                    appDelegate.model = model
                }
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Rawgenzo について") { AboutPanel.show() }
                CheckForUpdatesMenuItem()
            }
            // 「Rawgenzo ヘルプ」(押してもヘルプが無いと出るだけ)の代わりに、AI アシスタントへの頼み方を出す
            CommandGroup(replacing: .help) {
                AssistantGuideMenuItem()
            }
            CommandGroup(replacing: .newItem) {
                Button("フォルダを開く…") { model.chooseFolder() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .sidebar) {
                Toggle("サムネイルを表示", isOn: $prefs.config.thumbnails.show)
                    .keyboardShortcut("t", modifiers: [.command, .option])
                Menu("構図ガイド") {
                    GuideMenuItems(display: $prefs.config.guides, withShortcuts: true)
                }
                Toggle("フォーカス位置を表示", isOn: $prefs.config.showsFocusPoint)
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Divider()
                Button("ウインドウに合わせる") { model.zoomToFit() }
                    .keyboardShortcut("9")
                    .disabled(!model.canZoom)
                Button("実際のサイズ") { model.zoomToActualSize() }
                    .keyboardShortcut("0")
                    .disabled(!model.canZoom)
                Button("拡大") { model.zoomIn() }
                    .keyboardShortcut("+")
                    .disabled(!model.canZoom)
                Button("縮小") { model.zoomOut() }
                    .keyboardShortcut("-")
                    .disabled(!model.canZoom)
            }
            CommandGroup(after: .saveItem) {
                Button(prefs.config.export.showDialog ? "書き出し…" : "書き出し") { model.exportCurrent() }
                    .keyboardShortcut("e")
                    .disabled(model.photo == nil)
                Button("保存先を選んで書き出し…") { model.exportCurrent(forceDialog: true) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.photo == nil)
                BatchExportMenuItem(model: model, batch: model.batchExport)
            }
        }

        Window("AI アシスタントに尋ねる", id: AssistantGuideView.windowID) {
            AssistantGuideView()
        }
        .windowResizability(.contentSize)

        // 「アップデートを確認…」: メニューから開いたときだけ
        Window("アップデート", id: UpdateView.windowID) {
            UpdateView(updater: UpdateController.shared)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(prefs)
        }
    }
}

/// `swift run` で起動したときにもDockに出て前面に来るようにする
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 終了する前に、保存待ちの調整を書き出すため
    weak var model: EditorModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // .app に同梱した rawdev を、AI のセッション用の ~/.Rawgenzo/.mcp.json に登録する(開発用の swift run では作らない)
        if Bundle.main.bundleURL.pathExtension == "app", let exe = Bundle.main.executableURL {
            try? MCPConfigFile.ensure(rawdev: exe.deletingLastPathComponent().appendingPathComponent("rawdev"))
        }
        UpdateController.shared.removeLeftovers()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 終了が決まったところで、アップデートなら入れ替える。入れ替えられなければ終了を取りやめる(理由はウインドウに出す)。
        // 入れ替えるときは、その中で調整を保存してある
        guard UpdateController.shared.swapForInstall() else { return .terminateCancel }
        // 保存待ち(最後に動かしてから 0.6 秒)の調整を書き出す。以前は書き出さずに終了し、最後の調整が消えていた
        guard let model, !model.flushSave() else { return .terminateNow }
        return Self.confirmQuitWithoutSaving(model.errorMessage) ? .terminateNow : .terminateCancel
    }

    /// 調整を保存できなかったとき、保存せずに終了するかを聞く
    private static func confirmQuitWithoutSaving(_ reason: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = "調整を保存できませんでした"
        alert.informativeText = (reason.map { "\($0)\n\n" } ?? "") + "このまま終了すると、保存していない調整は消えます。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "キャンセル")
        alert.addButton(withTitle: "保存せずに終了")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 保存待ちの設定を確実に書き出す
        AppConfigStore.shared.saveNow()
        UpdateController.shared.finishAtQuit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
