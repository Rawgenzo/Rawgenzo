import AppKit

/// 調整をサイドカーに保存できなかったとき、保存せずに進めるかを聞く。
/// 写真の切り替え・フォルダの切り替え・終了で共通に使う
enum SaveFailureAlert {
    /// 「保存せずに<action>」を選んだら true
    @MainActor static func confirmDiscard(reason: String?, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "調整を保存できませんでした"
        alert.informativeText = (reason.map { "\($0)\n\n" } ?? "") + "このまま\(action)と、保存していない調整は消えます。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "キャンセル")
        alert.addButton(withTitle: "保存せずに\(action)")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
