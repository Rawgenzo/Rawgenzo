import Foundation

/// 書き出しの既定設定。アプリとCLIで共有する(config.json の "export")。
public struct ExportPreferences: Codable, Equatable, Sendable {
    public enum DirectoryMode: String, Codable, CaseIterable, Sendable {
        case sameAsRAW   // RAWと同じフォルダ(+サブフォルダ)
        case fixed       // 指定したフォルダ
        case lastUsed    // 前回保存したフォルダ

        public var label: String {
            switch self {
            case .sameAsRAW: return "RAWと同じフォルダ"
            case .fixed: return "指定したフォルダ"
            case .lastUsed: return "前回保存したフォルダ"
            }
        }
    }

    public enum ConflictPolicy: String, Codable, CaseIterable, Sendable {
        case addNumber   // DSC01234-2.jpg のように番号を付ける
        case overwrite

        public var label: String {
            switch self {
            case .addNumber: return "番号を付けて別名で保存"
            case .overwrite: return "上書きする"
            }
        }
    }

    public var directoryMode: DirectoryMode = .sameAsRAW
    /// sameAsRAW のときのサブフォルダ名(空ならRAWと同じ場所)
    public var subfolder: String = "developed"
    public var fixedDirectory: String? = nil
    public var lastDirectory: String? = nil
    /// 書き出すたびに保存ダイアログを出すか
    public var showDialog: Bool = true

    public var fileNameTemplate: String = FileNameTemplate.default.pattern
    /// 次に使う連番 ({seq})
    public var nextSequence: Int = 1
    public var conflictPolicy: ConflictPolicy = .addNumber

    public var format: String = Exporter.Format.jpeg.rawValue
    public var colorSpace: String = Exporter.OutputColorSpace.sRGB.rawValue
    public var quality: Double = 0.92

    public init() {}

    public var template: FileNameTemplate { FileNameTemplate(fileNameTemplate) }
    public var exportFormat: Exporter.Format { Exporter.Format(rawValue: format) ?? .jpeg }
    public var outputColorSpace: Exporter.OutputColorSpace {
        Exporter.OutputColorSpace(rawValue: colorSpace) ?? .sRGB
    }

    /// このRAWを書き出すときの既定フォルダ
    public func directory(for raw: URL) -> URL {
        let nextToRAW: URL = {
            let base = raw.deletingLastPathComponent()
            let sub = subfolder.trimmingCharacters(in: .whitespaces)
            return sub.isEmpty ? base : base.appendingPathComponent(sub, isDirectory: true)
        }()
        switch directoryMode {
        case .sameAsRAW: return nextToRAW
        case .fixed: return fixedDirectory.map(Self.url) ?? nextToRAW
        case .lastUsed: return lastDirectory.map(Self.url) ?? nextToRAW
        }
    }

    private static func url(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// 同名ファイルがあったときの保存先を決める。
    /// - Parameter reserved: 同じ一括書き出しで既に書いたファイルのパス(`reservationKey`)。上書きの設定でも、ここにある名前は
    ///   避けて番号を付ける(テンプレートに写真ごとに変わる部分が無いと、全部が同じ名前になり最後の 1 枚しか残らないため)
    public static func resolve(directory: URL, baseName: String, fileExtension: String,
                               policy: ConflictPolicy, reserved: Set<String> = [],
                               fileManager: FileManager = .default) -> URL {
        func taken(_ url: URL) -> Bool {
            reserved.contains(reservationKey(url)) || (policy == .addNumber && fileManager.fileExists(atPath: url.path))
        }
        let first = directory.appendingPathComponent(baseName).appendingPathExtension(fileExtension)
        guard taken(first) else { return first }
        var n = 2
        while true {
            let candidate = directory.appendingPathComponent("\(baseName)-\(n)")
                .appendingPathExtension(fileExtension)
            if !taken(candidate) { return candidate }
            n += 1
        }
    }

    /// 書いたファイルを覚えるときの鍵。Mac の保存先は普通、大文字と小文字を区別しないので、
    /// Photo.jpg と photo.jpg を同じファイルとして扱う
    public static func reservationKey(_ url: URL) -> String { url.path.lowercased() }

    // 項目が増えても古い設定ファイルを読めるよう、欠けた項目は既定値で補う
    private enum CodingKeys: String, CodingKey {
        case directoryMode, subfolder, fixedDirectory, lastDirectory, showDialog
        case fileNameTemplate, nextSequence, conflictPolicy, format, colorSpace, quality
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ExportPreferences()
        directoryMode = c.tolerant(.directoryMode, default: d.directoryMode)   // 未知の値なら既定
        subfolder = c.tolerant(.subfolder, default: d.subfolder)
        fixedDirectory = c.tolerant(.fixedDirectory)
        lastDirectory = c.tolerant(.lastDirectory)
        showDialog = c.tolerant(.showDialog, default: d.showDialog)
        fileNameTemplate = c.tolerant(.fileNameTemplate, default: d.fileNameTemplate)
        nextSequence = max(0, c.tolerant(.nextSequence, default: d.nextSequence))
        conflictPolicy = c.tolerant(.conflictPolicy, default: d.conflictPolicy)
        format = c.tolerant(.format, default: d.format)
        colorSpace = c.tolerant(.colorSpace, default: d.colorSpace)
        quality = min(max(c.tolerant(.quality, default: d.quality), 0.1), 1)
    }
}

/// CLIなど、アプリ以外から config.json の共有部分だけを読むための型
public struct SharedConfig: Decodable {
    public var export = ExportPreferences()
    /// アプリが最後に開いたフォルダ(rawdev mcp でフォルダを省いたときに使う)
    public var lastFolder: String?

    public init() {}

    private enum CodingKeys: String, CodingKey { case export, lastFolder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        export = c.tolerant(.export, default: ExportPreferences())
        lastFolder = c.tolerant(.lastFolder)
    }

    /// ファイルが無い・読めないときは既定値
    public static func load(from url: URL = RawgenzoPaths.configFile) -> SharedConfig {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(SharedConfig.self, from: data) else { return SharedConfig() }
        return config
    }
}
