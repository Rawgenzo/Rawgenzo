import Foundation

/// 一括書き出し: 写真を 1 枚ずつ開いて現像し、書き出す。
///
/// 現像設定は始めた時点の値を使う(`settings`)。書き出しの途中で写真を編集しても、今回の出力には入らない。
/// 連番は書き出せたときだけ進める(失敗や中止で番号を抜かさない)。
public struct BatchExport {
    /// 1 枚の書き出しに共通の設定(始めた時点で控える)
    public struct Job: @unchecked Sendable {   // 作った後は変えない。RAWEngine は renderQueue でだけ使う
        let engine: RAWEngine
        let template: FileNameTemplate
        let format: Exporter.Format
        let colorSpace: Exporter.OutputColorSpace
        let quality: Double
        let conflictPolicy: ExportPreferences.ConflictPolicy
        /// 写真ごとの書き出し先
        let directory: @Sendable (URL) -> URL
        /// 始めた時点の設定。無い写真(サイドカーが無かった)は機種の初期値で書き出す
        let settings: [URL: DevelopSettings]

        public init(engine: RAWEngine, prefs: ExportPreferences, directory: @escaping @Sendable (URL) -> URL,
                    settings: [URL: DevelopSettings]) {
            self.engine = engine
            template = prefs.template
            format = prefs.exportFormat
            colorSpace = prefs.outputColorSpace
            quality = prefs.quality
            conflictPolicy = prefs.conflictPolicy
            self.directory = directory
            self.settings = settings
        }

        /// 1 枚を書き出し、書いたファイルを返す。RAWSource に触るので、プレビューと同じ直列のキューで呼ぶこと。
        /// - Parameter reserved: この一括書き出しで既に書いたファイルのパス(同じ名前を避ける)
        public func export(_ url: URL, sequence: Int, reserved: Set<String>) throws -> URL {
            try autoreleasepool {   // 1 枚ごとに画像とデコーダを手放す
                let photo = try engine.open(url)
                let settings = self.settings[url] ?? photo.profile.initialSettings(for: photo.metadata)
                let prepared = try PreparedExport.make(
                    photo: photo, settings: settings, pipeline: engine.pipeline, looks: engine.looks,
                    template: template, format: format, sequence: sequence)
                let dir = directory(url)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let out = ExportPreferences.resolve(directory: dir, baseName: prepared.baseName,
                                                    fileExtension: prepared.format.fileExtension,
                                                    policy: conflictPolicy, reserved: reserved)
                try Exporter().write(prepared.image, to: out, format: prepared.format,
                                     colorSpace: colorSpace, quality: quality)
                return out
            }
        }
    }

    public struct Failure: Equatable, Sendable {
        public let url: URL
        public let message: String
    }

    public let urls: [URL]
    /// テンプレートが連番 {seq} を使うか
    public let usesSequence: Bool
    /// 次に書き出す写真の番号(urls の添え字)
    public private(set) var index = 0
    /// 次の写真に使う連番
    public private(set) var sequence: Int
    public private(set) var written: [URL] = []
    public private(set) var failures: [Failure] = []
    /// この一括書き出しで書いたファイル(`ExportPreferences.reservationKey`)。同じ名前を避けるのに使う
    public private(set) var reserved: Set<String> = []

    public init(urls: [URL], template: FileNameTemplate, firstSequence: Int) {
        self.urls = urls
        usesSequence = template.usesSequence
        sequence = firstSequence
    }

    public var next: URL? { index < urls.count ? urls[index] : nil }
    public var isFinished: Bool { next == nil }

    public mutating func succeeded(writing out: URL) {
        written.append(out)
        reserved.insert(ExportPreferences.reservationKey(out))
        if usesSequence, sequence < Int.max { sequence += 1 }   // config.json に大きな値が書かれていても落ちない
        index += 1
    }

    public mutating func failed(_ error: Error) {
        guard let url = next else { return }
        failures.append(Failure(url: url, message: "\(error)"))
        index += 1
    }
}
