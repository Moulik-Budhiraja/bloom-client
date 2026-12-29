import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformFont = NSFont
typealias PlatformFontDescriptor = NSFontDescriptor
typealias PlatformColor = NSColor
typealias PlatformView = NSView
typealias PlatformViewRepresentable = NSViewRepresentable
#else
import AVFoundation
import UIKit
typealias PlatformFont = UIFont
typealias PlatformFontDescriptor = UIFontDescriptor
typealias PlatformColor = UIColor
typealias PlatformView = UIView
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

/// The few things that macOS and iOS do differently.
@MainActor
enum Platform {
    #if os(macOS)
    nonisolated static let isMac = true
    static let isPhone = false
    static let thisDevice = "This Mac"
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    static func endEditing() { NSApp.keyWindow?.makeFirstResponder(nil) }
    static func activate() { NSApp.activate() }
    /// Returns once the app is what the person is looking at. On the Mac its windows work from behind just as well.
    static func isInFront() async {}
    static let isAway = false
    /// In pixels, on the biggest screen, up to 4K.
    static var longestSide: Int { min(3840, max(2560, NSScreen.screens.map { Int(max($0.frame.width, $0.frame.height) * $0.backingScaleFactor) }.max() ?? 3840)) }
    static func toggleFullScreen() { (NSApp.keyWindow ?? NSApp.mainWindow)?.toggleFullScreen(nil) }
    /// Whether the click that's being handled adds to a selection.
    static var isSelecting: Bool { (NSApp.currentEvent?.modifierFlags ?? []).contains(.command) }
    static func hidePointer() { NSCursor.setHiddenUntilMouseMoves(true) }
    static let networkSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
    static let settingsName = "System Settings"
    #else
    nonisolated static let isMac = false
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    static let thisDevice = isPhone ? "This iPhone" : "This iPad"
    static func open(_ url: URL) { UIApplication.shared.open(url) }
    static func copy(_ text: String) { UIPasteboard.general.string = text }
    static func endEditing() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    static func activate() {}
    static var isAway: Bool { UIApplication.shared.applicationState == .background }
    static func isInFront() async { while UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(200)) } }
    /// How tall the line with the clock is, or nothing while it's hidden.
    static var statusBar: CGFloat { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.statusBarManager?.statusBarFrame.height }.max() ?? 0 }
    static var longestSide: Int { Int(max(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height)) }
    static func toggleFullScreen() {}
    static let isSelecting = false
    static func hidePointer() {}
    static let networkSettings = URL(string: UIApplication.openSettingsURLString)!
    static let settingsName = "Settings"
    #endif
}
