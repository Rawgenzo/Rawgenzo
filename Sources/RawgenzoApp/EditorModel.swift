import SwiftUI
import AppKit
import CoreImage
import RAWCore
import OperationSurface
import RawgenzoSurface

/// 最新の描画要求だけを処理するための世代番号(スレッドセーフ。値は NSLock で守っている)
private final class Generation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    func isCurrent(_ v: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return v == value }
}

/// renderQueue に渡す写真とパイプライン。
/// Photo(中の CIRAWFilter)はスレッドセーフではないので Sendable ではないが、
/// RAWSource に触るのは直列の renderQueue だけという決まりで守っているため、ここでだけ受け渡しを許す。
/// photo.settings はメインで書き換わるので、renderQueue 側では読まず、必ず settings を引数で渡すこと。
/// カーブの入力のヒストグラムを数えた条件(写真と、カーブを外した設定)
private struct CurveInputKey: Equatable {
    var url: URL
    var settings: DevelopSettings
}

private struct RenderJob: @unchecked Sendable {
    let photo: Photo
    let pipeline: DevelopPipeline
}

@MainActor
final class EditorModel: ObservableObject {
    let engine = RAWEngine()

    @Published var folder: URL?
    @Published var files: [URL] = []
    /// 一覧で選んでいる写真(一括書き出しの対象)。編集するのはこのうち 1 枚(photo)
    @Published var selection: Set<URL> = []
    @Published private(set) var photo: Photo?
    @Published private(set) var preview: CGImage?
    /// 表示しているプレビューのヒストグラム(調整パネルの一番上)
    @Published private(set) var histogram: Histogram?
    /// トーンカーブを掛ける前のヒストグラム(カーブのグラフの後ろに出す。グラフの横軸は入力なので、カーブを当てた後の分布では
    /// ドラッグのたびに背景が動いてしまう)。カーブ以外の設定が変わったときだけ数え直す
    @Published private(set) var curveInputHistogram: Histogram?
    private var curveInputKey: CurveInputKey?

    /// 撮影時のフォーカス位置を、今の表示(切り抜き・傾き補正の後。クロップ枠の調整中は傾けただけの全体)の位置で。無ければ nil
    var displayedFocusPoint: CGPoint? {
        guard let photo, let p = photo.metadata.focusPoint else { return nil }
        let upright = FocusPointMapping.upright(p, orientation: photo.metadata.orientation)
        let s = showsOriginal ? photo.profile.initialSettings(for: photo.metadata) : settings
        let crop = isCropping ? s.crop.map { CropSettings(angle: $0.angle) } : s.crop
        return FocusPointMapping.displayed(upright, crop: crop, imageAspect: photo.imageAspect)
    }
    /// preview を描いたときの RenderOptions.scale(写真の等倍に対する比)
    @Published private(set) var previewRenderScale: Double = 1
    @Published private(set) var isRendering = false
    @Published var errorMessage: String?

    /// 編集中の設定。変更されると自動でプレビュー更新とサイドカー保存を行う
    @Published var settings = DevelopSettings() {
        didSet {
            guard settings != oldValue, photo != nil else { return }
            requestRender()
            scheduleSave()
        }
    }

    /// クロップ編集中は全体を表示して枠を重ねる
    @Published var isCropping = false {
        didSet {
            if isCropping { endShowingOriginal() }
            if isCropping && settings.crop == nil { settings.crop = .full }
            requestRender()
        }
    }

    // MARK: - 色別補正(スポイト・効く場所の表示・パネルの選択)

    /// スポイトで何をするか。nil = スポイトを使っていない
    enum ColorPick: Equatable {
        /// 8 色: 押した色に一番近い帯を選ぶ。押したまま上下にドラッグすると値を変える
        case band
        /// 拾った色: 押した色を中心にした補正を 1 つ足す
        case newPoint
        /// 拾った色: i 番目の補正の中心の色を取り直す(範囲と補正の値は保つ)
        case repick(Int)
    }

    /// スポイトを使っている間は、クロップ枠の調整中と同じく「ウインドウに合わせる」表示に固定する
    @Published var colorPick: ColorPick? {
        didSet {
            if colorPick != nil { endShowingOriginal() }
            if (oldValue == nil) != (colorPick == nil) { requestRender() }
        }
    }
    /// 「効く場所を表示」の対象(スライダーをドラッグしている間だけ入る)
    @Published var colorMask: ColorAdjustMask? {
        didSet { if oldValue != colorMask { requestRender() } }
    }
    /// 調整パネルの色別補正で見ているもの(保存しない)
    @Published var colorPanelShowsPoints = false
    @Published var selectedBand: ColorBand = .red
    @Published var selectedPoint = 0
    /// 「効く場所を表示」(ドラッグ中だけ)。既定はオン
    @Published var showsColorMask = true
    /// スポイトで拾えなかったときなどの知らせ(色別補正の欄に出す)
    @Published var colorPickMessage: String?

    /// プレビューを、拡大できない「ウインドウに合わせる」表示にしているか(クロップ枠の調整中・スポイト中)
    var usesFitPreview: Bool { isCropping || colorPick != nil }

    /// 色別補正の設定を変える(無ければ作る)。変えた結果が何もしない設定なら nil に戻す(サイドカーに空の項目を残さない)
    func updateColorAdjust(_ change: (inout ColorAdjustSettings) -> Void) {
        var c = settings.colorAdjust ?? ColorAdjustSettings()
        change(&c)
        let empty = c.points.isEmpty && c.bands.values.allSatisfy(\.isNeutral)
        settings.colorAdjust = empty ? nil : c
    }

    /// プレビューの位置 point(見えている画像に対する比率、左上原点)の色を拾う。拾うのは色別補正とルックの前の色
    func pickColor(at point: CGPoint, completion: @escaping @MainActor (ColorSampler.Picked) -> Void) {
        guard let photo else { return }
        let settings = self.settings
        let job = RenderJob(photo: photo, pipeline: engine.pipeline)
        renderQueue.async { [weak self] in
            let picked = try? ColorSampler.pick(job.photo, settings: settings, pipeline: job.pipeline, at: point)
            Task { @MainActor [weak self] in
                guard self != nil, let picked else { return }
                completion(picked)
            }
        }
    }

    /// スポイトで押したまま上下にドラッグして帯の値を変えるときの、始めの値
    private var pickDrag: (band: ColorBand, key: WritableKeyPath<ColorBandAdjust, Double>, start: Double, startDY: CGFloat)?
    private var lastPickDY: CGFloat = 0

    /// プレビューを押した(point は見えている画像に対する比率、左上原点)
    func colorPickBegan(at point: CGPoint) {
        guard let mode = colorPick else { return }
        colorPickMessage = nil
        pickDrag = nil
        lastPickDY = 0
        pickColor(at: point) { [weak self] picked in
            guard let self, self.colorPick == mode else { return }
            if picked.isNearlyGray {
                self.colorPickMessage = "押した所は色がほとんど無い(白・灰色)ので、拾えません。少しでも色のある所を押してください"
                return
            }
            switch mode {
            case .band:
                guard let band = ColorAdjustMath.bandWeights(hue: picked.hue).max(by: { $0.1 < $1.1 })?.0 else { return }
                self.selectedBand = band
                // 押したまま上下にドラッグすると、彩度(option で色相、shift で輝度)を変える
                let flags = NSEvent.modifierFlags
                let key: WritableKeyPath<ColorBandAdjust, Double> =
                    flags.contains(.option) ? \.hue : flags.contains(.shift) ? \.luminance : \.saturation
                self.pickDrag = (band, key, self.settings.colorAdjust?.bands[band]?[keyPath: key] ?? 0, self.lastPickDY)
                if self.showsColorMask { self.colorMask = .band(band) }
            case .newPoint:
                self.updateColorAdjust { $0.points.append(.picked(hue: picked.hue, chroma: picked.chroma, lightness: picked.lightness)) }
                self.selectedPoint = max(0, (self.settings.colorAdjust?.points.count ?? 1) - 1)
                self.colorPick = nil
            case .repick(let i):
                self.updateColorAdjust { c in
                    guard c.points.indices.contains(i) else { return }
                    c.points[i].hue = picked.hue
                    c.points[i].chroma = picked.chroma
                    c.points[i].lightness = picked.lightness
                    c.points[i].samples = [picked.sample]
                }
                self.colorPick = nil
            }
        }
    }

    /// 押したまま動かした(dy は押した所からの縦の移動。上が負)
    func colorPickDragged(dy: CGFloat) {
        lastPickDY = dy
        guard let d = pickDrag else { return }
        let v = min(max(d.start - Double(dy - d.startDY) / 2, ColorBandAdjust.range.lowerBound), ColorBandAdjust.range.upperBound)
        updateColorAdjust { c in
            var a = c.bands[d.band] ?? ColorBandAdjust()
            a[keyPath: d.key] = v.rounded()
            c.bands[d.band] = a
        }
    }

    func colorPickEnded() {
        pickDrag = nil
        colorMask = nil
    }

    // MARK: - 傾き補正とクロップ枠

    /// 傾き補正を始める前の枠(保存しない)。傾きを変えるたびにこの枠から合わせ直すので、
    /// 傾けてから戻すと元の大きさに戻る(縮めた結果を積み重ねると往復のたびに小さくなるため)。
    /// produced は直前に傾き補正で作った枠。今の枠がそれと違えば(枠を手で動かした・写真を切り替えた等)
    /// この記憶は使わず、今の枠を新しい基準にする。
    private var tiltBase: (url: URL, base: CropSettings, produced: CropSettings)?

    /// 傾き補正の角度を変える。枠は回転後の画像からはみ出す分だけ縮める(中心と比率は保つ)。
    func setTiltAngle(_ angle: Double) {
        guard let photo else { return }
        let base: CropSettings
        if let t = tiltBase, t.url == photo.url, t.produced == settings.crop {
            base = t.base
        } else {
            base = settings.crop ?? .full
        }
        var c = base
        c.angle = angle
        let fitted = c.fitted(imageAspect: photo.imageAspect)
        settings.crop = fitted
        tiltBase = (photo.url, base, fitted)
    }

    /// 比率を保ったまま、回転後の画像に収まる最大の大きさに広げる(位置はなるべく動かさない)
    func maximizeCrop() {
        guard let photo, let crop = settings.crop else { return }
        settings.crop = crop.maximized(imageAspect: photo.imageAspect)
    }

    // MARK: - 表示倍率

    /// 表示のしかた(ウインドウに合わせる / 決まった倍率)。写真を切り替えても保つ
    @Published var zoomMode: PreviewZoom.Mode = .fit
    /// 実際に表示している倍率(1 = 等倍)と、ウインドウに合わせたときの倍率。表示側が知らせる。0 = まだ分からない
    @Published private(set) var displayZoom: Double = 0
    @Published private(set) var fitZoom: Double = 0

    /// 拡大・縮小できる状態か(クロップ枠の調整中は「ウインドウに合わせる」に固定)
    var canZoom: Bool { photo != nil && !usesFitPreview }

    func zoomToFit() { zoomMode = .fit }
    func zoomToActualSize() { zoomMode = .scale(1) }
    func zoomIn() { zoomMode = .scale(PreviewZoom.zoomedIn(from: displayZoom > 0 ? displayZoom : fitZoom)) }
    func zoomOut() { zoomMode = PreviewZoom.zoomedOut(from: displayZoom, fitScale: fitZoom) }

    /// 表示側から、今の倍率を知らせてもらう。必要な描画解像度が変わったら描き直す
    func reportZoom(display: Double, fit: Double) {
        if displayZoom != display { displayZoom = display }
        if fitZoom != fit { fitZoom = fit }
        if photo != nil, !usesFitPreview, targetRenderScale != requestedRenderScale { requestRender() }
    }

    /// 写真全体を表示するときの描画解像度(長辺 previewLongEdge ピクセル)
    private var basePreviewScale: Double {
        guard let size = photo?.source.nativeSize else { return 1 }
        return Double(min(1, previewLongEdge / max(size.width, size.height, 1)))
    }

    /// 今の表示に必要な描画解像度。拡大して画面の解像度がプレビューを超えたら等倍で描く
    private var targetRenderScale: Double {
        usesFitPreview ? basePreviewScale
                   : PreviewZoom.renderScale(zoom: displayZoom, previewScale: basePreviewScale)
    }

    /// 最後に描画を頼んだ解像度
    private var requestedRenderScale: Double = 0

    /// プレビューの長辺ピクセル数(写真全体を表示するとき。大きいほど精細・遅い)
    private let previewLongEdge: CGFloat = 2400
    private let renderQueue = DispatchQueue(label: "Rawgenzo.render", qos: .userInitiated)
    private let ciContext = CIContext(options: [.cacheIntermediates: true])
    private let generation = Generation()
    private var saveTask: Task<Void, Never>?

    // MARK: - フォルダとファイル

    func chooseFolder() {
        afterViewUpdate { [weak self] in self?.runFolderPanel() }
    }

    private func runFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "開く"
        panel.message = "RAWファイルのあるフォルダを選んでください"
        if let folder { panel.directoryURL = folder }
        if panel.runModal() == .OK, let url = panel.url {
            load(folder: url)
        }
    }

    init() {
        agentLink.model = self
        agentHost.live = agentLink
        agentHost.onToolCall = { [weak self] caller, record in
            Task { @MainActor in self?.noteAgentCall(caller, record) }
        }
        updateAgentHosting()
        installOriginalKeys()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            // 終了時にソケットを片付ける(残っても次の起動で片付くが、rawdev mcp が無駄につなぎに来ないように)
            MainActor.assumeIsolated { self?.agentHost.stop() }
        }
        // 前回開いていたフォルダを開き直す
        if let path = AppConfigStore.shared.config.lastFolder {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                load(folder: URL(fileURLWithPath: path, isDirectory: true))
            }
        }
    }

    func load(folder url: URL) {
        guard saveOrConfirmDiscard(action: "フォルダを開く") else { return }
        do {
            files = try engine.listCandidates(in: url)
            folder = url
            AppConfigStore.shared.config.lastFolder = url.path
            selection = Set(files.prefix(1))
            open(files.first)   // 起動直後は onChange が呼ばれないので直接開く
            confirmedSelection = selection
        } catch {
            errorMessage = "フォルダを読めません: \(error.localizedDescription)"
        }
    }

    /// 一覧の選び方が変わったとき、編集する写真を決めて開く(決め方は EditingPhoto)
    func selectionChanged() {
        // 保存できなかったときのダイアログを出すことがあるので、GUI の更新が終わってから切り替える
        afterViewUpdate { [weak self] in self?.applySelection() }
    }

    private func applySelection() {
        guard open(EditingPhoto.choose(selected: selection, current: photo?.url, order: files)) else {
            selection = confirmedSelection   // 切り替えを取りやめたので、一覧の選択も前に戻す(複数選択も保つ)
            return
        }
        confirmedSelection = selection
    }

    /// 最後に写真を切り替えられたときの一覧の選択(切り替えを取りやめたときの戻り先)
    private var confirmedSelection: Set<URL> = []

    /// 今の写真の調整を保存する。保存できなければ、保存せずに進めるかを聞く。進めるなら true。
    /// 以前は保存の失敗を無視して切り替え、保存していない調整が次の写真の値で消えた(Codex のレビューで見つかった。2026-12-16)。
    /// 切り替えを止めるだけだと、書き込めないフォルダでは写真を替えられなくなる(同じレビュー)ので、利用者に選ばせる
    private func saveOrConfirmDiscard(action: String) -> Bool {
        guard !flushSave() else { return true }
        let reason = errorMessage
        errorMessage = nil   // 下のダイアログで知らせるので、ウインドウのエラー表示は出さない
        guard SaveFailureAlert.confirmDiscard(reason: reason, action: action) else { return false }
        if let photo { settings = photo.settings }   // 捨てた調整を「未保存」のまま残さない
        return true
    }

    /// 写真を開く。今の写真の調整を保存できず、利用者が切り替えを取りやめたら false
    @discardableResult func open(_ url: URL?) -> Bool {
        if let url, photo?.url == url { return true }   // 同じ写真を開き直さない
        guard saveOrConfirmDiscard(action: "切り替える") else { return false }
        guard let url else { photo = nil; preview = nil; return true }
        do {
            let p = try engine.open(url)
            endShowingOriginal()
            isCropping = false
            colorPick = nil
            colorMask = nil
            selectedPoint = 0
            photo = p
            settings = p.settings
            requestRender()
        } catch {
            photo = nil
            preview = nil
            errorMessage = "\(error)"
        }
        return true
    }

    // MARK: - 描画

    func requestRender() {
        guard let photo else { return }
        let gen = generation.next()
        let scale = targetRenderScale
        requestedRenderScale = scale
        // 編集前の表示中は、すべて初期値に戻した設定で描く(設定そのものは変えない)
        let original = showsOriginal
        let url = photo.url
        let options = RenderOptions(scale: scale, draft: false,
                                    cropMode: isCropping ? .rotateOnly : .apply,
                                    colorAdjustMask: original ? nil : colorMask)
        let settings = original ? photo.profile.initialSettings(for: photo.metadata) : self.settings
        let job = RenderJob(photo: photo, pipeline: engine.pipeline)
        let context = ciContext
        let generation = self.generation
        // 効く場所の表示(灰色の画像)はヒストグラムに数えない
        let countsHistogram = options.colorAdjustMask == nil
        // カーブがあるときは、カーブを外した画像を別に(長辺 512 で)数える。カーブ以外が前と同じなら数え直さない
        var curveInput = settings
        curveInput.toneCurve = nil
        let curveKey = CurveInputKey(url: photo.url, settings: curveInput)
        let countsCurveInput = !original && countsHistogram && settings.toneCurve != nil && curveInputKey != curveKey
        isRendering = true

        renderQueue.async { [weak self] in
            // 描画待ちの間に新しい要求が来ていたら、この要求は捨てる
            guard generation.isCurrent(gen) else { return }
            var result: Result<CGImage, Error>
            var histogram: Histogram?
            var curveHistogram: Histogram?
            do {
                let image = try job.pipeline.process(job.photo, settings: settings, options: options)
                let cs = CGColorSpace(name: CGColorSpace.displayP3)!
                guard let cg = context.createCGImage(image, from: image.extent,
                                                     format: .RGBA8, colorSpace: cs) else {
                    throw RAWError.renderFailed("プレビュー画像を作れません")
                }
                result = .success(cg)
                if countsHistogram { histogram = Histogram.compute(cg, colorSpace: cs) }
                if countsCurveInput,
                   let small = try? job.pipeline.processFitting(job.photo, settings: curveInput, longEdge: 512),
                   let smallCG = context.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: cs) {
                    curveHistogram = Histogram.compute(smallCG, step: 1, colorSpace: cs)
                }
            } catch {
                result = .failure(error)
            }
            Task { @MainActor [weak self] in
                guard let self, generation.isCurrent(gen) else { return }
                self.isRendering = false
                switch result {
                case .success(let cg):
                    self.previewRenderScale = scale
                    self.preview = cg
                    if let histogram {
                        self.histogram = histogram
                        // カーブが無ければ、表示している画像がそのままカーブの入力
                        if !original && settings.toneCurve == nil { self.curveInputHistogram = histogram; self.curveInputKey = nil }
                    }
                    if let curveHistogram { self.curveInputHistogram = curveHistogram; self.curveInputKey = curveKey }
                    if original { self.originalView = (url, scale, cg, histogram) }
                case .failure(let error): self.errorMessage = "\(error)"
                }
            }
        }
    }

    // MARK: - 編集前の表示

    /// 「/」を押している間、編集前(「すべて初期値に戻す」の後と同じ状態。切り抜き・傾きも外す)をプレビューに出す。
    /// 設定・保存・取り消しには触らない。クロップ枠の調整中・スポイト中は出さない
    @Published private(set) var showsOriginal = false
    /// 編集前を出す直前の表示。離したとき設定と倍率が同じなら、描き直さずにこれへ戻す
    private var editedView: (settings: DevelopSettings, scale: Double, image: CGImage, histogram: Histogram?)?
    /// 編集前の絵。同じ写真・同じ倍率なら、2 回目からは描かずに出す
    private var originalView: (url: URL, scale: Double, image: CGImage, histogram: Histogram?)?

    func setShowsOriginal(_ on: Bool) {
        guard on != showsOriginal else { return }
        if on {
            guard let photo, !usesFitPreview else { return }
            // 描画中なら今の絵は古いので覚えない(離したときに描き直す)
            editedView = isRendering ? nil : preview.map { (settings, previewRenderScale, $0, histogram) }
            showsOriginal = true
            if let o = originalView, o.url == photo.url, o.scale == targetRenderScale {
                showCached(o.image, scale: o.scale, histogram: o.histogram)
            } else {
                requestRender()
            }
        } else {
            showsOriginal = false
            if let e = editedView, e.settings == settings, e.scale == targetRenderScale {
                showCached(e.image, scale: e.scale, histogram: e.histogram)
            } else {
                requestRender()
            }
            editedView = nil
        }
    }

    /// 写真を替えたとき・クロップ枠の調整やスポイトを始めたときに編集前の表示をやめる(描き直しは呼んだ側が行う)
    private func endShowingOriginal() {
        showsOriginal = false
        editedView = nil
    }

    /// 覚えておいた絵を出す。描きかけの要求は捨てる
    private func showCached(_ image: CGImage, scale: Double, histogram: Histogram?) {
        _ = generation.next()
        isRendering = false
        requestedRenderScale = scale
        previewRenderScale = scale
        preview = image
        if let histogram { self.histogram = histogram }
    }

    /// 「/」の押す・離すを受ける。押したまま別のアプリ・ウインドウへ移ると離したことが届かないので、そのときもやめる
    private func installOriginalKeys() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            guard let self, e.charactersIgnoringModifiers == "/" else { return e }
            let isUp = e.type == .keyUp, isRepeat = e.isARepeat
            // 入力欄に打っているとき・⌘ などと一緒のときは文字・ショートカットとして渡す
            let passes = e.window?.firstResponder is NSText
                || !e.modifierFlags.intersection([.command, .control, .option]).isEmpty
            let consumed = MainActor.assumeIsolated { () -> Bool in
                if isUp {
                    guard self.showsOriginal else { return false }
                    self.setShowsOriginal(false)
                    return true
                }
                if passes { return false }
                if !isRepeat { self.setShowsOriginal(true) }
                return true
            }
            return consumed ? nil : e
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setShowsOriginal(false) }
            }
        }
    }

    // MARK: - 保存

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
    }

    /// 編集中の設定をサイドカーに保存する。保存できたか(保存するものが無かったときも true)を返す
    @discardableResult
    func flushSave() -> Bool {
        saveTask?.cancel()
        guard let photo, photo.settings != settings else { return true }
        // 書けてから保存済みにする。先に photo.settings を変えると、書けなかったときも保存済みに見え、
        // 次の保存が試されなかった(Codex の指摘。2026-12-16)
        let saved = photo.settings
        photo.settings = settings
        do {
            try engine.save(photo)
            // 人がこの写真を変えたことを AI の操作面に記録する(AI の取り消しが人の変更を消さないように)。
            // AI の変更はここを通らない(applyAgentSettings で保存済みとして扱う)
            if agentHost.isRunning { agentHost.noteHumanChange(photo.url) }
            return true
        } catch {
            photo.settings = saved
            errorMessage = "設定を保存できません: \(error.localizedDescription)"
            return false
        }
    }

    func resetAll() {
        guard let photo else { return }
        settings = photo.profile.initialSettings(for: photo.metadata)
    }

    // MARK: - 書き出し

    /// 直前に書き出したファイル(プレビュー下部に知らせを出す)
    @Published private(set) var lastExported: URL?
    @Published private(set) var isExporting = false

    /// 設定に従って書き出す。
    /// - forceDialog: 設定に関わらず保存ダイアログを出す(⇧⌘E)
    func exportCurrent(forceDialog: Bool = false) {
        guard let photo, !isExporting, !batchExport.isRunning else { return }
        flushSave()

        let prefs = AppConfigStore.shared.config.export
        let template = prefs.template
        if let error = template.validate() {
            errorMessage = "ファイル名テンプレートに誤りがあります: \(error)\n設定の「書き出し」で直してください。"
            return
        }

        let settings = self.settings
        let sequence = prefs.nextSequence
        let job = RenderJob(photo: photo, pipeline: engine.pipeline)
        let looks = engine.looks
        isExporting = true

        // 画像の組み立て(デコーダはプレビューと同じキューでしか触らない)
        renderQueue.async { [weak self] in
            let photo = job.photo
            do {
                let prepared = try PreparedExport.make(
                    photo: photo, settings: settings, pipeline: job.pipeline, looks: looks,
                    template: template, format: prefs.exportFormat, sequence: sequence)
                Task { @MainActor [weak self] in
                    self?.chooseDestinationAndWrite(photo: photo, image: prepared.image, baseName: prepared.baseName,
                                                    format: prepared.format, prefs: prefs, sequence: sequence,
                                                    forceDialog: forceDialog)
                }
            } catch {
                let message = "書き出しに失敗しました: \(error)"
                Task { @MainActor [weak self] in
                    self?.isExporting = false
                    self?.errorMessage = message
                }
            }
        }
    }

    private func chooseDestinationAndWrite(photo: Photo, image: CIImage, baseName: String,
                                           format: Exporter.Format, prefs: ExportPreferences,
                                           sequence: Int, forceDialog: Bool) {
        let directory = prefs.directory(for: photo.url)
        let destination: URL

        if prefs.showDialog || forceDialog {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = baseName + "." + format.fileExtension
            // まだ無いサブフォルダは作らず、一番近い既存のフォルダを開く
            var dir = directory
            while !FileManager.default.fileExists(atPath: dir.path), dir.pathComponents.count > 1 {
                dir = dir.deletingLastPathComponent()
            }
            panel.directoryURL = dir
            panel.message = format == .heifHDR
                ? "HDR出力がオンなので10bit HEIF (HLG) で書き出します"
                : "\(format.fileExtension.uppercased()) で書き出します"
            guard panel.runModal() == .OK, let url = panel.url else {
                isExporting = false
                return
            }
            destination = url
        } else {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                isExporting = false
                errorMessage = "書き出し先のフォルダを作れません: \(directory.path)\n\(error.localizedDescription)"
                return
            }
            destination = ExportPreferences.resolve(directory: directory, baseName: baseName,
                                                    fileExtension: format.fileExtension,
                                                    policy: prefs.conflictPolicy)
        }

        // 保存先と連番を記憶(config.json に保存される)
        let store = AppConfigStore.shared
        store.config.export.lastDirectory = destination.deletingLastPathComponent().path
        if prefs.template.usesSequence {
            store.config.export.nextSequence = sequence + 1
        }

        let colorSpace = prefs.outputColorSpace
        let quality = prefs.quality
        renderQueue.async { [weak self] in
            do {
                try Exporter().write(image, to: destination, format: format,
                                     colorSpace: colorSpace, quality: quality)
                Task { @MainActor [weak self] in
                    self?.isExporting = false
                    self?.lastExported = destination
                }
            } catch {
                let message = "書き出しに失敗しました: \(error)"
                Task { @MainActor [weak self] in
                    self?.isExporting = false
                    self?.errorMessage = message
                }
            }
        }
    }

    func dismissExportNotice() { lastExported = nil }

    /// 一覧で選んだ写真をまとめて書き出す(BatchExportController)
    private(set) lazy var batchExport = BatchExportController(model: self)

    /// プレビューと同じ直列のキューで実行する(RAWSource に触ってよいのはこのキューだけ)
    func enqueueRender(_ work: @escaping () -> Void) {
        renderQueue.async(execute: work)
    }

    // MARK: - AI からの操作(rawdev mcp の中継を受ける)

    let agentHost = RawgenzoAgentHost()
    private let agentLink = AgentLiveLink()
    /// 受け付けの状態(設定画面に出す)
    @Published private(set) var agentStatus = "オフ"
    /// AI の操作の知らせ(プレビュー上部)
    @Published private(set) var agentActivity: AgentActivity?
    /// AI が直前に変えたパラメータ(調整パネルで強調する。ParameterCatalog の id と、"crop" "look" "lens" など)
    @Published private(set) var agentHighlights: Set<String> = []
    private var highlightToken = 0

    /// 設定に合わせて受け付けを始める・止める
    func updateAgentHosting() {
        let enabled = AppConfigStore.shared.config.agent.enabled
        if enabled, !agentHost.isRunning {
            do {
                try agentHost.start()
                agentStatus = "受け付け中"
            } catch {
                agentStatus = "開始できません: \(error)"
            }
        } else if !enabled, agentHost.isRunning {
            agentHost.stop()
            agentStatus = "オフ"
        } else if !enabled {
            agentStatus = "オフ"
        }
    }

    private func isOpen(_ url: URL) -> Bool {
        photo?.url.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// AI に見せる、ユーザが今見ているもの
    func viewStateForAgent() -> AppViewState {
        let fits: Bool
        if case .fit = zoomMode { fits = true } else { fits = false }
        return AppViewState(folder: folder, openPhoto: photo?.url, zoom: displayZoom > 0 ? displayZoom : nil,
                            fitsWindow: fits, isCropping: isCropping)
    }

    /// AI が読む設定: 開いている写真なら、まだ保存していない変更を含む編集中の値
    func liveSettingsForAgent(_ url: URL) -> DevelopSettings? {
        isOpen(url) ? settings : nil
    }

    /// AI の変更を編集中の設定に反映する。保存済みとして扱い(サイドカーは AI の側が書く)、自動保存で書き直さない
    func applyAgentSettings(_ new: DevelopSettings, for url: URL, origin: ChangeOrigin?) -> Bool {
        guard isOpen(url), let photo else { return false }
        var changed = Set(ParameterCatalog.all.filter { $0.storedValue(settings) != $0.storedValue(new) }.map(\.id))
        // 切り抜きは、変わった部分の欄だけを強調する(枠だけ変えたのに傾き補正まで光ると、値が変わったように見える)
        let (oldCrop, newCrop) = (settings.crop ?? .full, new.crop ?? .full)
        if (oldCrop.x, oldCrop.y, oldCrop.width, oldCrop.height) != (newCrop.x, newCrop.y, newCrop.width, newCrop.height) {
            changed.insert("crop.frame")
        }
        if oldCrop.aspect != newCrop.aspect { changed.insert("crop.aspect") }
        if oldCrop.angle != newCrop.angle { changed.insert("crop.angle") }
        if settings.look?.id != new.look?.id { changed.insert("look.style") }
        if let a = settings.look, let b = new.look, a.id == b.id, a.strength != b.strength { changed.insert("look.strength") }
        // レンズ補正は、実際に掛かる補正が変わった項目だけ(カメラ設定に従う ⇔ 同じ値の指定、は光らせない)
        let (oldLens, newLens) = (photo.effectiveLensSettings(settings), photo.effectiveLensSettings(new))
        if oldLens?.vignetting != newLens?.vignetting { changed.insert("lens.vignetting") }
        if oldLens?.distortion != newLens?.distortion { changed.insert("lens.distortion") }
        if oldLens?.chromaticAberration != newLens?.chromaticAberration { changed.insert("lens.chromaticAberration") }
        if settings.hdr.extendedOutput != new.hdr.extendedOutput { changed.insert("hdr.extendedOutput") }
        if settings.colorAdjust != new.colorAdjust { changed.insert("colorAdjust") }
        if settings.toneCurve != new.toneCurve { changed.insert("toneCurve") }
        photo.settings = new
        settings = new
        highlight(changed)
        if let origin {
            let who = origin.caller.id.replacingOccurrences(of: "mcp:", with: "")
            let what = origin.task.map { "「\($0)」" } ?? ""
            agentActivity = AgentActivity(message: origin.isUndo ? "AI(\(who))が\(what)の変更を取り消しました"
                                                                 : "AI(\(who))が\(what)この写真を変更しました",
                                          date: Date())
        }
        return true
    }

    private func highlight(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        agentHighlights = ids
        highlightToken += 1
        let token = highlightToken
        Task { @MainActor [weak self] in
            // 4 秒では「あっと思ったときには消えていた」(オーナー)ので 7 秒
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard let self, self.highlightToken == token else { return }
            self.agentHighlights = []
        }
    }

    /// AI が道具を呼んだ(開いていない写真の操作や、読むだけの操作も知らせる)
    private func noteAgentCall(_ caller: Caller, _ r: MCPServer.CallRecord) {
        // 開いている写真を変えたときは applyAgentSettings が詳しい知らせを出しているので、上書きしない
        if let a = agentActivity, Date().timeIntervalSince(a.date) < 1 { return }
        let who = caller.id.replacingOccurrences(of: "mcp:", with: "")
        let task = r.arguments["task"]?.stringValue.map { "「\($0)」" } ?? ""
        let what: String
        switch r.tool {
        case "get_app_state": what = "、開いている写真を確かめています"
        case "list_photos", "get_photo": what = "写真の情報を見ています"
        case "get_stats": what = "現像結果の統計を見ています"
        case "get_preview": what = "縮小画像を見ています"
        case "recent_operations": what = "操作の履歴を見ています"
        case "adjust": what = "\(task)写真の調整を変更しました"
        case "solve_exposure": what = "\(task)明るさを合わせました"
        case "undo": what = "変更を取り消しました"
        case "set_crop": what = "\(task)切り抜きを変更しました"
        case "list_looks": what = "ルックの一覧を見ています"
        case "set_look": what = "\(task)ルックを変更しました"
        case "set_lens_correction": what = "\(task)レンズ補正を変更しました"
        case "set_hdr_output": what = "\(task)HDR 出力を変更しました"
        case "reset_settings": what = "\(task)設定を初期値に戻しました"
        case "adjust_colors", "set_color_point": what = "\(task)色別補正を変更しました"
        case "set_tone_curve": what = "\(task)トーンカーブを変更しました"
        // 文言を登録していない道具は、道具の名前だけを出す。以前は「写真を変更しました」にしていて、
        // 読むだけの get_app_state でもそう出た(オーナーの指摘)。登録を忘れても「変更した」と誤って言わないようにする
        default: what = "\(task) \(r.tool) を使いました"
        }
        agentActivity = AgentActivity(message: "AI(\(who))が\(what)\(r.isError ? "(失敗)" : "")", date: Date())
    }

    func dismissAgentActivity() { agentActivity = nil }
}
