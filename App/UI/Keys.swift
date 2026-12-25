import SwiftUI

/// Something that was opened on a page, such as its filters or a line of options.
@MainActor final class Unfolded { var close: () -> Void = {} }

extension View {
    /// Escape closes what's open on a page before it leaves the page.
    @ViewBuilder func unfolds(_ isOpen: Bool, close: @escaping () -> Void) -> some View {
        #if os(macOS)
        modifier(Unfolding(isOpen: isOpen, close: close))
        #else
        self
        #endif
    }

    /// Page Up and Down, Home, End and the arrows move through the page this is on. It goes on what's inside of the page's scroll view.
    @ViewBuilder func scrollsWithKeys() -> some View {
        #if os(macOS)
        background { ScrollKeys() }
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct Unfolding: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isActivePage) private var isActive
    let isOpen: Bool
    let close: () -> Void
    @State private var part = Unfolded()

    func body(content: Content) -> some View {
        content
            .onChange(of: isOpen && isActive) { _, isOpen in
                model.unfolded.removeAll { $0 === part }
                if isOpen { part.close = close; model.unfolded.append(part) }
            }
            .onDisappear { model.unfolded.removeAll { $0 === part } }
    }
}

private struct ScrollKeys: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    @Environment(\.isActivePage) private var isActive

    func makeNSView(context _: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context _: Context) {
        if isActive { model.scrolled = view } else if model.scrolled === view { model.scrolled = nil }
    }
}

/// Where a key takes a page.
enum PageKey {
    case up, down, pageUp, pageDown, top, bottom

    init?(_ code: UInt16) {
        switch code {
        case 126: self = .up
        case 125: self = .down
        case 116: self = .pageUp
        case 121: self = .pageDown
        case 115: self = .top
        case 119: self = .bottom
        default: return nil
        }
    }

    /// How far down the page is afterwards. `hidden` is what the bar at the top covers, which has been read already but isn't seen any more.
    func place(from now: CGFloat, height: CGFloat, hidden: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        let page = max(60, height - hidden - 60)
        let place = switch self {
        case .up: now - 60
        case .down: now + 60
        case .pageUp: now - page
        case .pageDown: now + page
        case .top: range.lowerBound
        case .bottom: range.upperBound
        }
        return min(range.upperBound, max(range.lowerBound, place))
    }
}

/// Moves a page by its keys. One that's held down goes on from where the last press was going.
@MainActor final class PageKeys {
    private weak var scroll: NSScrollView?
    private var goal: CGFloat?
    private var turn = 0

    /// Whether there was anything to scroll.
    func press(_ key: PageKey, on scroll: NSScrollView, hidden: CGFloat) -> Bool {
        guard let document = scroll.documentView else { return false }
        let clip = scroll.contentView, insets = scroll.contentInsets
        let range = -insets.top ... max(-insets.top, document.frame.height + insets.bottom - clip.bounds.height)
        guard range.upperBound > range.lowerBound else { return false }
        let now = self.scroll === scroll ? goal ?? clip.bounds.minY : clip.bounds.minY
        let place = key.place(from: now, height: clip.bounds.height, hidden: hidden, in: range)
        self.scroll = scroll
        goal = place
        turn += 1
        let current = turn
        // Every cover on the way through a big library would be drawn, so it starts from close by when it's far.
        let way = place - clip.bounds.minY, screen = clip.bounds.height
        if abs(way) > screen * 5 { clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: place - (way < 0 ? -screen : screen))) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: place))
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.turn == current { self?.goal = nil } }
        }
        scroll.reflectScrolledClipView(clip)
        return true
    }
}
#endif
