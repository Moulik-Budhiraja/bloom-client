import Accelerate
import SwiftUI
import UIKit

/// The art behind a title's page, drawn ahead of time at a few strengths of blur. While the page scrolls the screen only has to fade
/// from one finished picture to the next, where blurring everything again for every frame took more than an older phone has.
/// It's made to look exactly as the system's own frosted material does over the same art.
struct ArtDrawing: Sendable {
    /// The whole screen, in points.
    let screen: CGSize
    /// The part of it that the sharp art fills, from the top.
    let art: CGSize
    /// Whether the art ends before the screen does, and carries on as frost.
    let isTall: Bool

    /// How far into the details each picture is for.
    static let steps = [0.12, 0.3, 0.55, 1]
    /// How strongly the frost blurs, in points, and how strongly the art itself is blurred at the end.
    private static let frost: CGFloat = 31, most: CGFloat = 26

    // MARK: Small pictures

    private struct Bitmap {
        let width: Int, height: Int
        var pixels: [UInt8]

        init(width: Int, height: Int, draw: (CGContext) -> Void) {
            self.width = max(1, width)
            self.height = max(1, height)
            pixels = [UInt8](repeating: 0, count: self.width * self.height * 4)
            pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: self.width, height: self.height, bitsPerComponent: 8, bytesPerRow: self.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                context.interpolationQuality = .medium
                draw(context)
            }
        }

        var image: CGImage? {
            CGDataProvider(data: Data(pixels) as CFData).flatMap {
                CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
        }

        /// Three passes of a box come as close to a real blur as an eye can tell.
        mutating func blur(_ radius: CGFloat) {
            var box = UInt32((Double(radius) * 3 * (2 * Double.pi).squareRoot() / 4 + 0.5).rounded(.down))
            guard box > 1 else { return }
            box |= 1
            var other = [UInt8](repeating: 0, count: pixels.count)
            let (width, height) = (vImagePixelCount(width), vImagePixelCount(height)), bytes = self.width * 4
            pixels.withUnsafeMutableBytes { a in
                other.withUnsafeMutableBytes { b in
                    var from = vImage_Buffer(data: a.baseAddress, height: height, width: width, rowBytes: bytes), to = vImage_Buffer(data: b.baseAddress, height: height, width: width, rowBytes: bytes)
                    for _ in 0 ..< 3 {
                        vImageBoxConvolve_ARGB8888(&from, &to, nil, 0, 0, box, box, nil, vImage_Flags(kvImageEdgeExtend))
                        swap(&from, &to)
                    }
                    if from.data != a.baseAddress { memcpy(a.baseAddress!, b.baseAddress!, a.count) }
                }
            }
        }

        /// What the system's dark material does to the colours behind it.
        mutating func tone() {
            for index in stride(from: 0, to: pixels.count, by: 4) {
                let r = Float(pixels[index]), g = Float(pixels[index + 1]), b = Float(pixels[index + 2]), light = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let base = ArtDrawing.curve[Int(light)] - 0.375 * light
                pixels[index] = UInt8(min(255, max(0, base + 0.375 * r)))
                pixels[index + 1] = UInt8(min(255, max(0, base + 0.375 * g)))
                pixels[index + 2] = UInt8(min(255, max(0, base + 0.375 * b)))
            }
        }
    }

    private static let curve: [Float] = {
        let points: [(Float, Float)] = [(0, 31), (18, 39), (54, 50), (64, 53), (128, 64), (182, 71), (256, 83)]
        return (0 ... 255).map { value in
            let x = Float(value), next = points.firstIndex { $0.0 > x } ?? points.count - 1, a = points[next - 1], b = points[next]
            return a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0)
        }
    }()

    /// The art filling a frame at the top of a picture, cut off evenly at its sides.
    private func filled(_ image: CGImage, _ frame: CGSize, _ scale: CGFloat, stretched: Bool) -> Bitmap {
        let width = (frame.width * scale).rounded(), height = (frame.height * scale).rounded()
        // A blurred preview is square, whatever shape its picture has.
        let ratio = stretched ? 16 / 9 : CGFloat(image.width) / CGFloat(max(1, image.height))
        let wide = max(width, height * ratio), high = wide / ratio
        return Bitmap(width: Int(width), height: Int(height)) { $0.draw(image, in: CGRect(x: (width - wide) / 2, y: (height - high) / 2, width: wide, height: high)) }
    }

    private func frosted(_ image: CGImage, _ frame: CGSize, _ scale: CGFloat, stretched: Bool) -> Bitmap {
        var map = filled(image, frame, scale, stretched: stretched)
        map.tone()
        map.blur(Self.frost * scale)
        return map
    }

    /// How much of the frost shows at a height, from 0 to 1, when the page has scrolled that far.
    func frost(at y: CGFloat, _ amount: Double) -> Double {
        if isTall {
            let t = min(1, max(0, Double(y / art.height) - 0.52) / 0.48), eased = t * t * t * (t * (t * 6 - 15) + 10)
            return y >= art.height ? 1 : 1 - (1 - eased) * (1 - amount)
        }
        let start = 0.3 * (1 - amount), way = Double(y / screen.height)
        return start >= 1 || way <= start ? amount : amount + (1 - amount) * (way - start) / (1 - start)
    }

    // MARK: What goes on the screen

    /// Lies over the sharp art: nothing at the top, frost at the bottom.
    func veil(_ image: CGImage, stretched: Bool) -> CGImage? {
        let scale: CGFloat = 0.2
        var map = frosted(image, screen, scale, stretched: stretched)
        for row in 0 ..< map.height {
            let share = frost(at: (CGFloat(row) + 0.5) / scale, 0)
            for index in row * map.width * 4 ..< (row + 1) * map.width * 4 { map.pixels[index] = UInt8((Double(map.pixels[index]) * share).rounded()) }
        }
        return map.image
    }

    /// The whole screen as it looks when the page has scrolled that far.
    func step(_ amount: Double, _ image: CGImage, stretched: Bool) -> CGImage? {
        let frost = frosted(image, screen, 0.2, stretched: stretched)
        guard amount < 1, let under = frost.image else { return frost.image }
        let radius = Self.most * amount, scale = min(1, max(0.2, 4 / radius))
        var sharp = filled(image, art, scale, stretched: stretched)
        sharp.blur(radius * scale)
        var map = Bitmap(width: Int((screen.width * scale).rounded()), height: Int((screen.height * scale).rounded())) { context in
            context.draw(under, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        }
        for row in 0 ..< min(map.height, sharp.height) {
            let share = Float(self.frost(at: (CGFloat(row) + 0.5) / scale, amount))
            for column in 0 ..< min(map.width, sharp.width) {
                let to = (row * map.width + column) * 4, from = (row * sharp.width + column) * 4
                for channel in 0 ..< 3 { map.pixels[to + channel] = UInt8(Float(map.pixels[to + channel]) * share + Float(sharp.pixels[from + channel]) * (1 - share)) }
            }
        }
        return map.image
    }

    /// The part of the art that can be seen, no bigger than the screen can show.
    func cropped(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let ratio = CGFloat(image.width) / CGFloat(max(1, image.height)), wanted = art.width / art.height
        let part = ratio > wanted ? CGSize(width: CGFloat(image.height) * wanted, height: CGFloat(image.height)) : CGSize(width: CGFloat(image.width), height: CGFloat(image.width) / wanted)
        let area = CGRect(x: (CGFloat(image.width) - part.width) / 2, y: (CGFloat(image.height) - part.height) / 2, width: part.width, height: part.height)
        guard let seen = image.cropping(to: area) else { return image }
        let shrink = min(1, art.width * scale / part.width), size = CGSize(width: (part.width * shrink).rounded(), height: (part.height * shrink).rounded())
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return seen }
        context.interpolationQuality = .high
        context.draw(seen, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}

/// The finished pictures of one page, for the backdrop itself and for the strip that text goes under at the top.
@MainActor
final class ArtModel {
    fileprivate(set) var art: CGImage?
    fileprivate(set) var isPreview = false
    fileprivate(set) var veil: CGImage?
    fileprivate(set) var steps: [CGImage?] = []
    fileprivate var stages: [Weak] = []
    fileprivate struct Weak { weak var stage: ArtStage? }
    private(set) var drawing: ArtDrawing?
    private var url: URL?
    private var task: Task<Void, Never>?
    /// Whether the page is in front and has come to rest. That often happens while the small picture is still on its way, so the task looks here once it's in.
    private var isSettled = false
    /// Whether the whole picture is only waiting for the connection.
    private var isWaiting = false

    /// Shows whatever is here already in the page's first frame, and the rest as it comes.
    func show(_ url: URL, first: URL?, hash: String?, drawing: ArtDrawing, isCovered: Bool, isSettled: Bool, failed: @escaping (URL) -> Void) {
        settle(isSettled)
        let isSame = self.url.map { ImageLoader.isSame($0, url) } == true && self.drawing.map { $0.screen == drawing.screen && $0.art == drawing.art } == true
        // The small one came after all while the whole one was waited for, or it can be had at another address now. Without a connection it isn't waited for.
        if isSame, isWaiting, art == nil || isPreview, self.url != url || first.flatMap(ImageLoader.cached) != nil { stop() }
        if isSame { self.url = url }
        if isSame, task != nil || !isSettled { return }
        if !isSame {
            stop()
            self.url = url
            self.drawing = drawing
            steps = []
            if let ready = ImageLoader.cached(url) ?? first.flatMap(ImageLoader.cached) { begin(ready, isPreview: false) }
            else if let hash, let blurred = BlurHash.image(hash) { begin(blurred, isPreview: true) }
            // What's on the screen stays there until the new one is in, but it's of another title or cut to another shape, so nothing is made from it.
            else { art = nil }
        }
        guard task == nil else { return }
        let scale = UIScreen.main.scale
        task = Task { [weak self] in
            if self?.art == nil || self?.isPreview == true, ImageLoader.cached(url) == nil, let first, let image = await ImageLoader.shared.image(first), !Task.isCancelled {
                Stopwatch.note("small picture")
                self?.begin(image, isPreview: false)
                self?.changed(fades: true)
            }
            guard !Task.isCancelled else { return }
            if let image = self?.art, self?.isPreview == false {
                let made = await Task.detached(priority: .userInitiated) { ArtDrawing.steps.map { drawing.step($0, image, stretched: false) } }.value
                guard !Task.isCancelled else { return }
                self?.steps = made
                self?.changed(fades: false)
            }
            guard self?.isSettled == true else { self?.task = nil; return }
            if isCovered, self?.steps.isEmpty == false { return }
            let whole = await ImageLoader.shared.image(url) { [weak self] in
                guard let self else { return }
                isWaiting = true
                // Another page may have come over this one meanwhile.
                settle(self.isSettled)
            }
            guard !Task.isCancelled, let self else { return }
            isWaiting = false
            guard let whole else {
                // The small one stays, and the whole one gets another try when the page is next in front, or when the server is reached at another address.
                task = nil
                if art == nil || isPreview { failed(url) }
                return
            }
            Stopwatch.note("backdrop")
            let fresh = steps.isEmpty
            let made = await Task.detached(priority: .userInitiated) { (drawing.cropped(whole, scale: scale), fresh ? drawing.veil(whole, stretched: false) : nil, fresh ? ArtDrawing.steps.map { drawing.step($0, whole, stretched: false) } : []) }.value
            guard !Task.isCancelled else { return }
            art = made.0
            isPreview = false
            if fresh { veil = made.1; steps = made.2 }
            // The small one was soft, and turning sharp all at once is seen.
            changed(fades: true)
        }
    }

    /// Says whether the page is in front and has come to rest. By the time the connection is back, a film or another title that's over it needs that, so the whole picture isn't waited for then.
    /// It's asked for again when the page is next in front.
    func settle(_ on: Bool) {
        isSettled = on
        if !on, isWaiting { stop() }
    }

    private func stop() {
        task?.cancel()
        task = nil
        isWaiting = false
    }

    /// Without a connection the art would be waited for long after the page is gone.
    deinit { task?.cancel() }

    private func begin(_ image: CGImage, isPreview: Bool) {
        art = image
        self.isPreview = isPreview
        veil = drawing?.veil(image, stretched: isPreview)
    }

    private func changed(fades: Bool) { for entry in stages { entry.stage?.refresh(fades: fades) } }
}

/// Shows the art at the strength of blur that belongs to how far the page has scrolled.
final class ArtStage: UIView {
    private let art = CALayer(), veil = CALayer()
    private let steps = ArtDrawing.steps.map { _ in CALayer() }
    private let model: ArtModel
    /// Only the top of it, which fades out downwards and lies over what scrolls.
    private let strip: CGFloat?
    private let edge = CAGradientLayer()
    var amount = 0.0 { didSet { if amount != oldValue { mix() } } }

    /// Covered in frost from the start.
    private let isCovered: Bool

    init(_ model: ArtModel, strip: CGFloat? = nil, isCovered: Bool = false) {
        self.isCovered = isCovered
        self.model = model
        self.strip = strip
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        art.masksToBounds = true
        for one in [art, veil] + steps { layer.addSublayer(one) }
        if let strip {
            edge.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
            edge.locations = [0, NSNumber(value: Double((strip - 56) / strip)), 1]
            layer.mask = edge
        }
        model.stages.removeAll { $0.stage == nil }
        model.stages.append(.init(stage: self))
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    func refresh(fades: Bool) {
        if fades, window != nil { layer.fadeOver() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        art.contentsGravity = model.isPreview ? .resize : .resizeAspectFill
        art.contents = model.art
        veil.contents = model.veil
        for (layer, image) in zip(steps, model.steps) { layer.contents = image }
        CATransaction.commit()
        mix()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let drawing = model.drawing else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        art.frame = CGRect(origin: .zero, size: drawing.art)
        for one in [veil] + steps { one.frame = CGRect(origin: .zero, size: drawing.screen) }
        edge.frame = bounds
        CATransaction.commit()
    }

    /// Each picture fades in over the one before it, and what's fully covered isn't drawn.
    private func mix() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if strip != nil {
            let shown = Float(min(1, amount * 8))
            layer.opacity = shown
            layer.isHidden = shown == 0
        }
        let amount = self.isCovered ? 1 : amount
        var isCovered = false
        for index in steps.indices.reversed() {
            let from = index == 0 ? 0 : ArtDrawing.steps[index - 1], share = min(1, max(0, (amount - from) / (ArtDrawing.steps[index] - from)))
            let isDrawn = share > 0 && !isCovered && steps[index].contents != nil
            steps[index].isHidden = !isDrawn
            steps[index].opacity = Float(share)
            if isDrawn, share >= 1 { isCovered = true }
        }
        art.isHidden = isCovered
        veil.isHidden = isCovered
    }
}

/// The stage as a part of a SwiftUI page. It follows the scrolling by itself, so nothing else has to.
struct ArtView: UIViewRepresentable {
    let model: ArtModel
    let frost: Frost
    var isCovered = false
    var strip: CGFloat?

    func makeUIView(context _: Context) -> ArtStage {
        let stage = ArtStage(model, strip: strip, isCovered: isCovered)
        stage.amount = frost.amount
        stage.refresh(fades: false)
        frost.follow { [weak stage] in stage?.amount = $0; return stage != nil }
        return stage
    }

    func updateUIView(_ stage: ArtStage, context _: Context) { stage.setNeedsLayout() }
}
