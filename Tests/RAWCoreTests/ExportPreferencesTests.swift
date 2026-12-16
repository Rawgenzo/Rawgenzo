import XCTest
import CoreImage
@testable import RAWCore

final class ExportPreferencesTests: XCTestCase {
    func testDirectoryModes() {
        let raw = URL(fileURLWithPath: "/Photos/trip/DSC0001.ARW")
        var p = ExportPreferences()
        XCTAssertEqual(p.directory(for: raw).path, "/Photos/trip/developed")
        p.subfolder = ""
        XCTAssertEqual(p.directory(for: raw).path, "/Photos/trip")
        p.directoryMode = .fixed
        p.fixedDirectory = "/Exports"
        XCTAssertEqual(p.directory(for: raw).path, "/Exports")
        p.directoryMode = .lastUsed      // まだ前回が無ければRAWの横
        XCTAssertEqual(p.directory(for: raw).path, "/Photos/trip")
    }

    func testConflictAddsNumber() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data().write(to: dir.appendingPathComponent("a.jpg"))
        try Data().write(to: dir.appendingPathComponent("a-2.jpg"))
        let url = ExportPreferences.resolve(directory: dir, baseName: "a", fileExtension: "jpg", policy: .addNumber)
        XCTAssertEqual(url.lastPathComponent, "a-3.jpg")
        let over = ExportPreferences.resolve(directory: dir, baseName: "a", fileExtension: "jpg", policy: .overwrite)
        XCTAssertEqual(over.lastPathComponent, "a.jpg")
    }

    /// 一括書き出しで先に書いた名前は、上書きの設定でも避ける(全部が同じ名前だと最後の 1 枚しか残らない)
    func testResolveAvoidsNamesWrittenInTheSameBatch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var reserved: Set<String> = []
        var names: [String] = []
        for _ in 0..<3 {
            let url = ExportPreferences.resolve(directory: dir, baseName: "a", fileExtension: "jpg",
                                                policy: .overwrite, reserved: reserved)
            try Data().write(to: url)
            reserved.insert(ExportPreferences.reservationKey(url))
            names.append(url.lastPathComponent)
        }
        XCTAssertEqual(names, ["a.jpg", "a-2.jpg", "a-3.jpg"])
        // 大文字と小文字だけ違う名前も、同じファイルとして避ける
        let upper = ExportPreferences.resolve(directory: dir, baseName: "A", fileExtension: "jpg",
                                              policy: .overwrite, reserved: reserved)
        XCTAssertEqual(upper.lastPathComponent, "A-4.jpg")
        // 一括書き出しの前からあるファイルは、上書きの設定どおり上書きする
        let next = ExportPreferences.resolve(directory: dir, baseName: "a", fileExtension: "jpg", policy: .overwrite)
        XCTAssertEqual(next.lastPathComponent, "a.jpg")
    }

    func testOldOrHandEditedConfigStillLoads() throws {
        let json = #"{"export": {"fileNameTemplate": "{date}_{name}", "directoryMode": "somethingNew"}, "other": 1}"#
        let c = try JSONDecoder().decode(SharedConfig.self, from: json.data(using: .utf8)!)
        XCTAssertEqual(c.export.fileNameTemplate, "{date}_{name}")
        XCTAssertEqual(c.export.directoryMode, .sameAsRAW)   // 未知の値は既定に戻す
        XCTAssertEqual(c.export.quality, 0.92)
    }
}
