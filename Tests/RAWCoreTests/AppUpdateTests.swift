import XCTest
@testable import RAWCore

/// 「アップデートを確認…」の部品のうち、ネットワークと署名を使わずに確かめられるもの
final class AppUpdateTests: XCTestCase {
    typealias Version = AppUpdate.Version

    func testVersionsCompareAsNumbers() throws {
        XCTAssertLessThan(try XCTUnwrap(Version("0.9.12")), try XCTUnwrap(Version("0.10.0")))
        XCTAssertEqual(Version("v0.3.0"), Version("0.3.0"))
        XCTAssertEqual(Version("0.3.0")?.description, "0.3.0")
        for bad in ["0.3", "0.3.0.1", "0.3.0-beta", "0.+3.0", "1..0", "0.3.０", "1234567890.0.0", ""] {
            XCTAssertNil(Version(bad), bad)
        }
    }

    private func json(tag: String = "v0.4.0", assets: String? = nil) -> Data {
        let asset = """
            {"name": "Rawgenzo-0.4.0.dmg", "size": 4226372,
             "browser_download_url": "https://github.com/Rawgenzo/Rawgenzo/releases/download/v0.4.0/Rawgenzo-0.4.0.dmg",
             "digest": "sha256:78008BB21E8CCC3B05AE54922111C4F8BA28D63DB687DC0BE249A32EA85B3CF3"}
            """
        return Data("""
            {"tag_name": "\(tag)", "body": "変わったこと", "assets": [\(assets ?? asset)]}
            """.utf8)
    }

    func testReadsTheLatestRelease() throws {
        let release = try AppUpdate.release(fromJSON: json())
        XCTAssertEqual(release.version, Version("0.4.0"))
        XCTAssertEqual(release.notes, "変わったこと")
        XCTAssertEqual(release.page.absoluteString, "https://github.com/Rawgenzo/Rawgenzo/releases/tag/v0.4.0")
        XCTAssertEqual(release.dmg.name, "Rawgenzo-0.4.0.dmg")
        XCTAssertEqual(release.dmg.size, 4226372)
        XCTAssertEqual(release.dmg.sha256, "78008bb21e8ccc3b05ae54922111c4f8ba28d63db687dc0be249a32ea85b3cf3")
    }

    /// タグ・DMG・配布元・大きさ・digest のどれかが想定外なら、リリース全体を読まない
    func testRefusesUnexpectedReleases() {
        let url = "https://github.com/Rawgenzo/Rawgenzo/releases/download/v0.4.0/Rawgenzo-0.4.0.dmg"
        let digest = "sha256:" + String(repeating: "a", count: 64)
        func asset(name: String = "Rawgenzo-0.4.0.dmg", size: Int = 100, url: String = url, digest: String? = digest) -> String {
            let d = digest.map { #", "digest": "\#($0)""# } ?? ""
            return #"{"name": "\#(name)", "size": \#(size), "browser_download_url": "\#(url)"\#(d)}"#
        }
        let cases: [(String, Data)] = [
            ("タグに v が無い", json(tag: "0.4.0")),
            ("タグが 3 組でない", json(tag: "v0.4")),
            ("DMG が無い", json(assets: asset(name: "Rawgenzo-0.3.0.dmg"))),
            ("同じ名前が 2 つ", json(assets: asset() + "," + asset())),
            ("GitHub の外", json(assets: asset(url: "https://example.com/Rawgenzo-0.4.0.dmg"))),
            ("HTTP", json(assets: asset(url: "http://github.com/x.dmg"))),
            ("大きさが 0", json(assets: asset(size: 0))),
            ("大きすぎる", json(assets: asset(size: Int(AppUpdate.dmgLimit) + 1))),
            ("digest が無い", json(assets: asset(digest: nil))),
            ("digest が短い", json(assets: asset(digest: "sha256:abc"))),
            ("JSON でない", Data("<html>".utf8)),
        ]
        for (what, data) in cases {
            XCTAssertThrowsError(try AppUpdate.release(fromJSON: data), what)
        }
    }

    func testGitHubHostsOnly() throws {
        for good in ["https://github.com/a", "https://objects.githubusercontent.com/a", "https://release-assets.githubusercontent.com/a"] {
            XCTAssertTrue(AppUpdate.isGitHub(try XCTUnwrap(URL(string: good))), good)
        }
        for bad in ["http://github.com/a", "https://github.com.example.com/a", "https://evilgithubusercontent.com/a",
                    "https://user:pass@github.com/a", "file:///tmp/a"] {
            XCTAssertFalse(AppUpdate.isGitHub(try XCTUnwrap(URL(string: bad))), bad)
        }
    }

    func testOnlyAppsInApplicationsAreReplaced() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        let apps = home.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: apps.appendingPathComponent("Rawgenzo.app"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertNil(AppUpdate.installBlocker(bundle: apps.appendingPathComponent("Rawgenzo.app"), home: home))
        XCTAssertEqual(AppUpdate.installBlocker(bundle: home.appendingPathComponent("Rawgenzo.app"), home: home), .notInApplications)
        XCTAssertEqual(AppUpdate.installBlocker(bundle: URL(fileURLWithPath: "/Volumes/Rawgenzo 0.4.0/Rawgenzo.app"), home: home),
                       .notInApplications)
    }

    /// 終わったプロセスが残したものだけを消す。生きているプロセスのもの・形の違う名前・リンクは残す
    func testRemovesOnlyWhatEndedProcessesLeft() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("staged-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = AppUpdate.stagingPrefix
        let ended = "\(p)111-\(UUID().uuidString).app", alive = "\(p)222-\(UUID().uuidString).app"
        let odd = "\(p)333-notauuid.app", link = "\(p)444-\(UUID().uuidString).app", installed = "Rawgenzo.app"
        for name in [ended, alive, odd, installed] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(link), withDestinationURL: dir.appendingPathComponent(installed))
        AppUpdate.removeStaged(beside: dir.appendingPathComponent(installed), isAlive: { $0 == 222 })
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(left, [alive, odd, link, installed])
    }
}
