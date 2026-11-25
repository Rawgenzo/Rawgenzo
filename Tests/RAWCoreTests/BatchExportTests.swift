import XCTest
@testable import RAWCore

/// 一括書き出しの進み具合(連番・失敗・書いた名前)と、実際の ARW での書き出し
final class BatchExportTests: XCTestCase {
    private let urls = ["A", "B", "C"].map { URL(fileURLWithPath: "/p/\($0).ARW") }

    func testSequenceAdvancesOnlyOnSuccess() {
        var batch = BatchExport(urls: urls, template: FileNameTemplate("{name}_{seq:3}"), firstSequence: 7)
        batch.succeeded(writing: URL(fileURLWithPath: "/out/A_007.jpg"))
        batch.failed(RAWError.unsupportedCamera(make: "X", model: "Y"))
        XCTAssertEqual(batch.sequence, 8)   // 失敗した B は番号を使わない
        XCTAssertEqual(batch.next, urls[2])
        batch.succeeded(writing: URL(fileURLWithPath: "/out/C_008.jpg"))
        XCTAssertTrue(batch.isFinished)
        XCTAssertEqual(batch.sequence, 9)
        XCTAssertEqual(batch.failures.map(\.url), [urls[1]])
        XCTAssertEqual(batch.reserved, ["/out/a_007.jpg", "/out/c_008.jpg"])
    }

    func testSequenceStaysWhenTheTemplateHasNoSequence() {
        var batch = BatchExport(urls: urls, template: FileNameTemplate("{name}"), firstSequence: 3)
        batch.succeeded(writing: URL(fileURLWithPath: "/out/A.jpg"))
        XCTAssertEqual(batch.sequence, 3)
    }

    /// 実際の ARW 2 枚と読めないファイル 1 つ。固定の名前・上書きの設定でも、2 枚とも別の名前で残る
    func testExportsSamplesAndSkipsUnreadableFiles() throws {
        guard let dir = ProcessInfo.processInfo.environment["RAW_SAMPLE_DIR"] else { throw XCTSkip("RAW_SAMPLE_DIR が未設定") }
        let engine = RAWEngine()
        let samples = try engine.listCandidates(in: URL(fileURLWithPath: dir, isDirectory: true)).prefix(2)
        guard let first = samples.first, let last = samples.last, samples.count == 2 else {
            throw XCTSkip("ARW が 2 枚ありません")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let broken = work.appendingPathComponent("broken.ARW")
        try Data("not a raw".utf8).write(to: broken)

        var prefs = ExportPreferences()
        prefs.fileNameTemplate = "same"
        prefs.conflictPolicy = .overwrite
        let out = work.appendingPathComponent("out", isDirectory: true)
        // サンプルのフォルダにサイドカーを書かないよう、設定は始めた時点の値(ここでは初期値)を渡す
        let job = BatchExport.Job(engine: engine, prefs: prefs, directory: { _ in out }, settings: [:])
        var batch = BatchExport(urls: [first, broken, last], template: prefs.template, firstSequence: 1)
        while let url = batch.next {
            do { batch.succeeded(writing: try job.export(url, sequence: batch.sequence, reserved: batch.reserved)) }
            catch { batch.failed(error) }
        }
        XCTAssertEqual(batch.written.map(\.lastPathComponent), ["same.jpg", "same-2.jpg"])
        XCTAssertEqual(batch.failures.map(\.url), [broken])
        for file in batch.written {
            let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
            XCTAssertGreaterThan(size, 10_000, file.lastPathComponent)
        }
    }
}
