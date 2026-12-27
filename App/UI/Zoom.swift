import SwiftUI

/// How far a picture is zoomed in, and how far it has been moved from the middle of the window.
struct Zoom: Equatable {
    var scale: CGFloat = 1
    var offset = CGSize.zero

    static let most: CGFloat = 8
    /// How far a double click goes.
    static let close: CGFloat = 2.5

    /// Zooms so that what was at one point ends up at another. Both are counted from the middle of the window.
    func by(_ factor: CGFloat, from start: CGPoint, to end: CGPoint, least: CGFloat = 1) -> Zoom {
        let new = min(Self.most, max(least, scale * factor)), way = new / scale
        return Zoom(scale: new, offset: CGSize(width: end.x - (start.x - offset.width) * way, height: end.y - (start.y - offset.height) * way))
    }

    func moved(by way: CGSize) -> Zoom { Zoom(scale: scale, offset: offset + way) }

    /// Keeps the picture from being dragged out of the window, and in the middle of it where there's room to spare.
    func held(_ picture: CGSize, in window: CGSize) -> Zoom {
        let x = max(0, (picture.width * scale - window.width) / 2), y = max(0, (picture.height * scale - window.height) / 2)
        return Zoom(scale: scale, offset: CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height))))
    }
}

extension CGSize {
    static func + (a: CGSize, b: CGSize) -> CGSize { CGSize(width: a.width + b.width, height: a.height + b.height) }
    static func - (a: CGSize, b: CGSize) -> CGSize { CGSize(width: a.width - b.width, height: a.height - b.height) }
}

/// Pinching, double clicks and the wheel zoom around whatever they're over, and what's zoomed in can be moved around.
struct ZoomGestures: ViewModifier {
    @Binding var zoom: Zoom
    /// The size of the picture before it's zoomed, if it's known. Otherwise it's taken to fill the window.
    var picture: CGSize?
    var doubleTap = true
    /// A finger that drags the picture while it isn't zoomed in, and where that would end up once it has let go.
    var dragged: ((_ way: CGSize, _ thrown: CGSize?) -> Void)?
    /// Pinched smaller than it was.
    var pinchedAway: (() -> Void)?
    var tap: (() -> Void)?
    @State private var window = CGSize.zero
    @State private var last = Last()
    @GestureState private var isDragging = false

    /// How far each gesture had come the last time. Nothing is drawn again for it.
    private final class Last {
        var magnification: CGFloat = 1
        var point = CGPoint.zero
        var way = CGSize.zero
        var isPinching = false
        /// Whether the drag began on a picture that was zoomed in.
        var isMoving: Bool?
        /// A click that may turn out to be the first of two.
        var tap: Task<Void, Never>?
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { window = $0 }
            .contentShape(Rectangle())
            #if os(iOS)
            .gesture(Pinch { pinched($0, at: $1) } ended: { letGo() })
            #else
            .gesture(MagnifyGesture().onChanged { pinched($0.magnification, at: $0.startLocation) }.onEnded { _ in letGo() })
            .background { WheelReader(turned: turned, doubled: { double(at: $0) }) }
            #endif
            .simultaneousGesture(DragGesture(minimumDistance: 6).updating($isDragging) { _, isOn, _ in isOn = true }.onChanged(drag).onEnded(drop))
            .onChange(of: isDragging) { _, isOn in if !isOn { interrupted() } }
            .simultaneousGesture(SpatialTapGesture().onEnded { tapped($0.location) })
    }

    private func held(_ zoom: Zoom) -> Zoom { zoom.scale < 1 ? zoom : zoom.held(picture ?? window, in: window) }
    private func fromMiddle(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - window.width / 2, y: point.y - window.height / 2) }

    // MARK: Two fingers

    private func pinched(_ magnification: CGFloat, at point: CGPoint) {
        let point = fromMiddle(point)
        if !last.isPinching {
            last.isPinching = true
            last.magnification = 1
            last.point = point
            // A finger that was already pulling the picture away only zooms from here on.
            if last.isMoving == false { last.isMoving = true; dragged?(.zero, .zero) }
        }
        let least: CGFloat = pinchedAway == nil ? 1 : 0.5
        zoom = held(zoom.by(magnification / last.magnification, from: last.point, to: point, least: least))
        last.magnification = magnification
        last.point = point
    }

    private func letGo() {
        last.isPinching = false
        guard zoom.scale < 1 else { return }
        if zoom.scale < 0.8, let pinchedAway { return pinchedAway() }
        withAnimation(.smooth(duration: 0.25)) { zoom = Zoom() }
    }

    // MARK: One finger

    private func drag(_ value: DragGesture.Value) {
        let way = value.translation - last.way
        last.way = value.translation
        if last.isMoving == nil { last.isMoving = zoom.scale > 1 || last.isPinching }
        guard !last.isPinching else { return }
        if last.isMoving == true { zoom = held(zoom.moved(by: way)) } else { dragged?(value.translation, nil) }
    }

    private func drop(_ value: DragGesture.Value) {
        let wasMoving = last.isMoving
        last.way = .zero
        last.isMoving = nil
        guard !last.isPinching, let wasMoving else { return }
        guard wasMoving else { dragged?(value.translation, value.predictedEndTranslation); return }
        withAnimation(.easeOut(duration: 0.35)) { zoom = held(zoom.moved(by: value.predictedEndTranslation - value.translation)) }
    }

    /// The system took the finger away, for instance to open Control Center. Nothing says that the drag has ended then.
    private func interrupted() {
        guard let wasMoving = last.isMoving else { return }
        last.way = .zero
        last.isMoving = nil
        if !wasMoving { dragged?(.zero, .zero) }
    }

    // MARK: Clicks and taps

    private func tapped(_ point: CGPoint) {
        guard doubleTap else { return }
        if let first = last.tap {
            first.cancel()
            last.tap = nil
            return double(at: point)
        }
        last.tap = Task {
            try? await Task.sleep(for: .milliseconds(Platform.isMac ? 250 : 280))
            guard !Task.isCancelled else { return }
            last.tap = nil
            tap?()
        }
    }

    private func double(at point: CGPoint) {
        let point = fromMiddle(point)
        withAnimation(.smooth(duration: 0.3)) { zoom = zoom.scale > 1 ? Zoom() : held(zoom.by(Zoom.close, from: point, to: point)) }
    }

    // MARK: The wheel

    /// Two fingers on a trackpad move the picture. A mouse can't pinch, so its wheel zooms.
    private func turned(_ way: CGSize, _ isWheel: Bool, _ point: CGPoint) {
        guard isWheel else { if zoom.scale > 1 { zoom = held(zoom.moved(by: way)) }; return }
        let point = fromMiddle(point)
        withAnimation(.easeOut(duration: 0.12)) { zoom = held(zoom.by(1 + max(-0.4, min(0.4, way.height * 0.12)), from: point, to: point)) }
    }
}

#if os(iOS)
/// SwiftUI only says where a pinch began, and the picture should go along with the fingers.
private struct Pinch: UIGestureRecognizerRepresentable {
    let changed: (CGFloat, CGPoint) -> Void
    let ended: () -> Void

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let pinch = UIPinchGestureRecognizer()
        pinch.delegate = context.coordinator
        return pinch
    }

    func handleUIGestureRecognizerAction(_ pinch: UIPinchGestureRecognizer, context: Context) {
        switch pinch.state {
        // With one finger lifted, the middle between them would jump to the other.
        case .began, .changed: if pinch.numberOfTouches > 1 { changed(pinch.scale, context.converter.localLocation) }
        case .ended, .cancelled, .failed: ended()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
}
#else
/// The wheel and the double tap with two fingers, which SwiftUI keeps to its own lists.
private struct WheelReader: NSViewRepresentable {
    let turned: (_ way: CGSize, _ isWheel: Bool, _ point: CGPoint) -> Void
    let doubled: (CGPoint) -> Void

    func makeNSView(context _: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context _: Context) { view.turned = turned; view.doubled = doubled }
    static func dismantleNSView(_ view: Reader, coordinator _: ()) { view.stop() }

    final class Reader: NSView {
        var turned: ((CGSize, Bool, CGPoint) -> Void)?
        var doubled: ((CGPoint) -> Void)?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .smartMagnify]) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) == true } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func take(_ event: NSEvent) -> Bool {
            let point = convert(event.locationInWindow, from: nil)
            guard event.window === window, bounds.contains(point) else { return false }
            if event.type == .smartMagnify { doubled?(point) } else { turned?(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY), !event.hasPreciseScrollingDeltas, point) }
            return true
        }
    }
}
#endif
