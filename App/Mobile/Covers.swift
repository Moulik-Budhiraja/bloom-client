import SwiftUI
import UIKit

/// Keeps what covers the screen where it is while a finger does something else with it, such as looking around in a picture that's zoomed in.
@MainActor final class CoverHold { var isOn = false }

extension EnvironmentValues { @Entry var coverHold: CoverHold? }

/// Pulls down what lies over the page with a finger. Let go far enough down, it's closed. Otherwise it comes back.
struct PulledDown: ViewModifier {
    /// What's seen where the cover was.
    enum Behind { case page, black, nothing }
    var isOpen = true
    var behind = Behind.page
    let close: () -> Void
    @State private var hold = CoverHold()
    @State private var depth: CGFloat = 0
    @State private var height: CGFloat = 1
    @State private var isGone = false

    func body(content: Content) -> some View {
        content
            .offset(y: depth).opacity(isGone ? 0 : 1)
            .background { if depth > 0, behind != .nothing { Color.black.opacity(shade) } }
            .background { PullReader(way: .down, mayPull: { [hold] in isOpen && depth == 0 && !hold.isOn }, pulled: follow) }
            .environment(\.coverHold, hold)
            .accessibilityElement(children: .contain).accessibilityAction(.escape, close)
            .onChange(of: isOpen) { if isOpen { depth = 0; isGone = false } }
    }

    /// How dark it is there. It clears up as the cover goes.
    private var shade: Double { behind == .black ? 1 : 0.35 * (1 - Double(depth / height)) }

    private func follow(_ pull: PullRecognizer, _ size: CGSize) {
        switch pull.state {
        case .began, .changed:
            height = max(1, size.height)
            depth = pull.moved
        case .ended where pull.leaves(of: height): settle(at: height, pull.speed, leave)
        default: settle(at: 0, pull.speed) {}
        }
    }

    /// It's off the screen already, so it goes at once. Something that's opened while it was still fading would get this one back, as far down as it had been pulled.
    private func leave() {
        isGone = true
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still, close)
    }

    private func settle(at end: CGFloat, _ speed: CGFloat, _ done: @escaping () -> Void) {
        let left = end - depth
        withAnimation(.pull(abs(left) > 1 ? min(30, max(-30, speed / left)) : 0)) { depth = end } completion: { done() }
    }
}

/// Goes back a step when the page is swiped to the right. The steps take each other's place, so this one moves out of the way and the one before fades in.
struct SwipedBack: ViewModifier {
    let isOn: Bool
    let back: () -> Void
    @State private var way: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: way).opacity(1 - Double(min(1, way / 260)))
            .background { PullReader(way: .right, mayPull: { isOn && way == 0 }, pulled: follow) }
            .accessibilityAction(.escape) { if isOn { back() } }
    }

    private func follow(_ pull: PullRecognizer, _ size: CGSize) {
        switch pull.state {
        case .began: Platform.endEditing(); way = pull.moved
        case .changed: way = pull.moved
        case .ended where pull.leaves(of: size.width):
            withAnimation(.easeOut(duration: 0.12)) { way = max(way, 260) } completion: {
                back()
                // It fades in where it belongs instead of sliding back.
                way = 0
            }
        default: withAnimation(.pull(0)) { way = 0 }
        }
    }
}

private extension Animation {
    /// The same movement as a page that's let go.
    static func pull(_ velocity: CGFloat) -> Animation {
        let speed = 2 * Double.pi / 0.32
        return .interpolatingSpring(mass: 1, stiffness: speed * speed, damping: 2 * speed, initialVelocity: velocity)
    }
}

/// Watches for a pull from behind a view. It sits on the view that holds the whole app, because some of what covers the screen has gestures of its own, such as a web page.
private struct PullReader: UIViewRepresentable {
    let way: Pull
    let mayPull: () -> Bool
    /// The pull, and how big what's pulled is.
    let pulled: (PullRecognizer, CGSize) -> Void

    func makeUIView(context _: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context _: Context) {
        view.pull.ways = [way]
        view.pull.mayPull = mayPull
        view.pulled = pulled
    }

    final class Anchor: UIView {
        let pull = PullRecognizer()
        var pulled: ((PullRecognizer, CGSize) -> Void)?

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pull.goesFirst = true
            pull.addTarget(self, action: #selector(follow))
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pull.view?.removeGestureRecognizer(pull)
            window?.rootViewController?.view.addGestureRecognizer(pull)
        }

        @objc private func follow() {
            if pull.state == .began { pull.takeOver() }
            pulled?(pull, bounds.size)
        }
    }
}
