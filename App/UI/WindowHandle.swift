import SwiftUI

/// The empty part of a bar at the top. On the Mac it moves the window, and a double click maximizes it or puts it back, unless the system's settings say a title bar does something else. It never goes to full screen.
struct WindowHandle: View {
    var body: some View {
        #if os(macOS)
        Handle().accessibilityHidden(true)
        #else
        EmptyView()
        #endif
    }

    #if os(macOS)
    private struct Handle: NSViewRepresentable {
        func makeNSView(context _: Context) -> NSView { HandleView() }
        func updateNSView(_: NSView, context _: Context) {}
    }

    final class HandleView: NSView {
        /// Only a click is for the bar. A wheel turned over it still scrolls the page underneath.
        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .leftMouseDown, .leftMouseUp, .leftMouseDragged: super.hitTest(point)
            default: nil
            }
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            guard event.clickCount == 2 else { return window.performDrag(with: event) }
            switch Self.doubleClick(UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")) {
            case .maximize: window.zoom(nil)
            case .minimize: window.performMiniaturize(nil)
            case .nothing: break
            }
        }

        enum Action { case maximize, minimize, nothing }
        static func doubleClick(_ setting: String?) -> Action {
            switch setting {
            case "Minimize": .minimize
            case "None": .nothing
            default: .maximize
            }
        }
    }
    #endif
}
