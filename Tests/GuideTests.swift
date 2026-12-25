#if os(macOS)
import SwiftUI
import XCTest
@testable import Bloom

/// The TV guide of a server with many channels, where making every programme froze the app.
@MainActor final class GuideTests: XCTestCase {
    /// A new one each time, because the next build would stop at a question about what a run that was cut off left in the keychain.
    private let user = UUID().uuidString
    private var window: NSWindow!
    private lazy var start = GuideView.halfHour(.now)

    /// SwiftUI only makes what `found` reads while somebody has the screen read out.
    private func readAloud(_ isOn: Bool) { _ = NSApp.perform(Selector(("accessibilitySetValue:forAttribute:")), with: isOn as NSNumber, with: "AXEnhancedUserInterface") }

    override func setUp() async throws { readAloud(true) }
    override func tearDown() async throws { window?.contentView = nil; window = nil; readAloud(false) }

    /// A server whose channel 5 has nothing on, channel 6 one film that began before the guide and ends after it, channel 7 a minute of news, and channel 8 a film of six hours with one thing before it and two after it. The others have 24 half hours, "3.0" to "3.23".
    private func server(_ channels: @escaping @Sendable () -> Range<Int>) throws -> FakeServer {
        try FakeServer { [start] request in
            func program(_ channel: Int, _ name: String, _ from: Double, _ to: Double) -> String {
                #"{"Id":"\#(name)","Name":"Show \#(name)","Type":"Program","ChannelId":"c\#(channel)","StartDate":"\#(isoString(start.addingTimeInterval(from * 60)))","EndDate":"\#(isoString(start.addingTimeInterval(to * 60)))"}"#
            }
            switch request.path {
            case "/LiveTv/Channels":
                let list = channels().map { #"{"Id":"c\#($0)","Name":"Channel \#($0)","Type":"TvChannel"}"# }
                return .json(#"{"Items":["# + list.joined(separator: ",") + "]}")
            case "/LiveTv/Programs":
                let asked = (request.json["ChannelIds"] as? [String] ?? []).compactMap { Int($0.dropFirst()) }
                let list = asked.flatMap { channel in
                    switch channel {
                    case 5: [String]()
                    case 6: [program(6, "6.0", -90, 900)]
                    case 7: [program(7, "7.0", 30, 31)]
                    case 8: [program(8, "8.0", 0, 30), program(8, "8.1", 30, 400), program(8, "8.2", 400, 460), program(8, "8.3", 690, 720)]
                    default: (0 ..< 24).map { program(channel, "\(channel).\($0)", Double($0) * 30, Double($0) * 30 + 30) }
                    }
                }
                return .json(#"{"Items":["# + list.joined(separator: ",") + "]}")
            default: return .json("{}")
            }
        }
    }

    private func open(_ server: FakeServer, isReadAloud: Bool? = nil, _ name: String = #function) throws -> AppModel {
        let defaults = UserDefaults(suiteName: "tests.guide." + name)!
        defaults.removePersistentDomain(forName: "tests.guide." + name)
        let model = AppModel(defaults: defaults)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"guide","Version":"10.10.7"}"#.utf8)), url: server.url)
        addTeardownBlock { @MainActor in if let account = model.accounts.current { model.accounts.signOut(account) } }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: GuideView(isReadAloud: isReadAloud).environment(model))
        return model
    }

    /// What's there for someone who has the screen read out, and where in the window: programmes such as "3.0", and channels such as "Channel 3".
    private var found: [(name: String, frame: CGRect)] {
        window.contentView?.layoutSubtreeIfNeeded()
        var all: [(String, CGRect)] = []
        func walk(_ element: NSObject) {
            func ask(_ what: String) -> Any? { element.responds(to: Selector((what))) ? element.value(forKey: what) : nil }
            if ask("accessibilityRole") as? String == "AXButton", let frame = (ask("accessibilityFrame") as? NSValue)?.rectValue,
               let label = ["accessibilityLabel", "accessibilityTitle"].compactMap({ ask($0) as? String }).first(where: { $0.hasPrefix("Show ") || $0.hasPrefix("Play Channel ") }) {
                all.append((label.hasPrefix("Play ") ? String(label.dropFirst(5)) : String(label.dropFirst(5).prefix { $0.isNumber || $0 == "." }), window.convertFromScreen(frame)))
            }
            for child in ask("accessibilityChildren") as? [NSObject] ?? [] { walk(child) }
        }
        walk(window.contentView!)
        return all
    }
    private var shown: [String] { found.map(\.name).filter { !$0.hasPrefix("Channel") } }

    /// The first programme that isn't level with its channel's name, or isn't as far across as its time says.
    private var misplaced: String? {
        guard let all = hours?.documentView else { return "no hours" }
        let found = found, names = Dictionary(found.filter { $0.name.hasPrefix("Channel") }.map { ($0.name, $0.frame) }) { $1 }
        var count = 0
        for (name, frame) in found where !name.hasPrefix("Channel") {
            let parts = name.split(separator: ".").compactMap { Double($0) }, left = all.convert(frame, from: nil).minX
            if let channel = names["Channel \(Int(parts[0]))"] { count += 1; if abs(channel.midY - frame.midY) > 1 { return "\(name) at \(frame.midY), its channel at \(channel.midY)" } }
            if ![6, 7, 8].contains(parts[0]), abs(left - parts[1] * 180) > 1 { return "\(name) is \(left) points across" }
        }
        return count > 20 ? nil : "only \(count) programmes beside their channel"
    }
    private func checkPlaces(line: UInt = #line) async {
        _ = await eventually { self.misplaced == nil }
        XCTAssertNil(misplaced, line: line)
    }

    private func scrollView(inside view: NSView, _ fits: (NSScrollView) -> Bool) -> NSScrollView? {
        for child in view.subviews { if let scroll = child as? NSScrollView, fits(scroll) { return scroll }; if let found = scrollView(inside: child, fits) { return found } }
        return nil
    }
    /// The hours, which are inside what scrolls the channels.
    private var hours: NSScrollView? { scrollView(inside: window.contentView!) { ($0.documentView?.frame.width ?? 0) > 4000 && $0.superview?.enclosingScrollView != nil } }

    private func scroll(_ view: NSScrollView, x: CGFloat = 0, y: CGFloat = 0) {
        view.contentView.scroll(to: NSPoint(x: x, y: y))
        view.reflectScrolledClipView(view.contentView)
    }

    /// It takes a moment until it's as high as all the channels, because they arrive gently.
    private func grow(_ view: NSScrollView, to channels: Double) async {
        let isThere = await eventually { (view.documentView?.frame.height ?? 0) >= channels * 80 }
        XCTAssertTrue(isThere, "\(view.documentView?.frame.height ?? 0)")
    }

    func testOnlyWhatsInViewIsMade() async throws {
        let server = try server { 0 ..< 200 }
        _ = try open(server)
        let isThere = await eventually { self.shown.contains("0.0") }
        XCTAssertTrue(isThere)
        let first = shown
        XCTAssertLessThan(first.count, 200, "Of 4,700 programmes")
        // Everything that fits on the screen.
        for channel in 0 ..< 5 { for slot in 0 ..< 5 { XCTAssertTrue(first.contains("\(channel).\(slot)"), "\(channel).\(slot)") } }
        XCTAssertTrue(first.contains("6.0"))
        XCTAssertTrue(first.contains("7.0"))
        // Hours away, but a keyboard goes to the next one and from a line to the end of the one above, and only to what's there.
        XCTAssertTrue(first.contains("8.2"))
        XCTAssertTrue(first.contains("0.23"))
        XCTAssertFalse(first.contains("0.22"))
        await checkPlaces()

        let across = try XCTUnwrap(hours), down = try XCTUnwrap(across.superview?.enclosingScrollView)
        await grow(down, to: 200)
        scroll(down, y: down.documentView!.frame.height - down.contentView.bounds.height)
        let atTheEnd = await eventually { self.shown.contains("199.0") }
        XCTAssertTrue(atTheEnd)
        XCTAssertFalse(shown.contains("0.0"))
        await checkPlaces()
        scroll(across, x: across.documentView!.frame.width - across.contentView.bounds.width)
        let late = await eventually { self.shown.contains("199.22") }
        XCTAssertTrue(late)
        // A keyboard goes from the end of a line to the start of the next one.
        XCTAssertTrue(shown.contains("199.0"))
        XCTAssertFalse(shown.contains("199.1"))
        XCTAssertLessThan(shown.count, 200)
        await checkPlaces()
        scroll(down)
        // It began long before what's in view, and ends after it.
        let long = await eventually { self.shown.contains("6.0") && self.shown.contains("0.22") }
        XCTAssertTrue(long)
        XCTAssertTrue(shown.contains("8.2"))
        XCTAssertFalse(shown.contains("8.1"))
    }

    func testVoiceOverHasEveryProgramme() async throws {
        let server = try server { 0 ..< 20 }
        _ = try open(server, isReadAloud: true)
        let all = await eventually { self.shown.count == 16 * 24 + 6 }
        XCTAssertTrue(all, "\(shown.count) without scrolling")
        await checkPlaces()
    }

    func testAWindowWiderThanTheGuide() async throws {
        let server = try server { 0 ..< 20 }
        _ = try open(server)
        let isThere = await eventually { self.shown.contains("0.0") }
        XCTAssertTrue(isThere)
        let across = try XCTUnwrap(hours)
        scroll(across, x: across.documentView!.frame.width - across.contentView.bounds.width)
        let late = await eventually { self.shown.contains("0.22") && !self.shown.contains("0.1") }
        XCTAssertTrue(late)
        window.setContentSize(NSSize(width: 5000, height: 800))
        let all = await eventually { self.shown.filter { $0.hasPrefix("0.") }.count == 24 }
        XCTAssertTrue(all, "\(shown.filter { $0.hasPrefix("0.") }) in \(window.contentView!.bounds.width)")
        await checkPlaces()
    }

    func testAListOfChannelsThatGetsShorterStaysInView() async throws {
        let count = Number(200), server = try server { 0 ..< count.value }
        let model = try open(server)
        let isThere = await eventually { self.shown.contains("0.0") }
        XCTAssertTrue(isThere)
        let across = try XCTUnwrap(hours), down = try XCTUnwrap(across.superview?.enclosingScrollView)
        await grow(down, to: 200)
        scroll(down, y: 9000)
        let atTheEnd = await eventually { self.shown.contains("115.0") }
        XCTAssertTrue(atTheEnd)
        count.value = 20
        model.libraryChanged()
        let last = await eventually { self.shown.contains("19.0") && !self.shown.contains("115.0") }
        XCTAssertTrue(last)
        await checkPlaces()
        count.value = 0
        model.libraryChanged()
        let none = await eventually { self.shown.isEmpty }
        XCTAssertTrue(none)
        count.value = 30
        model.libraryChanged()
        let again = await eventually { self.shown.contains("0.0") }
        XCTAssertTrue(again)
    }
}

private final class Number: @unchecked Sendable {
    private let lock = NSLock()
    private var number: Int
    init(_ number: Int) { self.number = number }
    var value: Int { get { lock.withLock { number } } set { lock.withLock { number = newValue } } }
}
#endif
