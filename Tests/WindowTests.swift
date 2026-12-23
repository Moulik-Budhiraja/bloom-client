#if os(macOS)
import XCTest
@testable import Bloom

/// The empty part of the bar at the top.
@MainActor final class WindowTests: XCTestCase {
    private func doubleClick(_ view: NSView, in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1))
        view.mouseDown(with: event)
    }

    func testADoubleClickMaximizesAndPutsBackWithoutFullScreen() throws {
        try XCTSkipIf(UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick").map { ["Minimize", "None"].contains($0) } ?? false)
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let window = NSWindow(contentRect: NSRect(x: screen.minX + 40, y: screen.minY + 40, width: 500, height: 400), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        let handle = WindowHandle.HandleView(frame: NSRect(x: 0, y: 0, width: 500, height: 52))
        window.contentView?.addSubview(handle)
        let before = window.frame
        try doubleClick(handle, in: window)
        XCTAssertEqual(window.frame.width, screen.width, accuracy: 2)
        XCTAssertEqual(window.frame.height, screen.height, accuracy: 2)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        try doubleClick(handle, in: window)
        XCTAssertEqual(window.frame, before)
        // And again, from another place.
        window.setFrameOrigin(NSPoint(x: before.minX + 60, y: before.minY + 30))
        try doubleClick(handle, in: window)
        XCTAssertEqual(window.frame, screen)
        try doubleClick(handle, in: window)
        XCTAssertEqual(window.frame, before.offsetBy(dx: 60, dy: 30))
    }

    func testTheSystemsSettingIsFollowed() {
        XCTAssertEqual(WindowHandle.HandleView.doubleClick(nil), .maximize)
        XCTAssertEqual(WindowHandle.HandleView.doubleClick("Maximize"), .maximize)
        XCTAssertEqual(WindowHandle.HandleView.doubleClick("Fill"), .maximize)
        XCTAssertEqual(WindowHandle.HandleView.doubleClick("Minimize"), .minimize)
        XCTAssertEqual(WindowHandle.HandleView.doubleClick("None"), .nothing)
    }
}
#endif
