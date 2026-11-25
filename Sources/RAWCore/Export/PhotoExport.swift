import CoreImage
import Foundation

/// 写真 1 枚を書き出す前の準備(現像した画像・ファイル名・形式)。
/// アプリの 1 枚の書き出し・一括書き出しと、CLI の develop で共有する。
public struct PreparedExport: @unchecked Sendable {   // CIImage は作った後は変えないので、キューをまたいで渡せる
    public let image: CIImage
    /// 拡張子を除いたファイル名(テンプレートから作る)
    public let baseName: String
    public let format: Exporter.Format

    /// 現像し、ファイル名を決める。HDR 出力をオンにした写真は、形式の指定に関わらず 10bit HEIF にする。
    /// - Parameter photo: 呼ぶ側のキュー(RAWSource に触ってよいキュー)で呼ぶこと
    public static func make(photo: Photo, settings: DevelopSettings, pipeline: DevelopPipeline, looks: LookRegistry,
                            template: FileNameTemplate, format: Exporter.Format, sequence: Int,
                            options: RenderOptions = RenderOptions()) throws -> PreparedExport {
        let image = try pipeline.process(photo, settings: settings, options: options)
        let context = FileNameTemplate.Context(
            sourceURL: photo.url, metadata: photo.metadata, exportDate: Date(), sequence: sequence,
            lookName: settings.look.flatMap { looks.look(id: $0.id)?.displayName },
            outputSize: image.extent.size)
        return PreparedExport(image: image, baseName: try template.render(context),
                              format: settings.hdr.extendedOutput ? .heifHDR : format)
    }
}
