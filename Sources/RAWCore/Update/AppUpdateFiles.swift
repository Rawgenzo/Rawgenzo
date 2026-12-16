import Darwin
import Foundation

/// 「アップデートを確認…」のファイルの操作: 入れ替えられる場所か、DMG をつなぐ・外す、新しいアプリを隣に写す、
/// 一度の rename で入れ替える、終わったプロセスが残したものを消す、同梱の rawdev が動いているか
extension AppUpdate {
    /// 入れてあるアプリの隣に置く、新しいアプリの名前の頭(「.」で始まるので Finder に出ない)
    static let stagingPrefix = ".Rawgenzo-update-"
    /// ダウンロード 1 回分のフォルダ(DMG とつなぐ場所)の名前の頭
    static let workPrefix = "Rawgenzo-update-"

    // MARK: - 入れ替えられる場所

    /// その場で入れ替えられない理由
    public enum Placement: Equatable, Sendable {
        /// /Applications か ~/Applications の直下に無い(実際のパスで見る。App Translocation で動いているものも当たる)
        case notInApplications
        /// 「アプリケーション」フォルダにあるが、フォルダかアプリに書き込めない
        case notWritable(folder: String)
    }

    /// bundle のアプリをその場で入れ替えられない理由。入れ替えられるなら nil
    public static func installBlocker(bundle: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Placement? {
        let real = bundle.resolvingSymlinksInPath().standardizedFileURL
        let parent = real.deletingLastPathComponent().path
        let allowed = ["/Applications", home.appendingPathComponent("Applications").resolvingSymlinksInPath().standardizedFileURL.path]
        guard allowed.contains(parent), real.pathExtension == "app" else { return .notInApplications }
        guard FileManager.default.isWritableFile(atPath: parent), FileManager.default.isWritableFile(atPath: real.path) else {
            return .notWritable(folder: parent)
        }
        return nil
    }

    // MARK: - DMG と、隣に置くアプリ

    /// dmg を読み取り専用で workDir の中の新しいフォルダにつなぎ、つないだ場所を返す。
    /// macOS 13 で動かすので hdiutil を使う(HanaLima の diskutil image は新しい macOS にしかない)
    public static func mount(_ dmg: URL, in workDir: URL) throws -> URL {
        let point = workDir.appendingPathComponent("mount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", point.path, dmg.path])
        return point
    }

    /// 外して、(空になった)つないだ場所のフォルダを消す。rmdir はつないだ中身に届かない
    public static func detach(_ point: URL) {
        if (try? run("/usr/bin/hdiutil", ["detach", point.path])) == nil { _ = try? run("/usr/bin/hdiutil", ["detach", "-force", point.path]) }
        rmdir(point.path)
    }

    /// つないだ DMG の直下の Rawgenzo.app(リンクではない本物のフォルダ)
    public static func appInDMG(_ point: URL) throws -> URL {
        let app = point.appendingPathComponent("Rawgenzo.app", isDirectory: true)
        let values = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { throw Failure("DMG に Rawgenzo.app がありません。") }
        return app
    }

    /// app を installed の隣に写す(同じボリュームなので、入れ替えが 1 回の rename で済む)
    public static func stage(_ app: URL, beside installed: URL) throws -> URL {
        let staged = installed.deletingLastPathComponent()
            .appendingPathComponent("\(stagingPrefix)\(getpid())-\(UUID().uuidString).app", isDirectory: true)
        do { try run("/usr/bin/ditto", [app.path, staged.path]) } catch {
            try? FileManager.default.removeItem(at: staged)
            throw Failure("新しいアプリを、入れてあるアプリの隣に写せませんでした(\(error.localizedDescription))。")
        }
        return staged
    }

    /// staged と installed を 1 回の rename で入れ替える。成功すると、staged の場所に古いアプリがある
    public static func swap(_ staged: URL, with installed: URL) throws {
        guard renamex_np(staged.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure("アプリを入れ替えられませんでした(\(String(cString: strerror(errno))))。")
        }
    }

    /// ファイルの実体(デバイスと inode)。同じパスが同じものを指したままかを比べる
    public static func fileID(_ url: URL) -> [Int]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let dev = a[.systemNumber] as? Int, let ino = a[.systemFileNumber] as? Int else { return nil }
        return [dev, ino]
    }

    // MARK: - 後片付け

    /// ダウンロード 1 回分の新しいフォルダ(名前にこのプロセスの ID を入れる)
    public static func newWorkDir(in parent: URL = FileManager.default.temporaryDirectory) -> URL {
        parent.appendingPathComponent("\(workPrefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
    }

    /// workDir に残った DMG のつなぎ(確かめている途中で終了したとき)を外してから、フォルダを消す
    public static func cleanUp(workDir: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDir.path)) ?? []
        for name in names where name.hasPrefix("mount-") && !isLink(workDir.appendingPathComponent(name)) {
            detach(workDir.appendingPathComponent(name))
        }
        try? FileManager.default.removeItem(at: workDir)
    }

    /// 終わった Rawgenzo(落ちた・入れ替えずに終了した)が installed の隣に残した新しいアプリを消す
    public static func removeStaged(beside installed: URL, isAlive: (pid_t) -> Bool = isAlive) {
        removeAbandoned(in: installed.deletingLastPathComponent(), prefix: stagingPrefix, suffix: ".app", isAlive: isAlive) {
            try? FileManager.default.removeItem(at: $0)
        }
    }

    /// 途中で終わった Rawgenzo が残したダウンロードのフォルダ(つないだままの DMG も)を消す
    public static func removeAbandonedWork(in parent: URL = FileManager.default.temporaryDirectory, isAlive: (pid_t) -> Bool = isAlive) {
        removeAbandoned(in: parent, prefix: workPrefix, suffix: "", isAlive: isAlive, remove: cleanUp(workDir:))
    }

    public static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// `<prefix><pid>-<UUID><suffix>` の名前で、そのプロセスが終わっているものを消す(このプロセスは生きている扱い)。
    /// 頭が同じでも形の違うものと、リンクは、自分のものではないので残す
    static func removeAbandoned(in parent: URL, prefix: String, suffix: String, isAlive: (pid_t) -> Bool, remove: (URL) -> Void) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let core = name.dropFirst(prefix.count).dropLast(suffix.count)
            guard let dash = core.firstIndex(of: "-"), let owner = pid_t(core[..<dash]), owner > 0,
                  UUID(uuidString: String(core[core.index(after: dash)...])) != nil else { continue }
            let url = parent.appendingPathComponent(name)
            guard !isAlive(owner), !isLink(url) else { continue }
            remove(url)
        }
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    // MARK: - 動いている rawdev

    /// bundle に同梱の rawdev を実行ファイルにしているプロセス(MCP クライアントが起動した rawdev mcp、ターミナルの rawdev)。
    /// 名前ではなく実行ファイルのパスで探す(別の場所の rawdev を数えない。HanaLima のドライバーの探し方と同じ)
    public static func rawdevProcesses(in bundle: URL) -> [pid_t] {
        let target = rawdev(in: bundle.resolvingSymlinksInPath()).path
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(max(n, 0))).filter { pid in
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
            return String(cString: buffer) == target
        }
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        let out = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw Failure("\((tool as NSString).lastPathComponent) が失敗しました: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return text
    }
}
