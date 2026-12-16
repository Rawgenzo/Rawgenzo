import Foundation

/// SwiftUI の更新が終わってから body を実行する。
/// ボタンの処理や onChange は SwiftUI の更新の途中で呼ばれ、そこでモーダル(NSAlert.runModal・NSOpenPanel.runModal)を開くと、
/// ダイアログが出ずに「キャンセル」が返る(ログに理由が出た)、パネルが別のアプリから戻った後にクリックもスクロールも受けなくなる、が起きた
/// (2026-12-16 の試験)。モーダルを開く処理はここを通す
@MainActor func afterViewUpdate(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { body() }
}
