import SwiftUI

/// A picture that was clicked to see it large.
@MainActor @Observable
final class Enlarged: Identifiable {
    let title: String
    /// The picture as the page has it, which is all there is to see until the best one is here.
    let image: CGImage
    let best: URL?
    let radius: CGFloat
    /// The page cuts off only the foot of it.
    let isFromTop: Bool
    /// Where its place on the page is now. The window may have changed in the meantime.
    @ObservationIgnored let place: () -> CGRect
    @ObservationIgnored let spot: AnyObject
    /// On its way back.
    var isLeaving = false
    /// The page leaves its place empty while it's out.
    var isOut = true

    init(title: String, image: CGImage, best: URL?, radius: CGFloat, isFromTop: Bool, spot: AnyObject, place: @escaping () -> CGRect) {
        self.title = title
        self.image = image
        self.best = best
        self.radius = radius
        self.isFromTop = isFromTop
        self.spot = spot
        self.place = place
    }
}

/// How the picture lies in the window. It's always as large as it gets, and only made smaller and cropped to fit its place on the page.
struct Lie: Equatable {
    /// How large it gets.
    let size: CGSize
    var scale: CGFloat = 1
    /// How far its middle is from the middle of the window.
    var offset = CGSize.zero
    /// The part of it that shows, and how round its corners are, before it's made smaller.
    var crop: CGRect
    var radius: CGFloat = 0

    /// In the middle of the window, as large as it fits.
    init(picture: CGSize, in window: CGSize) {
        let fit = min(window.width / max(1, picture.width), window.height / max(1, picture.height))
        size = CGSize(width: picture.width * fit, height: picture.height * fit)
        crop = CGRect(origin: .zero, size: size)
    }

    /// Exactly over its place on the page, which it fills.
    init(picture: CGSize, in window: CGSize, over place: CGRect, radius: CGFloat, isFromTop: Bool) {
        self.init(picture: picture, in: window)
        scale = max(place.width / max(1, size.width), place.height / max(1, size.height))
        let shown = CGSize(width: place.width / scale, height: place.height / scale)
        crop = CGRect(x: (size.width - shown.width) / 2, y: isFromTop ? 0 : (size.height - shown.height) / 2, width: shown.width, height: shown.height)
        self.radius = min(radius, min(place.width, place.height) / 2) / scale
        offset = CGSize(width: place.midX - window.width / 2 - (crop.midX - size.width / 2) * scale, height: place.midY - window.height / 2 - (crop.midY - size.height / 2) * scale)
    }
}

/// Fills the window with a picture that grows out of its place on the page and goes back into it.
struct EnlargedView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isStill
    let enlarged: Enlarged
    @State private var image: CGImage
    @State private var isOpen = false
    @State private var zoom = Zoom()
    /// How far a finger has pulled it away.
    @State private var pull = CGSize.zero

    init(_ enlarged: Enlarged) {
        self.enlarged = enlarged
        _image = State(initialValue: enlarged.image)
    }

    var body: some View {
        GeometryReader { geometry in
            let window = geometry.size, picture = CGSize(width: enlarged.image.width, height: enlarged.image.height)
            let open = Lie(picture: picture, in: window), home = isOpen ? nil : home(picture, geometry), lie = home ?? open
            // It gets a little smaller as it's pulled away, and the page comes through.
            let way: CGFloat = min(1, max(abs(pull.height), pull.width) / max(1, window.height * 0.5)), shade: Double = isOpen ? 1 - Double(way) * 0.7 : 0
            let size: CGFloat = lie.scale * zoom.scale * (1 - way * 0.25), offset: CGSize = lie.offset + zoom.offset + pull
            ZStack {
                Color.black.opacity(shade).onTapGesture { leave() }
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .frame(width: lie.size.width, height: lie.size.height)
                    .clipShape(Crop(rect: lie.crop, radius: lie.radius))
                    .scaleEffect(size)
                    .offset(offset)
                    // Without a place to go back to it fades.
                    .opacity(isOpen || home != nil ? 1 : 0)
            }
            .frame(width: window.width, height: window.height)
            .modifier(ZoomGestures(zoom: $zoom, picture: open.size, dragged: Platform.isMac ? nil : pulled, pinchedAway: leave, tap: leave))
        }
        .allowsHitTesting(isOpen)
        .zoomsOut()
        .accessibilityElement()
        .accessibilityLabel(enlarged.title)
        .accessibilityAddTraits([.isImage, .isModal])
        .accessibilityAction { leave() }
        .accessibilityAction(.escape) { leave() }
        .onAppear { withAnimation(Self.motion) { isOpen = true } }
        .onChange(of: enlarged.isLeaving) { _, isLeaving in if isLeaving { goBack() } else { withAnimation(Self.motion) { isOpen = true } } }
        .task {
            guard let best = enlarged.best, let whole = await ImageLoader.shared.image(best, unreached: {}), whole.width > image.width else { return }
            image = whole
        }
    }

    private static let motion = Animation.smooth(duration: 0.34)

    /// How it lies over its place on the page, if that's still there to be seen.
    private func home(_ picture: CGSize, _ geometry: GeometryProxy) -> Lie? {
        let window = geometry.frame(in: .global), place = enlarged.place()
        guard !isStill, place.width > 1, place.intersects(window) else { return nil }
        return Lie(picture: picture, in: window.size, over: place.offsetBy(dx: -window.minX, dy: -window.minY), radius: enlarged.radius, isFromTop: enlarged.isFromTop)
    }

    private func pulled(_ way: CGSize, _ thrown: CGSize?) {
        // A finger that's still down after a pinch has nothing to pull any more.
        guard isOpen else { return }
        guard let thrown else { return pull = way }
        if Self.isAway(way, thrown) { return leave() }
        withAnimation(.smooth(duration: 0.25)) { pull = .zero }
    }

    /// Up or down, and to the right, where a swipe goes back everywhere else.
    static func isAway(_ way: CGSize, _ thrown: CGSize) -> Bool { max(abs(way.height), way.width) > 90 || max(abs(thrown.height), thrown.width) > 260 }

    private func leave() { model.shrink() }

    private func goBack() {
        withAnimation(Self.motion) { isOpen = false; zoom = Zoom(); pull = .zero } completion: {
            // It may have been called back on the way.
            guard enlarged.isLeaving else { return }
            // The page has it again before this one goes, or its place would be empty for a moment.
            enlarged.isOut = false
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                if enlarged.isLeaving, model.enlarged === enlarged { model.enlarged = nil }
            }
        }
    }

    private struct Crop: Shape {
        var rect: CGRect
        var radius: CGFloat
        var animatableData: AnimatablePair<CGRect.AnimatableData, CGFloat> {
            get { AnimatablePair(rect.animatableData, radius) }
            set { rect.animatableData = newValue.first; radius = newValue.second }
        }

        func path(in _: CGRect) -> Path { Path(roundedRect: rect, cornerRadius: max(0, radius), style: .continuous) }
    }
}

/// What a click on the picture shows.
private struct Enlarging: ViewModifier {
    @Environment(AppModel.self) private var model
    let title: String
    /// The picture as the page has it.
    let url: URL?
    let radius: CGFloat
    let isFromTop: Bool
    @State private var spot = Spot()

    private final class Spot {}

    func body(content: Content) -> some View {
        let isOut = model.enlarged.map { $0.spot === spot && $0.isOut } ?? false
        content.opacity(isOut ? 0 : 1).accessibilityHidden(url != nil).overlay {
            if let url {
                GeometryReader { geometry in
                    Button { open(url) { geometry.frame(in: .global) } } label: { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel(title).accessibilityHint("Enlarges the picture")
                }
                .zoomsIn()
            }
        }
    }

    private func open(_ url: URL, _ place: @escaping () -> CGRect) {
        if let enlarged = model.enlarged { if enlarged.spot === spot { enlarged.isLeaving = false; enlarged.isOut = true }; return }
        Task {
            guard let image = await ImageLoader.shared.image(url), model.enlarged == nil else { return }
            let best = Artwork.best(url)
            model.enlarged = Enlarged(title: title, image: image, best: best == url ? nil : best, radius: radius, isFromTop: isFromTop, spot: spot, place: place)
        }
    }
}

extension View {
    /// Lets a picture be seen as large as it gets. It goes on what has the picture's own size and shape.
    func enlarges(_ title: String, _ url: URL?, radius: CGFloat = Theme.radius, isFromTop: Bool = false) -> some View {
        modifier(Enlarging(title: title, url: url, radius: radius, isFromTop: isFromTop))
    }

    @ViewBuilder fileprivate func zoomsIn() -> some View {
        #if os(macOS)
        pointerStyle(.zoomIn)
        #else
        self
        #endif
    }

    @ViewBuilder fileprivate func zoomsOut() -> some View {
        #if os(macOS)
        pointerStyle(.zoomOut)
        #else
        self
        #endif
    }
}
