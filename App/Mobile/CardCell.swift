import SwiftUI
import UIKit

/// Everything a card shows, worked out before it's drawn, so that one that hasn't changed isn't touched.
struct CardFace: Equatable {
    var title: String
    var second: String
    var overview: String?
    var url: URL?
    var hash: String?
    /// What stands in for a picture that isn't there.
    var symbol: String
    var number: String?
    var isFitted = false
    var isRound = false
    var isFromTop = false
    var plays = false
    var progress: Double?
    var isWatched = false
    var isComing = false
    var isRecording = false
    /// How far along something is that isn't in the library.
    var mark: CardMark?
    var isCurrent = false
    var isDim = false
    /// What the card at the end of a row says.
    var more: String?
    /// Nothing while nothing is being selected.
    var isSelected: Bool?

    @MainActor init(_ card: Card, _ model: AppModel, _ metrics: Metrics) {
        let item = card.item, shape = card.shape ?? Artwork.shape(item)
        title = card.name
        second = card.second
        overview = card.overview
        url = card.url(model, metrics)
        hash = Artwork.hash(item, shape)
        symbol = ArtworkFallback.symbol(item)
        number = item.isChannel ? item.number ?? item.channelNumber : nil
        isFitted = item.isChannel
        isRound = item.type == "MusicArtist"
        isFromTop = card.isFromTop
        plays = card.plays
        progress = item.isAudio ? nil : model.progress(item)
        isWatched = card.isMarkedWatched(model)
        isComing = Downloads.shared.isComing(item.id)
        isRecording = card.isRecording
        mark = card.mark(model)
        isCurrent = card.isCurrent
        isDim = card.isDim
        if card.isMore { more = item.title; url = nil }
        isSelected = model.selection.isEmpty || !card.canSelect ? nil : card.isSelected(model)
    }
}

/// How big everything on the cards of one list is.
struct CardSize: Equatable {
    var width: CGFloat
    var ratio: CGFloat
    var text: CGFloat
    var hasName: Bool
    var hasOverview: Bool

    var picture: CGFloat { (width / ratio).rounded() }
    private var line: CGFloat { (Font.platformUI(text, 600).lineHeight * 3).rounded(.up) / 3 }
    /// The whole card, with the name under its picture.
    var height: CGFloat { picture + (hasName ? 12 + line + (hasOverview ? 6 + 2 * line + 2 : 2 + line) : 0) }
    var titleTop: CGFloat { picture + 12 }
    var secondTop: CGFloat { titleTop + line + (hasOverview ? 6 : 2) }
    var titleHeight: CGFloat { line }
    var secondHeight: CGFloat { hasOverview ? 2 * line + 2 : line }

    @MainActor init(_ card: Card?, shape: Artwork.Shape = .poster, width: CGFloat, _ model: AppModel, _ metrics: Metrics) {
        let shape = card?.shape ?? card.map { Artwork.shape($0.item) } ?? shape
        self.width = width
        ratio = shape.ratio
        text = metrics.body
        hasName = card?.showsName(model) ?? (model.preferences.showsNames || shape != .poster)
        hasOverview = card?.overview != nil
    }
}

extension UIColor {
    static let ink = UIColor(Theme.ink)
    static let darkInk = UIColor(Theme.darkInk)
}

/// A card made of as few layers as it takes, none of which needs a pass of its own to be drawn.
final class CardCell: UICollectionViewCell {
    private let art = UIView()
    private let picture = CALayer()
    private let shade = CALayer()
    private let title = UILabel()
    private let second = UILabel()
    private var logo: CALayer?
    private var symbol: UIImageView?
    private var number: UILabel?
    private var play: UIImageView?
    private var track: CALayer?
    private var filled: CALayer?
    private var badge: UIImageView?
    private var spinner: CAShapeLayer?
    private var mark: UIImageView?
    private var ring: CALayer?
    private var more: UIStackView?

    private(set) var face: CardFace?
    private var size: CardSize?
    private var isOnArt = false
    private var shown: URL?
    /// Holds a place for a title that's still on its way.
    private var isEmpty = false
    private var fetch: Task<Void, Never>?
    private var needsPicture = false
    /// A page can stay in the window behind another page or the player.
    var isInView = false {
        didSet { if isInView != oldValue { waitForPicture() } }
    }
    private(set) var touch = CGPoint.zero
    var hovered: ((Bool) -> Void)?
    var pressed: (() -> Void)?
    var activated: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(art)
        art.isUserInteractionEnabled = false
        picture.backgroundColor = UIColor(white: 0.13, alpha: 1).cgColor
        picture.masksToBounds = true
        picture.cornerCurve = .continuous
        picture.contentsGravity = .resize
        shade.contents = Self.shadeImage
        shade.cornerCurve = .continuous
        shade.masksToBounds = true
        shade.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        art.layer.addSublayer(picture)
        art.layer.addSublayer(shade)
        for label in [title, second] { contentView.addSubview(label); label.isUserInteractionEnabled = false }
        title.textColor = .ink
        isAccessibilityElement = true
        accessibilityTraits = .button
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    /// Without a connection the picture would be waited for long after the page is gone.
    deinit { fetch?.cancel() }

    // MARK: What it shows

    func show(_ face: CardFace?, _ size: CardSize, isOnArt: Bool, fades: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let isResized = self.size != size
        if isResized || self.isOnArt != isOnArt {
            self.size = size
            self.isOnArt = isOnArt
            title.font = Font.platformUI(size.text, 600)
            second.font = Font.platformUI(size.text, 500)
            second.textColor = UIColor(isOnArt ? Theme.softOnArt : Theme.soft)
            title.isHidden = !size.hasName
            second.isHidden = !size.hasName
        }
        guard isResized || self.face != face else { return }
        let before = self.face
        self.face = face
        guard let face else { return empty(size) }
        // A title that has come in, or one that was watched or chosen while it's on the screen.
        if window != nil, isEmpty || before.map({ fades || $0.url == face.url }) == true { contentView.layer.fadeOver() }
        isEmpty = false
        art.alpha = 1
        contentView.alpha = face.isDim ? 0.5 : 1
        if title.text != face.title { title.text = face.title }
        if let overview = face.overview {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2
            style.lineBreakMode = .byTruncatingTail
            second.numberOfLines = 2
            second.attributedText = NSAttributedString(string: overview.replacingOccurrences(of: "\n", with: " "), attributes: [.paragraphStyle: style])
        } else {
            second.numberOfLines = 1
            if second.text != face.second { second.text = face.second }
        }
        shade.isHidden = !face.plays
        if face.plays, play == nil { play = add(UIImageView(image: Self.playImage)) }
        play?.isHidden = !face.plays
        show(progress: face.progress)
        show(badge: face)
        show(selection: face)
        show(more: face.more, size)
        picture.backgroundColor = face.more == nil ? UIColor(white: 0.13, alpha: 1).cgColor : UIColor(white: 1, alpha: 0.06).cgColor
        accessibilityLabel = [face.more ?? face.title, face.overview ?? face.second].filter { !$0.isEmpty }.joined(separator: ", ")
        accessibilityHint = face.plays ? "Plays" : "Opens"
        accessibilityValue = face.mark != nil ? face.mark?.label : face.isWatched ? "Watched" : face.progress.map { "\(Int($0 * 100)) percent watched" }
        accessibilityTraits = face.isSelected == true || face.isCurrent ? [.button, .selected] : .button
        if before?.url != face.url || before == nil || shown == nil { load(face) }
        setNeedsLayout()
    }

    /// A place whose title is still on its way.
    private func empty(_ size: CardSize) {
        isEmpty = true
        stopWaiting()
        needsPicture = false
        shown = nil
        picture.contents = nil
        logo?.contents = nil
        picture.backgroundColor = UIColor(white: 1, alpha: 0.055).cgColor
        title.text = nil
        second.attributedText = nil
        second.text = nil
        shade.isHidden = true
        for view in [symbol, number, play, badge, mark, more] as [UIView?] { view?.isHidden = true }
        for layer in [track, filled, spinner, ring] as [CALayer?] { layer?.isHidden = true }
        accessibilityLabel = nil
        setNeedsLayout()
    }

    private func show(more text: String?, _ size: CardSize) {
        if let text, more == nil {
            let arrow = UIImageView(image: UIImage(systemName: "arrow.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold))), label = UILabel()
            arrow.tintColor = .ink
            label.text = text
            label.textColor = .ink
            label.font = Font.platformUI(size.text * 1.05, 600)
            let stack = UIStackView(arrangedSubviews: [arrow, label])
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 10
            more = add(stack)
        }
        more?.isHidden = text == nil
    }

    private func add<View: UIView>(_ view: View) -> View { art.addSubview(view); return view }

    private func show(progress: Double?) {
        if progress != nil, track == nil {
            let track = CALayer(), filled = CALayer()
            // White over black, as it looks over any picture.
            track.backgroundColor = UIColor(white: 0.44, alpha: 0.55).cgColor
            track.cornerRadius = 2
            track.shadowOpacity = 0.5
            track.shadowRadius = 5
            track.shadowOffset = .zero
            filled.backgroundColor = UIColor.ink.cgColor
            filled.cornerRadius = 2
            art.layer.addSublayer(track)
            art.layer.addSublayer(filled)
            (self.track, self.filled) = (track, filled)
        }
        track?.isHidden = progress == nil
        filled?.isHidden = progress == nil
    }

    private func show(badge face: CardFace) {
        let image = face.mark.map(Self.image) ?? (face.isRecording ? Self.recordingImage : face.isWatched ? Self.watchedImage : nil)
        if image != nil, badge == nil { badge = add(UIImageView()) }
        badge?.image = image
        badge?.isHidden = image == nil
        badge?.sizeToFit()
        let turns = image == nil && face.isComing
        if turns, spinner == nil {
            let spinner = CAShapeLayer()
            spinner.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
            spinner.path = UIBezierPath(arcCenter: CGPoint(x: 10, y: 10), radius: 10, startAngle: 0, endAngle: 1.44 * .pi, clockwise: true).cgPath
            spinner.fillColor = nil
            spinner.strokeColor = UIColor.ink.withAlphaComponent(0.85).cgColor
            spinner.lineWidth = 2
            spinner.lineCap = .round
            art.layer.addSublayer(spinner)
            self.spinner = spinner
        }
        spinner?.isHidden = !turns
        if turns { spin() }
    }

    private func spin() {
        guard let spinner, !spinner.isHidden, spinner.animation(forKey: "turning") == nil else { return }
        let turning = CABasicAnimation(keyPath: "transform.rotation.z")
        turning.toValue = 2 * Double.pi
        turning.duration = 0.9
        turning.repeatCount = .infinity
        spinner.add(turning, forKey: "turning")
    }

    /// The system drops endless animations of what leaves the screen.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { spin() }
        waitForPicture()
    }

    private func show(selection face: CardFace) {
        if let isSelected = face.isSelected {
            if mark == nil { mark = add(UIImageView()) }
            mark?.image = isSelected ? Self.selectedImage : Self.unselectedImage
            mark?.sizeToFit()
        }
        mark?.isHidden = face.isSelected == nil
        let hasRing = face.isSelected == true || face.isCurrent
        if hasRing, ring == nil {
            let ring = CALayer()
            ring.cornerCurve = .continuous
            art.layer.addSublayer(ring)
            self.ring = ring
        }
        ring?.isHidden = !hasRing
        ring?.borderWidth = face.isSelected == true ? 3 : 2
        ring?.borderColor = UIColor.ink.withAlphaComponent(face.isSelected == true ? 1 : 0.85).cgColor
    }

    // MARK: The picture

    private func load(_ face: CardFace) {
        stopWaiting()
        needsPicture = false
        guard let url = face.url else {
            shown = nil
            put(nil)
            guard face.more != nil else { return missing(face) }
            symbol?.isHidden = true
            number?.isHidden = true
            return
        }
        // The server is only reached at another address.
        if let shown, ImageLoader.isSame(shown, url) { return self.shown = url }
        symbol?.isHidden = true
        number?.isHidden = true
        if let image = ImageLoader.cached(url) { shown = url; Stopwatch.launch("cover there at once"); return put(image) }
        shown = nil
        put(face.isFitted ? nil : face.hash.flatMap { BlurHash.image($0) })
        needsPicture = true
        waitForPicture()
    }

    private func stopWaiting() {
        fetch?.cancel()
        fetch = nil
    }

    /// Display can resume without a change to the face. Keep the preview until the picture arrives.
    private func waitForPicture() {
        guard isInView, window != nil else { return stopWaiting() }
        guard needsPicture, fetch == nil, let face, let url = face.url else { return }
        fetch = Task { [weak self] in
            let asked = ContinuousClock.now
            let image = await ImageLoader.shared.image(url) { [weak self] in
                // Without a connection the blurred preview stays until the picture comes. Only a card that has none says what it is meanwhile.
                if let self, fetch != nil, self.face?.url == url, shown == nil, picture.contents == nil { missing(face) }
            }
            guard !Task.isCancelled, let self, self.face?.url == url else { return }
            fetch = nil
            needsPicture = false
            guard let image else { return self.missing(face) }
            shown = url
            symbol?.isHidden = true
            number?.isHidden = true
            Stopwatch.launch("cover came later")
            // One that's here within a frame or two comes along with whatever it's on.
            if asked.duration(to: .now) > Picture.instant { (logo ?? picture).fadeOver() }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            put(image)
            CATransaction.commit()
        }
    }

    private func put(_ image: CGImage?) {
        if face?.isFitted == true, logo == nil {
            let logo = CALayer()
            logo.contentsGravity = .resizeAspect
            art.layer.insertSublayer(logo, above: picture)
            self.logo = logo
        }
        if face?.isFitted == true { logo?.contents = image; picture.contents = nil } else {
            logo?.contents = nil
            picture.contents = image
            fill()
        }
    }

    /// Shows as much of the picture as fits, without stretching it.
    private func fill() {
        guard let size, let contents = picture.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return }
        let image = contents as! CGImage
        let ratio = CGFloat(image.width) / CGFloat(max(1, image.height)), wanted = size.width / max(1, size.picture)
        // A blurred preview is square whatever it's of.
        if image.width == image.height, image.width <= 32 || abs(wanted - 1) < 0.02 { picture.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1); return }
        if ratio > wanted { picture.contentsRect = CGRect(x: (1 - wanted / ratio) / 2, y: 0, width: wanted / ratio, height: 1) } else {
            let part = ratio / wanted
            picture.contentsRect = CGRect(x: 0, y: face?.isFromTop == true ? 0 : (1 - part) / 2, width: 1, height: part)
        }
    }

    private func missing(_ face: CardFace) {
        if let text = face.number {
            if number == nil { number = add(UILabel()); number?.font = Font.platformUI(34, 640); number?.textColor = .ink.withAlphaComponent(0.75); number?.textAlignment = .center }
            number?.text = text
            number?.isHidden = false
        } else {
            if symbol == nil { symbol = add(UIImageView()); symbol?.contentMode = .center; symbol?.tintColor = .ink.withAlphaComponent(0.3) }
            symbol?.image = UIImage(systemName: face.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .regular))
            symbol?.isHidden = false
        }
        setNeedsLayout()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let box = CGRect(x: 0, y: 0, width: size.width, height: size.picture)
        art.bounds = box
        art.center = CGPoint(x: box.midX, y: box.midY)
        let radius = face?.isRound == true ? size.width / 2 : Theme.radius
        picture.frame = box
        picture.cornerRadius = radius
        picture.cornerCurve = face?.isRound == true ? .circular : .continuous
        fill()
        shade.frame = CGRect(x: 0, y: (box.height * 0.6).rounded(), width: box.width, height: box.height - (box.height * 0.6).rounded())
        shade.cornerRadius = radius
        logo?.frame = box.insetBy(dx: 18, dy: 18)
        symbol?.frame = box
        number?.frame = box
        if let more { let fits = more.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize); more.frame = CGRect(x: (box.width - fits.width) / 2, y: (box.height - fits.height) / 2, width: fits.width, height: fits.height) }
        ring?.frame = box
        ring?.cornerRadius = radius
        let hasPlay = face?.plays == true
        if let play { play.frame.origin = CGPoint(x: 12, y: box.height - 12 - play.bounds.height) }
        if let value = face?.progress {
            let x: CGFloat = hasPlay ? 21 + (play?.bounds.width ?? 14) : 12, wide = box.width - x - 12, y = box.height - (hasPlay ? 12 + (play?.bounds.height ?? 17) / 2 + 2 : 16)
            track?.frame = CGRect(x: x, y: y, width: wide, height: 4)
            track?.shadowPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: wide, height: 4), cornerWidth: 2, cornerHeight: 2, transform: nil)
            filled?.frame = CGRect(x: x, y: y, width: max(4, wide * min(1, max(0, value))), height: 4)
        }
        if let badge { badge.frame.origin = CGPoint(x: box.width - badge.bounds.width - (face?.isRecording == true ? 12 : 9), y: face?.isRecording == true ? 12 : 9) }
        spinner?.position = CGPoint(x: box.width - 20, y: 20)
        mark?.frame.origin = CGPoint(x: 10, y: 10)
        title.frame = CGRect(x: 0, y: size.titleTop, width: size.width, height: size.titleHeight)
        let fits = size.hasOverview ? second.sizeThatFits(CGSize(width: size.width, height: .greatestFiniteMagnitude)).height : size.secondHeight
        second.frame = CGRect(x: 0, y: size.secondTop, width: size.width, height: min(size.secondHeight, ceil(fits)))
        CATransaction.commit()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isInView = false
        needsPicture = false
        face = nil
        isEmpty = false
        shown = nil
        contentView.layer.removeAnimation(forKey: "arriving")
        picture.removeAnimation(forKey: "arriving")
        logo?.removeAnimation(forKey: "arriving")
        picture.contents = nil
        logo?.contents = nil
        art.transform = .identity
    }

    // MARK: Touch

    /// Whether the last touch was on the picture. The name under it does something else.
    var isOnPicture: Bool { touch.y <= (size?.picture ?? 0) + 6 }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let first = touches.first { touch = first.location(in: self) }
        super.touchesBegan(touches, with: event)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if isHighlighted, isOnPicture { pressed?() }
            grow(isHighlighted && isOnPicture ? 0.975 : 1, 0.15)
        }
    }

    private func grow(_ scale: CGFloat, _ seconds: Double) {
        UIView.animate(withDuration: seconds, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) { self.art.transform = scale == 1 ? .identity : CGAffineTransform(scaleX: scale, y: scale) }
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began: grow(1.036, 0.25); hovered?(true)
        case .ended, .cancelled: grow(1, 0.25); hovered?(false)
        default: break
        }
    }

    override func accessibilityActivate() -> Bool { activated?(); return activated != nil }

    /// Lifts only the picture when its menu opens.
    var preview: UITargetedPreview? {
        guard window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: art.bounds, cornerRadius: picture.cornerRadius)
        return UITargetedPreview(view: art, parameters: parameters)
    }

    // MARK: Pictures every card shares

    private static let shadeImage: CGImage? = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1, height: 64), format: format).image { context in
            for y in 0 ..< 64 {
                let t = (CGFloat(y) + 0.5) / 64, eased = t * t * t * (t * (t * 6 - 15) + 10)
                UIColor(white: 0, alpha: 0.5 * eased).setFill()
                context.fill(CGRect(x: 0, y: y, width: 1, height: 1))
            }
        }.cgImage
    }()

    private static let playImage = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14))?.withTintColor(.white, renderingMode: .alwaysOriginal)

    private static func drawn(_ size: CGFloat, _ draw: @escaping (CGRect) -> Void) -> UIImage { UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { draw($0.format.bounds) } }

    private static func symbol(_ name: String, _ size: CGFloat, _ weight: UIImage.SymbolWeight, _ color: UIColor, in box: CGRect) {
        guard let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        image.draw(at: CGPoint(x: box.midX - image.size.width / 2, y: box.midY - image.size.height / 2))
    }

    private static let watchedImage = drawn(24) { box in
        UIColor.ink.setFill()
        UIBezierPath(ovalIn: box).fill()
        symbol("checkmark", 12, .bold, .darkInk, in: box)
    }

    private static var marks: [CardMark: UIImage] = [:]

    /// Each of these is drawn once. A ring is another picture for every fiftieth it fills.
    private static func image(_ mark: CardMark) -> UIImage {
        if let known = marks[mark] { return known }
        let image = drawn(CardMark.size) { box in
            UIColor(CardMark.back).setFill()
            UIBezierPath(ovalIn: box).fill()
            if let name = mark.symbol { return symbol(name, 13, .bold, .ink, in: box) }
            guard case let .downloading(part) = mark else { return }
            func arc(_ part: Double, _ color: UIColor) {
                let path = UIBezierPath(arcCenter: CGPoint(x: box.midX, y: box.midY), radius: CardMark.ring / 2, startAngle: -.pi / 2, endAngle: (2 * part - 0.5) * .pi, clockwise: true)
                path.lineWidth = CardMark.line
                path.lineCapStyle = .round
                color.setStroke()
                path.stroke()
            }
            arc(1, .ink.withAlphaComponent(0.28))
            arc(max(0.04, Double(part) / 50), .ink)
        }
        marks[mark] = image
        return image
    }

    private static let recordingImage = drawn(12) { box in UIColor(Theme.recording).setFill(); UIBezierPath(ovalIn: box).fill() }

    private static let selectedImage = drawn(30) { box in
        UIColor.ink.setFill()
        UIBezierPath(ovalIn: box.insetBy(dx: 1, dy: 1)).fill()
        symbol("checkmark", 13, .bold, .darkInk, in: box)
    }

    private static let unselectedImage = drawn(30) { box in
        let circle = UIBezierPath(ovalIn: box.insetBy(dx: 2, dy: 2))
        UIColor(white: 0, alpha: 0.35).setFill()
        circle.fill()
        UIColor.white.setStroke()
        circle.lineWidth = 2
        circle.stroke()
    }
}
