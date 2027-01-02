import Combine
import SwiftUI

/// The icons in the bar that open a menu.
enum BarMenu { case account, devices, together, downloads }

/// One line of such a menu.
struct BarEntry: Identifiable {
    let id: String
    var title: String
    var isOn = false
    /// Nothing for a line that can only be read.
    var run: (@MainActor () -> Void)?

    init(_ title: String, id: String? = nil, isOn: Bool = false, run: (@MainActor () -> Void)? = nil) {
        self.id = id ?? title
        self.title = title
        self.isOn = isOn
        self.run = run
    }
}

/// Lines that belong together, set apart from the next ones.
struct BarPart {
    var title: String?
    var entries: [BarEntry]
}

// MARK: - What's in them

extension AppModel {
    /// What a menu holds, going by what's known now. The part that the server fills in comes last, so nothing is under it to be pushed away.
    func parts(of menu: BarMenu, isLooking: Bool = false, now: @escaping () -> Date = Date.init) -> [BarPart] {
        switch menu {
        case .account: accountParts(now: now)
        case .devices: deviceParts(isLooking)
        case .together: playback.sync.isActive ? groupParts : togetherParts(isLooking)
        case .downloads: downloadParts
        }
    }

    /// Asks the server for what a menu lists. Nothing for a menu that has it all already.
    func lookUp(for menu: BarMenu) -> (@MainActor () async -> Void)? {
        switch menu {
        case .account: nil
        case .devices: devices.refresh
        case .together: playback.sync.isActive ? nil : playback.sync.lookUp
        case .downloads: requests.isOn ? refreshRequests : nil
        }
    }

    private func refreshRequests() async { await requests.refresh() }

    private func accountParts(now: @escaping () -> Date) -> [BarPart] {
        var places = [BarEntry("Settings") { self.jump(to: .settings) }]
        if WrappedShow.isInSeason(now()) {
            places.insert(BarEntry("Wrapped") { if WrappedShow.isInSeason(now()) { self.openWrapped() } }, at: 0)
        }
        let people = accounts.all.map { account in
            let isOn = account.id == accounts.current?.id
            return BarEntry(name(account), id: account.id, isOn: isOn) { if !isOn { self.accounts.open(account) } }
        }
        return [
            BarPart(entries: places),
            BarPart(entries: people + [BarEntry("Add account") { self.accounts.showSignIn() }]),
            BarPart(entries: [BarEntry("Sign out") { if let account = self.accounts.current { self.accounts.signOut(account) } }]),
        ]
    }

    private func name(_ account: Account) -> String {
        let isAmbiguous = accounts.all.filter { $0.userName == account.userName }.count > 1
        return isAmbiguous ? "\(account.userName) on \(account.serverName)" : account.userName
    }

    private func deviceParts(_ isLooking: Bool) -> [BarPart] {
        let target = devices.target
        var others = devices.available
        // The one that's playing stays in the list, even when the server has just lost sight of it.
        if let target, !others.contains(where: { $0.id == target.id }) { others.append(target) }
        let names = others.map(\.name)
        let entries = others.map { device in
            // Two apps on one phone go by the same name.
            let isAmbiguous = names.filter { $0 == device.name }.count > 1
            return BarEntry([device.name, isAmbiguous ? device.client : nil].compactMap { $0 }.joined(separator: ", "), id: device.id, isOn: device.id == target?.id) { self.devices.choose(device) }
        }
        return [
            BarPart(title: "Play on", entries: [BarEntry(Platform.thisDevice, isOn: target == nil) { self.devices.choose(nil) }]),
            BarPart(entries: entries.isEmpty ? [BarEntry(isLooking ? "Looking for devices…" : "No other devices")] : entries.inOrder),
        ]
    }

    private func togetherParts(_ isLooking: Bool) -> [BarPart] {
        let groups = playback.sync.groups.map { group in BarEntry(group.groupName ?? "Group", id: group.id) { self.join(group) } }
        var parts = [BarPart(entries: groups.isEmpty ? [BarEntry(isLooking ? "Looking for groups…" : "No groups")] : groups.inOrder)]
        if user?.policy?.syncPlayAccess != "JoinGroups" { parts.insert(BarPart(entries: [BarEntry("Start a group", run: startGroup)]), at: 0) }
        parts[0].title = "SyncPlay"
        return parts
    }

    private var groupParts: [BarPart] {
        let sync = playback.sync
        var parts = [BarPart(entries: [BarEntry("Leave") { sync.leave() }])]
        if sync.canRejoin { parts[0].entries.insert(BarEntry("Back to the video") { sync.rejoin() }, at: 0) }
        if !sync.participants.isEmpty { parts.insert(BarPart(entries: sync.participants.map { BarEntry($0) }), at: 0) }
        parts[0].title = sync.groupName
        return parts
    }

    private func startGroup() {
        let name = "\(accounts.current?.userName ?? "My")’s group"
        Task { do { try await playback.sync.create(name: name); show("Started \(name). Anything you play now, everyone sees.") } catch { show("The server couldn't start a group.") } }
    }

    private func join(_ group: SyncGroup) { Task { do { try await playback.sync.join(group) } catch { show("That group couldn't be joined.") } } }
}

private extension [BarEntry] {
    /// The server lists them in another order every time.
    var inOrder: [BarEntry] { sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
}

extension [BarPart] {
    /// What an open menu goes on with once the server has answered. Nothing in it moves away from under a finger:
    /// what's new goes to the end, and what's gone keeps its place but can't be picked anymore.
    func filled(with new: [BarPart]) -> [BarPart] {
        guard count == new.count else { return new }
        return zip(self, new).map { old, new in
            guard new.entries.contains(where: { $0.run != nil }) else { return new }
            let known = old.entries.filter { $0.run != nil }
            let kept = known.map { entry in new.entries.first { $0.id == entry.id } ?? BarEntry(entry.title, id: entry.id) }
            return BarPart(title: new.title, entries: kept + new.entries.filter { entry in !known.contains { $0.id == entry.id } })
        }
    }
}

/// A menu from when it opens until it closes: it has what's known at once, and the rest as soon as the server has answered.
@MainActor
final class OpenMenu {
    private(set) var parts: [BarPart]

    private var calendarChanges: AnyCancellable?

    init(_ menu: BarMenu, _ model: AppModel, close: @escaping @MainActor () -> Void = {}, changed: @escaping @MainActor ([BarPart]) -> Void) {
        let lookUp = model.lookUp(for: menu)
        parts = model.parts(of: menu, isLooking: lookUp != nil)
        if menu == .account {
            // Don't move another action under the pointer when December starts or ends.
            let showing = WrappedShow.isInSeason(.now)
            calendarChanges = NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
                .receive(on: DispatchQueue.main)
                .sink { _ in if WrappedShow.isInSeason(.now) != showing { close() } }
        }
        guard let lookUp else { return }
        // The answer is kept for the next time, also when the menu is closed before it comes.
        Task { [weak self] in
            await lookUp()
            guard let self else { return }
            parts = parts.filled(with: model.parts(of: menu))
            changed(parts)
        }
    }
}

// MARK: - The icons

/// Watching together, playing on something else, search, what's downloading and who's signed in.
struct BarIcons: View {
    @Environment(AppModel.self) private var model
    var showsSearch = true

    var body: some View {
        let sync = model.playback.sync, target = model.devices.target
        HStack(spacing: 4) {
            if model.user?.policy?.syncPlayAccess != "None" { BarMenuButton(.together, "SyncPlay", value: sync.groupName, isOn: sync.isActive) { IconFace(symbol: "person.2", size: 18, isBright: $0) } }
            BarMenuButton(.devices, "Play on", value: target?.name, isOn: target != nil) { IconFace(symbol: "tv.badge.wifi", size: 18, isBright: $0) }
            if showsSearch { IconButton("magnifyingglass", "Search", size: 18) { model.search() } }
            // A phone has them at the foot of the screen.
            if !model.usesTabs { BarMenuButton(.downloads, "Downloads", isOn: model.page.route == .downloads) { DownloadsFace(isBright: $0) } }
            BarMenuButton(.account, "Account") { _ in
                Avatar(name: model.accounts.current?.userName ?? "", url: model.user.flatMap { model.client?.userImageURL($0) }, size: 30)
                    // As large as the others, so that all menus open at the same height.
                    .frame(width: 40, height: 40)
            }
            .padding(.leading, 3).padding(.trailing, -5)
        }
    }
}

/// An icon with a menu of the system under it.
private struct BarMenuButton<Face: View>: View {
    @Environment(AppModel.self) private var model
    let menu: BarMenu
    let name: String
    var value: String?
    var isOn = false
    /// Drawn brighter while the pointer is on it, its menu is open, or what it's for is on.
    @ViewBuilder let face: (Bool) -> Face
    @State private var isOpen = false
    @State private var hovering = false

    init(_ menu: BarMenu, _ name: String, value: String? = nil, isOn: Bool = false, @ViewBuilder face: @escaping (Bool) -> Face) {
        self.menu = menu
        self.name = name
        self.value = value
        self.isOn = isOn
        self.face = face
    }

    var body: some View {
        face(isOn || isOpen || hovering).accessibilityHidden(true)
            .overlay { MenuOpener(menu: menu, model: model, name: name, value: value, isOn: isOn, place: isOpen ? .init(page: model.page.id, showsPlayer: model.playback.showsPlayer) : nil, isOpen: $isOpen) }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.18), value: hovering)
    }
}

/// Where a menu was opened. Another device can start a video here meanwhile, and the menu has no place over that.
private struct MenuPlace: Equatable {
    let page: Page.ID
    let showsPlayer: Bool
}

/// The button itself has no looks of its own. SwiftUI's menus don't say when they open, and what they hold can't be looked up then.
private struct MenuOpener: PlatformViewRepresentable {
    let menu: BarMenu
    let model: AppModel
    let name: String
    let value: String?
    let isOn: Bool
    let place: MenuPlace?
    @Binding var isOpen: Bool

    private func make() -> MenuButton {
        let button = MenuButton()
        button.content = { [menu, model, weak button] changed in OpenMenu(menu, model, close: { button?.close() }, changed: changed) }
        return button
    }

    private func update(_ button: MenuButton) {
        button.opened = { isOpen = $0 }
        button.say(name, value: value, isOn: isOn)
        if let old = button.place, let place, old != place { button.close() }
        button.place = place
    }

    #if os(macOS)
    func makeNSView(context _: Context) -> MenuButton { make() }
    func updateNSView(_ button: MenuButton, context _: Context) { update(button) }
    static func dismantleNSView(_ button: MenuButton, coordinator _: ()) { button.close() }
    #else
    func makeUIView(context _: Context) -> MenuButton { make() }
    func updateUIView(_ button: MenuButton, context _: Context) { update(button) }
    static func dismantleUIView(_ button: MenuButton, coordinator _: ()) { button.close() }
    #endif
}

#if os(macOS)
private final class MenuButton: NSButton {
    var content: ((@escaping @MainActor ([BarPart]) -> Void) -> OpenMenu)?
    var opened: ((Bool) -> Void)?
    var place: MenuPlace?
    private var list: BarList?

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        (cell as? NSButtonCell)?.highlightsBy = []
        setAccessibilityRole(.menuButton)
        target = self
        action = #selector(open)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    func say(_ name: String, value: String?, isOn: Bool) {
        toolTip = name
        setAccessibilityLabel(name)
        setAccessibilityValue(value)
    }

    /// Stays here until the menu closes. This has to come from an event: what's waiting for the main thread would wait for the menu too if it came from there.
    @objc private func open() {
        guard list == nil, let content else { return }
        let list = BarList()
        self.list = list
        list.appearance = effectiveAppearance
        let menu = content { [weak list] in list?.show($0) }
        list.show(menu.parts)
        opened?(true)
        // Right under the icon, or a bit to the left where it would stick out of the window.
        let room = (window?.contentView?.bounds.maxX ?? .infinity) - convert(bounds, to: nil).minX - 8
        let corner = NSPoint(x: min(0, room - list.size.width), y: isFlipped ? bounds.maxY + 5 : -5)
        withExtendedLifetime(menu) { _ = list.popUp(positioning: nil, at: corner, in: self) }
        self.list = nil
        opened?(false)
    }

    func close() { list?.cancelTracking() }

    // Opens as soon as the button is down, so that one press can go on to a line and pick it.
    override func mouseDown(with _: NSEvent) { open() }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func keyDown(with event: NSEvent) { if event.keyCode == 125 { open() } else { super.keyDown(with: event) } }
    override func accessibilityPerformShowMenu() -> Bool { accessibilityPerformPress() }
    /// Whoever pressed it gets an answer now and not once the menu is closed.
    override func accessibilityPerformPress() -> Bool { perform(#selector(open), with: nil, afterDelay: 0); return true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Theme.radius, yRadius: Theme.radius).fill() }
}

/// The menu on a Mac. Its lines can change while it's open.
final class BarList: NSMenu {
    private enum Row {
        case line, heading(String), entry(BarEntry)
        var item: NSMenuItem {
            switch self {
            case .line: .separator()
            case let .heading(title): .sectionHeader(title: title)
            case let .entry(entry): Line(entry)
            }
        }
    }

    private final class Line: NSMenuItem {
        var entry: BarEntry { didSet { update() } }
        init(_ entry: BarEntry) {
            self.entry = entry
            super.init(title: "", action: #selector(pick), keyEquivalent: "")
            target = self
            update()
        }

        @available(*, unavailable) required init(coder _: NSCoder) { fatalError() }

        private func update() {
            title = entry.title
            state = entry.isOn ? .on : .off
            isEnabled = entry.run != nil
        }

        @objc private func pick() { MainActor.assumeIsolated { entry.run?() } }
    }

    init() { super.init(title: ""); autoenablesItems = false }
    @available(*, unavailable) required init(coder _: NSCoder) { fatalError() }

    /// Lines that are there already are changed where they are, so the one that's lit stays lit.
    func show(_ parts: [BarPart]) {
        let rows = parts.enumerated().flatMap { place, part in (place > 0 ? [Row.line] : []) + (part.title.map { [.heading($0)] } ?? []) + part.entries.map { .entry($0) } }
        for (place, row) in rows.enumerated() {
            let old = place < numberOfItems ? items[place] : nil
            switch row {
            case let .entry(entry): if let line = old as? Line { line.entry = entry; continue }
            case let .heading(title): if let old, old.isSectionHeader { old.title = title; continue }
            case .line: if old?.isSeparatorItem == true { continue }
            }
            while numberOfItems > place { removeItem(at: place) }
            addItem(row.item)
        }
        while numberOfItems > rows.count { removeItem(at: rows.count) }
    }
}
#else
private final class MenuButton: UIButton {
    var content: ((@escaping @MainActor ([BarPart]) -> Void) -> OpenMenu)?
    var opened: ((Bool) -> Void)?
    var place: MenuPlace?
    private var open: OpenMenu?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isContextMenuInteractionEnabled = true
        showsMenuAsPrimaryAction = true
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    func say(_ name: String, value: String?, isOn: Bool) {
        accessibilityLabel = name
        accessibilityValue = value
        isSelected = isOn
    }

    func close() { if open != nil { contextMenuInteraction?.dismissMenu() } }

    override func contextMenuInteraction(_: UIContextMenuInteraction, configurationForMenuAtLocation _: CGPoint) -> UIContextMenuConfiguration? {
        guard let content else { return nil }
        let menu = content { [weak self] parts in self?.contextMenuInteraction?.updateVisibleMenu { _ in UIMenu(parts) } }
        open = menu
        let configuration = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in UIMenu(menu.parts) }
        configuration.preferredMenuElementOrder = .fixed
        return configuration
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        opened?(true)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        open = nil
        opened?(false)
    }
}

extension UIMenu {
    convenience init(_ parts: [BarPart]) {
        self.init(children: parts.map { part in
            UIMenu(title: part.title ?? "", options: .displayInline, children: part.entries.map { entry in
                UIAction(title: entry.title, attributes: entry.run == nil ? .disabled : [], state: entry.isOn ? .on : .off) { _ in entry.run?() }
            })
        })
    }
}
#endif
