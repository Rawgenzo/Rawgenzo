import Foundation

/// ファイル一覧で選んでいる写真から、編集する 1 枚(プレビューと調整パネルに出す写真)を決める。
/// 一覧は複数選べる(選んだ写真は一括書き出しの対象)が、編集するのは常に 1 枚。
public enum EditingPhoto {
    /// - Parameters:
    ///   - selected: 今選んでいる写真
    ///   - current: 今編集している写真
    ///   - order: 一覧の並び
    /// - Returns: 編集する写真。何も選んでいなければ nil
    ///
    /// 1 枚だけ選んだときはその写真。複数のときは、編集中の写真が選択に残っていればそのまま
    /// (⌘クリックで足す・⇧クリックで範囲を広げる・⌘A では、編集する写真を変えない)。
    /// 編集中の写真が選択から外れたら、選んでいる写真のうち一覧で一番上のもの。
    public static func choose(selected: Set<URL>, current: URL?, order: [URL]) -> URL? {
        if selected.count <= 1 { return selected.first }
        if let current, selected.contains(current) { return current }
        return order.first(where: selected.contains)
    }
}
