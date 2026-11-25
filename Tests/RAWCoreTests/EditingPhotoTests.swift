import XCTest
@testable import RAWCore

/// 一覧の選び方と、編集する写真の移り変わり
final class EditingPhotoTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/p/A.ARW"), b = URL(fileURLWithPath: "/p/B.ARW")
    private let c = URL(fileURLWithPath: "/p/C.ARW"), d = URL(fileURLWithPath: "/p/D.ARW")
    private var order: [URL] { [a, b, c, d] }

    private func choose(_ selected: [URL], current: URL?) -> URL? {
        EditingPhoto.choose(selected: Set(selected), current: current, order: order)
    }

    func testPlainClickOpensThatPhoto() {
        XCTAssertEqual(choose([c], current: a), c)
        XCTAssertEqual(choose([c], current: nil), c)   // フォルダを開いた直後
    }

    func testAddingToTheSelectionKeepsTheEditedPhoto() {
        XCTAssertEqual(choose([a, c], current: a), a)          // ⌘クリックで足す
        XCTAssertEqual(choose([b, c, d], current: b), b)       // ⇧クリックで範囲を広げる
        XCTAssertEqual(choose([a, b, c, d], current: c), c)    // ⌘A
    }

    func testDeselectingTheEditedPhotoOpensTheTopmostSelected() {
        XCTAssertEqual(choose([d, b], current: a), b)          // ⌘クリックで編集中の写真を外す
    }

    func testNothingSelectedClosesThePhoto() {
        XCTAssertNil(choose([], current: a))
    }
}
