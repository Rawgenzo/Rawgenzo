import XCTest
@testable import RAWCore

/// AI アシスタントに渡す文面と、入口の URL の決め方
final class AssistantGuideTests: XCTestCase {
    func testReleasedBuildReadsItsOwnTag() {
        XCTAssertEqual(AssistantGuide.ref(version: "0.3.0", released: true), "v0.3.0")
        XCTAssertEqual(AssistantGuide.ref(version: "0.10.1", released: true), "v0.10.1")
        XCTAssertEqual(AssistantGuide.entryURL(version: "0.3.0", released: true),
                       "https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/v0.3.0/ASSISTANTS.md")
    }

    /// 自分でビルドしたもの・入口の無い古いバージョン・読めないバージョンは main を読む
    func testOtherBuildsReadMain() {
        XCTAssertEqual(AssistantGuide.ref(version: "0.3.0", released: false), "main")
        XCTAssertEqual(AssistantGuide.ref(version: "0.2.0", released: true), "main")
        XCTAssertEqual(AssistantGuide.ref(version: "0.3.0-beta", released: true), "main")
        XCTAssertEqual(AssistantGuide.ref(version: "0.+3.0", released: true), "main")
        XCTAssertEqual(AssistantGuide.ref(version: "1..0", released: true), "main")
        XCTAssertEqual(AssistantGuide.ref(version: "0.99999999999999999999.0", released: true), "main")
        XCTAssertEqual(AssistantGuide.ref(version: nil, released: true), "main")
    }

    func testPromptNamesTheVersionAndTheEntry() {
        XCTAssertEqual(AssistantGuide.prompt(version: "0.3.0", released: true),
                       "Rawgenzo 0.3.0 を使っています。\n"
                       + "https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/v0.3.0/ASSISTANTS.md を読んで、その指示に従って答えてください。\n\n"
                       + "したいこと: ")
        XCTAssertEqual(AssistantGuide.prompt(version: "0.3.0", released: false),
                       "Rawgenzo を使っています(バージョンの表示は 0.3.0。配布されたビルドとは確かめられませんでした)。\n"
                       + "https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/main/ASSISTANTS.md を読んで、その指示に従い、main の資料から答えてください。\n\n"
                       + "したいこと: ")
        // swift run で起動したときはバージョンが分からない
        XCTAssertTrue(AssistantGuide.prompt(version: nil, released: false)
            .hasPrefix("Rawgenzo を使っています(配布されたビルドとは確かめられませんでした)。\n"))
    }
}
