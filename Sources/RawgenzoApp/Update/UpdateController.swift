import AppKit
import Foundation
import RAWCore
import os

/// 「アップデートを確認…」(`AppUpdate`)。利用者が選んだときだけ動く。最新のリリースを確かめ、頼まれたら落として確かめ、
/// 入れてあるアプリの隣に置く。入れ替えは終了が決まったとき(`AppDelegate.applicationShouldTerminate`)に、
/// もう一度確かめてから行う。入れ替えられなければ終了を取りやめる。新しいアプリは、このプロセスが終わってから開く。
/// HanaLima・Kagitaba と同じ作り。AppConfigStore と同じく 1 つだけ作り、AppDelegate からも使う
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(String)
        case localNewer(current: String, latest: String)
        case available(AppUpdate.Release)
        case downloading(AppUpdate.Release, fraction: Double)
        case verifying(AppUpdate.Release)
        case ready(AppUpdate.Release)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// 終了を取りやめたときなど、ready のまま知らせること
    @Published private(set) var notice: String?
    /// 起動時に渡す。入れ替えを待たせる条件(書き出し)と、終了前の保存に使う
    weak var model: EditorModel?

    private var task: Task<Void, Never>?
    /// 今の試み。取り消した試みは、終わっても phase と staged に触らない
    private var attempt = UUID()
    /// 隣に置いたアプリと、確かめたときのバージョン・cdhash(アプリと rawdev)。入れ替える直前に比べ直す
    private var staged: URL?
    private var stagedVersion: AppUpdate.Version?
    private var stagedHashes: [Data]?
    /// 入れ替えたあとの古いアプリ。終了するときにゴミ箱に移す
    private var replaced: URL?
    /// 「インストールして再起動」から始めた終了か
    private var installRequested = false

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    /// 実際のパスで扱う(場所を確かめたパスと、入れ替えるパスをそろえる。末尾がリンクなら、リンクを入れ替えてしまう)
    var installed: URL { Bundle.main.bundleURL.resolvingSymlinksInPath() }

    /// 署名は動いているあいだ変わらないので、一度だけ確かめる
    private static let isDeveloperID = AppUpdate.runningIsDeveloperID()
    /// 起動したときのアプリの実体。入れ替えるのはこれだけ(あとから別の方法で入れ替えられたものは触らない)
    private static let launchedBundle = AppUpdate.fileID(Bundle.main.bundleURL.resolvingSymlinksInPath())

    /// このアプリが自分を入れ替えられない理由(確かめることと、リリースのページを開くことはできる)
    var installBlocker: String? {
        if !Self.isDeveloperID { return "このビルドは配布用の Developer ID で署名されていないので、自分で入れ替えられません。" }
        switch AppUpdate.installBlocker(bundle: installed) {
        case nil: return nil
        case .notInApplications: return "「アプリケーション」フォルダにある Rawgenzo だけが、自分で入れ替えられます。"
        case .notWritable(let folder): return "「\(folder)」に書き込む権限がないので、自分で入れ替えられません。"
        }
    }

    /// 入れ替える前に終わるのを待つもの(書き出しが途中で切れるため)
    var blockers: [String] {
        guard let model else { return [] }
        var out: [String] = []
        if model.isExporting { out.append("写真を書き出しています。") }
        if model.batchExport.isRunning { out.append("選択した写真をまとめて書き出しています。") }
        return out
    }

    /// 同梱の rawdev が動いている数。入れ替えても止まらないので待たせず、知らせるだけにする(オーナーの決定、2026-12-16)。
    /// MCP クライアントは会話のあいだ rawdev を動かし続けるので、待たせるとアップデートのたびにクライアントを閉じることになる
    var runningRawdevCount: Int { AppUpdate.rawdevProcesses(in: installed).count }

    // MARK: - 確かめる

    func check() {
        switch phase {
        case .checking, .downloading, .verifying, .ready: return   // もう始まっている
        default: break
        }
        phase = .checking
        task = Task {
            do {
                let release = try await AppUpdate.latest()
                guard let current = AppUpdate.Version(currentVersion) else {
                    phase = .failed("このアプリのバージョン(\(currentVersion))を読めません。")
                    return
                }
                if release.version > current { phase = .available(release) }
                else if release.version == current { phase = .upToDate(currentVersion) }
                else { phase = .localNewer(current: currentVersion, latest: release.version.description) }
            } catch {
                phase = .failed(Self.reason("GitHub で公開中のバージョンを確かめられませんでした。", error))
            }
        }
    }

    /// 段の説明と、詳しい理由
    private static func reason(_ stage: String, _ error: Error) -> String { "\(stage)\n\(error.localizedDescription)" }

    // MARK: - 落として、確かめて、隣に置く

    /// 40 行を少し超えるが、取り消しの確かめ(attempt)と段ごとの失敗の扱いを 1 か所で読めるよう、分けない
    func downloadAndStage(_ release: AppUpdate.Release) {
        guard installBlocker == nil else { return }
        let id = UUID()
        attempt = id
        notice = nil
        phase = .downloading(release, fraction: 0)
        let work = AppUpdate.newWorkDir()
        let installed = self.installed
        task = Task {
            // どの試みも、自分のフォルダ(DMG、つないだ場所)を消す
            defer { AppUpdate.cleanUp(workDir: work) }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let dmg = work.appendingPathComponent(release.dmg.name)
                do { try await fetch(release, to: dmg, attempt: id) } catch {
                    throw Stage(message: "DMG をダウンロードできませんでした。", underlying: error)
                }
                guard attempt == id else { throw CancellationError() }
                phase = .verifying(release)
                // 確かめるあいだはメインスレッドを止めない。取り消すと、次の段(つなぐ前、写す前)で止まる
                let worker = Task.detached { try Self.verifyAndStage(dmg, release: release, work: work, beside: installed) }
                let (staged, hashes) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                // 確かめているあいだに取り消した試みは、写したものも消す
                guard attempt == id else {
                    try? FileManager.default.removeItem(at: staged)
                    return
                }
                self.staged = staged
                stagedVersion = release.version
                stagedHashes = hashes
                phase = .ready(release)
            } catch {
                guard attempt == id else { return }
                let stage = error as? Stage
                if error is CancellationError || (stage?.underlying as? URLError)?.code == .cancelled {
                    phase = .available(release)
                } else if let stage {
                    phase = .failed(Self.reason(stage.message, stage.underlying))
                } else {
                    phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// DMG を確かめ、中のアプリを確かめ、入れてあるアプリの隣に写して、写したものも確かめる。写したアプリと cdhash を返す
    nonisolated private static func verifyAndStage(_ dmg: URL, release: AppUpdate.Release, work: URL, beside installed: URL) throws -> (URL, [Data]) {
        do {
            try AppUpdate.verifyDownload(dmg, against: release.dmg)
            try AppUpdate.verifyDMG(dmg)
        } catch { throw Stage(message: "ダウンロードした DMG が公開されたものと一致しないか、署名と公証を確かめられません。", underlying: error) }
        try Task.checkCancellation()
        let point: URL, app: URL
        do { point = try AppUpdate.mount(dmg, in: work) } catch { throw Stage(message: "ダウンロードした DMG を開けませんでした。", underlying: error) }
        defer { AppUpdate.detach(point) }
        do { app = try AppUpdate.appInDMG(point) } catch { throw Stage(message: "DMG の中に Rawgenzo が見つかりません。", underlying: error) }
        let hashes: [Data]
        do {
            try AppUpdate.verifyApp(app, expected: release.version)
            guard let h = AppUpdate.cdhashes(app) else { throw AppUpdate.Failure("署名の cdhash を読めません。") }
            hashes = h
        } catch { throw Stage(message: "DMG の中の Rawgenzo の署名かバージョンを確かめられません。", underlying: error) }
        try Task.checkCancellation()
        let staged: URL
        do { staged = try AppUpdate.stage(app, beside: installed) } catch {
            throw Stage(message: "新しい Rawgenzo を「アプリケーション」フォルダに用意できませんでした。", underlying: error)
        }
        do {
            try AppUpdate.verifyApp(staged, expected: release.version)
            guard AppUpdate.cdhashes(staged) == hashes else { throw AppUpdate.Failure("写したアプリが DMG の中のものと違います。") }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw Stage(message: "新しい Rawgenzo を「アプリケーション」フォルダに用意できませんでした。", underlying: error)
        }
        return (staged, hashes)
    }

    /// 失敗と、それが起きた段
    private struct Stage: Error {
        let message: String
        let underlying: Error
    }

    private func fetch(_ release: AppUpdate.Release, to file: URL, attempt id: UUID) async throws {
        let progress = DownloadProgress(limit: release.dmg.size) { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.attempt == id, case .downloading = self.phase else { return }
                self.phase = .downloading(release, fraction: fraction)
            }
        }
        let session = AppUpdate.session(followingGitHubRedirects: true)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            let temp: URL, response: URLResponse
            do { (temp, response) = try await session.download(from: release.dmg.url, delegate: progress) } catch {
                if progress.exceeded { throw AppUpdate.Failure("公開されている大きさ(\(release.dmg.size) バイト)を超えて送られてきたので、止めました。") }
                throw error
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                try? FileManager.default.removeItem(at: temp)
                throw AppUpdate.Failure("GitHub が \(http.statusCode) を返しました。")
            }
            try FileManager.default.moveItem(at: temp, to: file)
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    /// ダウンロードか確かめを止めるか、隣に置いたアプリを捨てる
    func cancel() {
        attempt = UUID()
        task?.cancel()
        task = nil
        discardStaged()
        notice = nil
        switch phase {
        case .downloading(let r, _), .verifying(let r), .ready(let r): phase = .available(r)
        default: break
        }
    }

    private func discardStaged() {
        if let staged { try? FileManager.default.removeItem(at: staged) }
        staged = nil
        stagedVersion = nil
        stagedHashes = nil
    }

    // MARK: - 終了するときの入れ替え

    /// 「インストールして再起動」。終了を始め、入れ替えは終了が決まったときに行う
    func installAndRelaunch() {
        guard staged != nil else { return }
        guard blockers.isEmpty else {
            notice = "書き出しが終わってから、もう一度押してください。"
            return
        }
        notice = nil
        installRequested = true
        NSApp.terminate(nil)
        // ここに戻ったら、終了は取りやめになっている
        installRequested = false
        if case .ready = phase, notice == nil { notice = "終了を取りやめたので、入れ替えていません。" }
    }

    /// applicationShouldTerminate から呼ぶ。隣に置いたアプリと入れ替える。入れ替えられなければ false を返し、終了を取りやめる
    func swapForInstall() -> Bool {
        guard installRequested, let staged else { return true }
        // 書き出しが始まっていたら待つ。調整を保存できなければ入れ替えない(新しいアプリで調整が消えて見えるため)
        guard blockers.isEmpty else {
            notice = "書き出しが始まったので、入れ替えていません。終わってから、もう一度押してください。"
            return false
        }
        guard model?.flushSave() ?? true else {
            notice = "調整を保存できなかったので、入れ替えていません。"
            return false
        }
        do {
            // 確かめたあとで変えられていないか、入れ替える直前にもう一度確かめる。入れてあるアプリが、動いているものと同じかも確かめる
            guard let stagedVersion, let stagedHashes else { throw AppUpdate.Failure("隣に置いたアプリを確かめられません。") }
            try AppUpdate.verifyApp(staged, expected: stagedVersion)
            guard AppUpdate.cdhashes(staged) == stagedHashes else { throw AppUpdate.Failure("隣に置いたアプリが、確かめたあとで変わっています。") }
            let onDisk = NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))
            guard let launched = Self.launchedBundle, AppUpdate.fileID(installed) == launched,
                  onDisk?["CFBundleShortVersionString"] as? String == currentVersion,
                  onDisk?["CFBundleVersion"] as? String == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
                throw AppUpdate.Failure("Rawgenzo を起動したあとで、入れてあるアプリが入れ替えられています。")
            }
            try AppUpdate.swap(staged, with: installed)
        } catch {
            discardStaged()
            phase = .failed(Self.reason("Rawgenzo を入れ替えられませんでした。今のバージョンのまま動いています。", error))
            return false
        }
        self.staged = nil
        // ここにあるのは古いアプリ。隣に置くときの名前のままだと、落ちたとき次の起動で消されるので、すぐ分かる名前に変える
        let old = installed.deletingLastPathComponent().appendingPathComponent("Rawgenzo (古い \(currentVersion)).app")
        replaced = (try? FileManager.default.moveItem(at: staged, to: old)) != nil ? old : staged
        return true
    }

    /// applicationWillTerminate から呼ぶ。入れ替えたあとなら、新しいアプリを開く待ち合わせを始め、古いアプリをゴミ箱に移す。
    /// 入れ替えていなければ、隣に置いたアプリを消す
    func finishAtQuit() {
        // 落としているか確かめている途中なら、止めるだけにする。使っているフォルダは、その試みの後片付けと、
        // 次に起動したときの掃除に任せる(名前にこのプロセスの ID がある)
        task?.cancel()
        if let staged { try? FileManager.default.removeItem(at: staged) }
        guard let replaced else { return }
        // 古いアプリをゴミ箱に移せなくても、新しいアプリは開く
        Self.relaunch(installed)
        try? FileManager.default.trashItem(at: replaced, resultingItemURL: nil)
    }

    /// このプロセスが終わってから app を開く(切り離したシェルで待つ)。1 分で諦める
    private static func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", #"i=0; while kill -0 "$0" 2>/dev/null; do sleep 0.2; i=$((i+1)); [ $i -gt 300 ] && exit 0; done; exec /usr/bin/open "$1""#,
                       String(ProcessInfo.processInfo.processIdentifier), app.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// 起動時に、終わった Rawgenzo が残したものを消す
    func removeLeftovers() {
        _ = Self.launchedBundle
        // つないだ DMG を外すのを待つことがあるので、起動の流れから外す
        Task.detached(priority: .utility) { AppUpdate.removeAbandonedWork() }
        guard AppUpdate.installBlocker(bundle: installed) == nil else { return }
        AppUpdate.removeStaged(beside: installed)
    }
}

/// ダウンロードの進み具合。公開されている大きさを超えて送られてきたら止める
private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int64
    let report: @Sendable (Double) -> Void
    private let over = OSAllocatedUnfairLock(initialState: false)
    var exceeded: Bool { over.withLock { $0 } }
    init(limit: Int64, report: @escaping @Sendable (Double) -> Void) {
        self.limit = limit
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        guard written <= limit else {
            over.withLock { $0 = true }
            downloadTask.cancel()
            return
        }
        report(Double(written) / Double(limit))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
