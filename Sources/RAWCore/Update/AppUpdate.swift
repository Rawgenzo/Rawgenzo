import CryptoKit
import Foundation
import Security

/// 「アップデートを確認…」の部品。利用者が選んだときだけ、GitHub で公開中の最新のリリースを読み、
/// 頼まれたら DMG を落として確かめる(大きさ、SHA-256、DMG の Developer ID の署名と公証、アプリと rawdev の署名・識別子・バージョン)。
/// 起動時や一定の間隔では確かめない。HanaLima・Kagitaba と同じ作り(Kagitaba の確かめを元にした)。
/// ファイルの置き換え・後片付けは AppUpdateFiles.swift。
public enum AppUpdate {
    static let repository = "Rawgenzo/Rawgenzo"
    static let latestURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let bundleIdentifier = "io.github.rawgenzo.Rawgenzo"
    /// URLSession の既定の User-Agent はアプリの名前とビルド番号を含むので、固定の値を送る
    static let userAgent = "Rawgenzo-update-check"
    /// 一回の確認で読む応答の上限。リリースの JSON はふつう数十キロバイトに収まる
    static let responseLimit = 1 << 20
    /// 受け付ける DMG の大きさの上限。0.3.0 の DMG は 4 MB ほど
    static let dmgLimit: Int64 = 200 << 20

    public struct Failure: Error, LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: - バージョンとリリース

    /// major.minor.patch(頭の "v" は外す)。数として比べる(0.10.0 > 0.9.12)。それ以外の形はバージョンとして扱わない
    public struct Version: Comparable, CustomStringConvertible, Sendable {
        let parts: [Int]
        public init?(_ text: String) {
            let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
            let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count == 3 else { return nil }
            var parts: [Int] = []
            for piece in pieces {
                // 9 桁までなら Int に必ず収まる。符号("+3")や全角の数字は受け付けない
                guard !piece.isEmpty, piece.count <= 9, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(piece) else { return nil }
                parts.append(n)
            }
            self.parts = parts
        }
        public static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
        public var description: String { parts.map(String.init).joined(separator: ".") }
    }

    public struct Release: Sendable, Equatable {
        public let version: Version
        public let notes: String
        public let page: URL
        public let dmg: Asset

        public struct Asset: Sendable, Equatable {
            public let name: String
            public let url: URL
            public let size: Int64
            /// 小文字の 16 進
            let sha256: String
        }

        public static func == (a: Release, b: Release) -> Bool { a.version == b.version && a.dmg == b.dmg }
    }

    /// GitHub の releases/latest の JSON から読む。DMG は `Rawgenzo-<バージョン>.dmg` で、GitHub の SHA-256 の digest が要る。
    /// 配布元・大きさ・digest が想定外なら、リリース全体を読まない
    static func release(fromJSON data: Data) throws -> Release {
        struct Raw: Decodable {
            let tag_name: String
            let body: String?
            let assets: [RawAsset]
        }
        struct RawAsset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: String
            let digest: String?
        }
        let raw: Raw
        do { raw = try JSONDecoder().decode(Raw.self, from: data) } catch { throw Failure("GitHub の応答を読めませんでした。") }
        guard raw.tag_name.hasPrefix("v"), let version = Version(raw.tag_name) else {
            throw Failure("最新のリリースのタグが想定外の形です(\(raw.tag_name))。")
        }
        let name = "Rawgenzo-\(version).dmg"
        // ページはタグの文字ではなく、確かめたバージョンから組み立てる(数字とドットだけなので URL にできる)
        guard let page = URL(string: "https://github.com/\(repository)/releases/tag/v\(version)") else {
            throw Failure("最新のリリースのページの URL を作れません。")
        }
        let matches = raw.assets.filter { $0.name == name }
        guard matches.count == 1, let asset = matches.first else { throw Failure("最新のリリースに \(name) がありません。") }
        guard let url = URL(string: asset.browser_download_url), isGitHub(url), asset.size > 0, asset.size <= dmgLimit else {
            throw Failure("最新のリリースの \(name) の配布元か大きさが想定外です。")
        }
        guard let digest = asset.digest, digest.hasPrefix("sha256:") else { throw Failure("GitHub に \(name) の SHA-256 がありません。") }
        let hex = String(digest.dropFirst("sha256:".count)).lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { throw Failure("\(name) の SHA-256 が想定外の形です。") }
        return Release(version: version, notes: raw.body ?? "", page: page, dmg: .init(name: name, url: url, size: asset.size, sha256: hex))
    }

    /// GitHub の HTTPS の配布元(DMG は github.com から objects.githubusercontent.com などへ転送される)
    static func isGitHub(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    /// Cookie・資格情報・キャッシュを使わず、固定の User-Agent を送るセッション。
    /// API の問い合わせでは転送に従わず、DMG では GitHub の配布元への転送だけに従う
    public static func session(followingGitHubRedirects: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept": "application/vnd.github+json"]
        config.timeoutIntervalForRequest = 30
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: RedirectPolicy(followGitHub: followingGitHubRedirects), delegateQueue: nil)
    }

    /// 最新のリリース
    public static func latest() async throws -> Release {
        let session = session(followingGitHubRedirects: false)
        defer { session.finishTasksAndInvalidate() }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await session.bytes(from: latestURL) } catch {
            throw Failure("GitHub に接続できませんでした(\(error.localizedDescription))。")
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            if http.statusCode == 403 || http.statusCode == 429 { throw Failure("GitHub の問い合わせの上限に達しました。時間をおいてから確かめてください。") }
            throw Failure("GitHub が \(http.statusCode) を返しました。")
        }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= responseLimit else { throw Failure("GitHub の応答が大きすぎます。") }
            }
        } catch let failure as Failure { throw failure } catch {
            throw Failure("GitHub の応答を最後まで読めませんでした(\(error.localizedDescription))。")
        }
        return try release(fromJSON: data)
    }

    // MARK: - ダウンロード

    /// 落とした DMG が、リリースの大きさと SHA-256 に一致するか
    public static func verifyDownload(_ file: URL, against asset: Release.Asset) throws {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
        guard size == asset.size else { throw Failure("落としたファイルが \(size) バイトで、公開されている \(asset.size) バイトと違います。") }
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw Failure("落としたファイルを読めません。") }
        defer { try? handle.close() }
        var hasher = SHA256()
        // 読めなかったときを、ファイルの終わりと取り違えない(try? だと区別できない)
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        } catch { throw Failure("落としたファイルを読み終えられませんでした(\(error.localizedDescription))。") }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard hex == asset.sha256 else { throw Failure("落としたファイルの SHA-256 が、公開されているものと違います。") }
    }

    // MARK: - 署名

    /// 作者の Team ID。配布する DMG・アプリ・rawdev はこのチームの Developer ID で署名する(docs/release.md)
    static let team = "FJYY683YHH"
    /// Developer ID Application の署名(Apple の根、Developer ID の中間証明書と末端証明書の印、Team ID)
    static let developerID = #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "\#(team)""#
    static let appRequirement = developerID + #" and identifier "\#(bundleIdentifier)""#
    static let rawdevRequirement = developerID + #" and identifier "rawdev""#

    /// 動いているアプリが、作者の Developer ID で署名した Rawgenzo か(アドホック署名や swift run のビルドは false)。
    /// ディスクのファイルではなく、動いているコードを確かめる(起動したあとでファイルを差し替えられても惑わされない)
    public static func runningIsDeveloperID() -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(appRequirement as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// DMG が作者の Developer ID で署名され、公証されているか。DMG の署名はイメージ全体に掛かるので、中のアプリも公証されたもの
    public static func verifyDMG(_ dmg: URL) throws {
        try check(dmg, requirement: developerID + " and notarized", flags: [], what: "DMG")
    }

    /// DMG の中の(または隣に写した)アプリが、作者の Developer ID の Rawgenzo で、同梱の rawdev も同じ署名で、
    /// バージョンが expected で、この Mac の macOS で動くか
    public static func verifyApp(_ app: URL, expected: Version) throws {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        try check(app, requirement: appRequirement, flags: flags, what: "新しいアプリ")
        try check(rawdev(in: app), requirement: rawdevRequirement, flags: SecCSFlags(rawValue: kSecCSStrictValidate), what: "新しいアプリの rawdev")
        // Bundle は値を覚えているので、毎回ファイルから読む
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleIdentifier else { throw Failure("新しいアプリが Rawgenzo ではありません。") }
        guard let text = info?["CFBundleShortVersionString"] as? String, Version(text) == expected else {
            throw Failure("新しいアプリのバージョンが \(expected) ではありません。")
        }
        // 配布するアプリは Apple シリコン用だけ(make-app.sh の --arch arm64)。作り違えたアプリに入れ替えない
        guard Bundle(url: app)?.executableArchitectures?.contains(NSNumber(value: NSBundleExecutableArchitectureARM64)) == true else {
            throw Failure("新しいアプリに Apple シリコン用の実行形式がありません。")
        }
        guard let minimum = info?["LSMinimumSystemVersion"] as? String else { throw Failure("新しいアプリが求める macOS のバージョンが書かれていません。") }
        do {
            let numbers = minimum.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard (1...3).contains(numbers.count), !numbers.contains(nil) else { throw Failure("新しいアプリが求める macOS のバージョンを読めません(\(minimum))。") }
            let parts = numbers.compactMap { $0 } + [0, 0]
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])) else {
                throw Failure("新しいアプリには macOS \(minimum) 以降が要ります。")
            }
        }
    }

    /// アプリに同梱の rawdev(CLI 兼 MCP サーバー)
    static func rawdev(in app: URL) -> URL { app.appendingPathComponent("Contents/MacOS/rawdev") }

    /// アプリと同梱の rawdev の cdhash。写したもの・入れ替える直前のものが、確かめたものと同じかを比べる。
    /// rawdev も比べるのは、同じ署名の別の rawdev に差し替えても、外側のアプリの署名は通ることがあるため(Codex の指摘)
    public static func cdhashes(_ app: URL) -> [Data]? {
        guard let a = cdhash(app), let r = cdhash(rawdev(in: app)) else { return nil }
        return [a, r]
    }

    private static func cdhash(_ url: URL) -> Data? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }

    private static func check(_ url: URL, requirement: String, flags: SecCSFlags, what: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { throw Failure("\(what)に署名がありません。") }
        do { try check(code: code, requirement: requirement, flags: flags) } catch let error as Failure {
            throw Failure("\(what)の署名を確かめられません(\(error.message))。")
        }
    }

    private static func check(code: SecStaticCode, requirement text: String, flags: SecCSFlags) throws {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { throw Failure("署名の要件を作れません") }
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
        guard status == errSecSuccess else {
            throw Failure(error?.takeRetainedValue().localizedDescription ?? (SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"))
        }
    }
}

/// API の問い合わせでは転送に従わない。DMG では GitHub の配布元への転送だけに従う
private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let followGitHub: Bool
    init(followGitHub: Bool) { self.followGitHub = followGitHub }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard followGitHub, let url = request.url, AppUpdate.isGitHub(url) else { return nil }
        return request
    }
}
