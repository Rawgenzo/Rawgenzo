import Foundation

/// 利用者の AI アシスタントに渡す頼み方の文面(「ヘルプ › AI アシスタントに尋ねる…」)。
///
/// 文面は、AI アシスタント向けの入口 `ASSISTANTS.md`(ASSISTANTS.md 仕様 1.0)の URL を指す。
/// 配布したビルド(作者の Developer ID で署名したもの)で入口のあるバージョンは、そのバージョンのタグの入口を指す。
/// ほか(自分でビルドしたもの・署名を確かめられないもの・読めないバージョン)は main の入口を指す。
public enum AssistantGuide {
    static let repository = "Rawgenzo/Rawgenzo"
    /// `ASSISTANTS.md` が入った最初のタグ
    static let firstTaggedVersion = "0.3.0"

    /// 入口を読むタグ(`v<バージョン>`)か `main`
    static func ref(version: String?, released: Bool) -> String {
        guard released, let version, let parsed = numbers(version),
              let first = numbers(firstTaggedVersion), !parsed.lexicographicallyPrecedes(first) else { return "main" }
        return "v\(version)"
    }

    static func entryURL(version: String?, released: Bool) -> String {
        "https://raw.githubusercontent.com/\(repository)/\(ref(version: version, released: released))/ASSISTANTS.md"
    }

    /// AI アシスタントに渡す文面。最後の行に、利用者がしたいことを書き足す
    public static func prompt(version: String?, released: Bool) -> String {
        let url = entryURL(version: version, released: released)
        guard ref(version: version, released: released) == "main" else {
            return "Rawgenzo \(version ?? "") を使っています。\n\(url) を読んで、その指示に従って答えてください。\n\nしたいこと: "
        }
        // main を読ませるビルドは、表示のバージョンのタグより新しいことがある。そう書かないと、
        // AI がそのタグを読みに行き、後で入った機能を見落とす
        let shown = version.map { "バージョンの表示は \($0)。" } ?? ""
        return "Rawgenzo を使っています(\(shown)配布されたビルドとは確かめられませんでした)。\n"
            + "\(url) を読んで、その指示に従い、main の資料から答えてください。\n\nしたいこと: "
    }

    /// "0.3.0" → [0, 3, 0]。数字とドットでないもの("0.+3"、"0.3.0-beta" など)は nil
    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }) else { return nil }
        let values = parts.compactMap { Int($0) }
        // Int に収まらない桁は compactMap で落ちるので、数が減ったら読めないものとして扱う
        return values.count == parts.count ? values : nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
