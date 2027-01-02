import XCTest
@testable import Bloom

/// The menus under the icons at the top.
@MainActor final class BarMenuTests: XCTestCase {
    private func model(_ name: String = #function, tabs: Bool = false, _ answer: @escaping @Sendable (FakeServer.Request) -> FakeServer.Reply = { _ in .json("{}") }) throws -> AppModel {
        let defaults = UserDefaults(suiteName: "tests.bar." + name)!
        defaults.removePersistentDomain(forName: "tests.bar." + name)
        let model = AppModel(defaults: defaults), server = try FakeServer(answer)
        model.useTabs(tabs)
        try signIn("Test", "one", model, server)
        addTeardownBlock { @MainActor in withExtendedLifetime(server) { for account in model.accounts.all { model.accounts.signOut(account) } } }
        model.playback.use(model.client)
        return model
    }

    private func signIn(_ name: String, _ id: String, on serverName: String = "Home", _ model: AppModel, _ server: FakeServer) throws {
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(id)","Name":"\#(name)"}}"#.utf8))
        let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"bar-\#(serverName)","Version":"12.1.0","ServerName":"\#(serverName)"}"#.utf8))
        model.accounts.add(result, info: info, url: server.url)
    }

    private func titles(_ parts: [BarPart]) -> [[String]] { parts.map { $0.entries.map(\.title) } }
    private func pick(_ title: String, _ parts: [BarPart]) throws { try XCTUnwrap(parts.flatMap(\.entries).first { $0.title == title }?.run)() }
    private func session(_ id: String, _ name: String, _ app: String = "Jellyfin", user: String = "one") -> String { #"{"Id":"\#(id)","UserId":"\#(user)","DeviceName":"\#(name)","Client":"\#(app)","DeviceId":"d\#(id)","SupportsRemoteControl":true,"PlayableMediaTypes":["Video"]}"# }

    private func join(_ model: AppModel, _ people: [String]) {
        let names = people.map { "\"\($0)\"" }.joined(separator: ",")
        model.playback.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":[\#(names)]}}"#.utf8)))
    }

    // MARK: The account

    func testTheAccountMenuLeadsEverywhere() throws {
        let model = try model()
        let calendar = Calendar(identifier: .gregorian)
        let newYear = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        var now = newYear.addingTimeInterval(-1)
        let december = model.parts(of: .account, now: { now })
        XCTAssertEqual(titles(december), [["Wrapped", "Settings"], ["Test", "Add account"], ["Sign out"]])
        XCTAssertNil(model.lookUp(for: .account))
        try pick("Wrapped", december)
        // It lies over the page, which stays as it was.
        XCTAssertNotNil(model.wrapped)
        XCTAssertEqual(model.page.route, .home)
        model.wrapped = nil
        now = newYear
        try pick("Wrapped", december)
        XCTAssertNil(model.wrapped, "An action left over from December must expire too")
        let january = model.parts(of: .account, now: { now })
        XCTAssertEqual(titles(january), [["Settings"], ["Test", "Add account"], ["Sign out"]])
        let nextDecember = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 12, day: 1)))
        XCTAssertFalse(WrappedShow.isInSeason(nextDecember.addingTimeInterval(-1)))
        XCTAssertTrue(WrappedShow.isInSeason(nextDecember))
        try pick("Settings", january)
        XCTAssertEqual(model.page.route, .settings)
        try pick("Add account", model.parts(of: .account))
        XCTAssertNil(model.client)
        XCTAssertEqual(model.accounts.all.count, 1)
    }

    func testTheDownloadsMenuLeadsToAllOfThem() throws {
        let model = try model()
        XCTAssertEqual(titles(model.parts(of: .downloads)), [["Nothing is downloading"], ["All downloads"]])
        XCTAssertNil(model.lookUp(for: .downloads), "Without Seerr there's nothing to ask for")
        XCTAssertNil(model.downloadShare)
        try pick("All downloads", model.parts(of: .downloads))
        XCTAssertEqual(model.page.route, .downloads)
    }

    func testAnotherAccountIsOnePickAway() throws {
        let model = try model(), server = try FakeServer { _ in .json("{}") }
        try signIn("Anna", "two", model, server)
        var people = model.parts(of: .account)[1].entries
        XCTAssertEqual(people.map(\.title), ["Test", "Anna", "Add account"])
        XCTAssertEqual(people.map(\.isOn), [false, true, false])
        // Picking the one that's signed in already leaves everything as it is.
        let connection = model.accounts.connection
        try pick("Anna", model.parts(of: .account))
        XCTAssertEqual(model.accounts.connection, connection)
        try pick("Test", model.parts(of: .account))
        XCTAssertEqual(model.accounts.current?.userName, "Test")
        // The same name on two servers says which is which.
        try signIn("Test", "three", on: "Cabin", model, server)
        people = model.parts(of: .account)[1].entries
        XCTAssertEqual(people.map(\.title), ["Test on Home", "Anna", "Test on Cabin", "Add account"])
        try pick("Sign out", model.parts(of: .account))
        XCTAssertEqual(model.accounts.all.map(\.userName), ["Test", "Anna"])
    }

    // MARK: Devices

    func testDevicesFillInWhileTheMenuIsOpen() async throws {
        let sessions = "[" + [session("2", "Living room TV"), session("3", "Somebody else's TV", user: "two"), session("1", "iPad")].joined(separator: ",") + "]"
        let model = try model { $0.path == "/Sessions" ? .late(sessions, seconds: 0.3) : .json("{}") }
        var told: [[[String]]] = []
        let menu = OpenMenu(.devices, model) { told.append(self.titles($0)) }
        XCTAssertEqual(menu.parts.first?.title, "Play on")
        XCTAssertEqual(titles(menu.parts), [[Platform.thisDevice], ["Looking for devices…"]])
        XCTAssertNil(menu.parts[1].entries[0].run)
        let filled = await eventually { !told.isEmpty }
        XCTAssertTrue(filled)
        XCTAssertEqual(told, [[[Platform.thisDevice], ["iPad", "Living room TV"]]])
        XCTAssertEqual(menu.parts[0].entries.map(\.isOn), [true])
        try pick("iPad", menu.parts)
        XCTAssertEqual(model.devices.target?.id, "1")
        // The next time it's all there at once, with the right one marked.
        let next = OpenMenu(.devices, model) { _ in }
        XCTAssertEqual(titles(next.parts), [[Platform.thisDevice], ["iPad", "Living room TV"]])
        XCTAssertEqual(next.parts.flatMap(\.entries).filter(\.isOn).map(\.title), ["iPad"])
        try pick(Platform.thisDevice, next.parts)
        XCTAssertNil(model.devices.target)
    }

    func testNoDevicesSaysSo() async throws {
        let model = try model { _ in .json("[]") }
        var isDone = false
        let menu = OpenMenu(.devices, model) { _ in isDone = true }
        let filled = await eventually { isDone }
        XCTAssertTrue(filled)
        XCTAssertEqual(titles(menu.parts), [[Platform.thisDevice], ["No other devices"]])
    }

    /// A menu that's closed before the answer comes leaves what it found for the next one.
    func testTheAnswerIsKeptForTheNextMenu() async throws {
        let sessions = "[" + session("1", "iPad") + "]"
        let model = try model { $0.path == "/Sessions" ? .late(sessions, seconds: 0.2) : .json("{}") }
        var wasTold = false
        var menu: OpenMenu? = OpenMenu(.devices, model) { _ in wasTold = true }
        XCTAssertNotNil(menu)
        menu = nil
        let found = await eventually { !model.devices.available.isEmpty }
        XCTAssertTrue(found)
        XCTAssertFalse(wasTold)
        // Stopping the other device keeps the list, and another account starts without one.
        model.devices.disconnect()
        XCTAssertEqual(titles(model.parts(of: .devices))[1], ["iPad"])
        model.devices.forget()
        XCTAssertEqual(titles(model.parts(of: .devices))[1], ["No other devices"])
    }

    func testTwoAppsOnOneDeviceAreToldApart() async throws {
        let sessions = "[" + [session("1", "iPhone", "Swiftfin"), session("2", "iPhone", "Bloom"), session("3", "TV")].joined(separator: ",") + "]"
        let model = try model { $0.path == "/Sessions" ? .json(sessions) : .json("{}") }
        await model.devices.refresh()
        XCTAssertEqual(titles(model.parts(of: .devices))[1], ["iPhone, Bloom", "iPhone, Swiftfin", "TV"])
    }

    // MARK: Nothing moves under a finger

    func testAnOpenMenuKeepsItsLinesWhereTheyAre() throws {
        let head = BarPart(title: "Play on", entries: [BarEntry("This Mac", run: {})])
        func parts(_ names: [String]) -> [BarPart] { [head, BarPart(entries: names.isEmpty ? [BarEntry("None")] : names.map { BarEntry($0, run: {}) })] }
        // What's new goes to the end, wherever the server puts it.
        XCTAssertEqual(titles(parts(["B", "D"]).filled(with: parts(["A", "B", "C", "D"]))), [["This Mac"], ["B", "D", "A", "C"]])
        // What's gone stays, and can't be picked.
        let gone = parts(["A", "B", "C"]).filled(with: parts(["C", "B"]))
        XCTAssertEqual(titles(gone), [["This Mac"], ["A", "B", "C"]])
        XCTAssertEqual(gone[1].entries.map { $0.run != nil }, [false, true, true])
        // With nothing left it says so.
        XCTAssertEqual(titles(parts(["A", "B"]).filled(with: parts([]))), [["This Mac"], ["None"]])
        // The line that said so makes way for the first one that's found.
        XCTAssertEqual(titles(parts([]).filled(with: parts(["A"]))), [["This Mac"], ["A"]])
    }

    // MARK: Watching together

    func testGroupsCanBeJoinedAndStarted() async throws {
        let model = try model { request in
            request.path == "/SyncPlay/List" ? .json(#"[{"GroupId":"b","GroupName":"Sunday"},{"GroupId":"a","GroupName":"Friday"}]"#) : request.path.hasPrefix("/SyncPlay") ? .status(204) : .json("{}")
        }
        var isDone = false
        let menu = OpenMenu(.together, model) { _ in isDone = true }
        XCTAssertEqual(menu.parts.first?.title, "SyncPlay")
        XCTAssertEqual(titles(menu.parts), [["Start a group"], ["Looking for groups…"]])
        let filled = await eventually { isDone }
        XCTAssertTrue(filled)
        XCTAssertEqual(titles(menu.parts), [["Start a group"], ["Friday", "Sunday"]])
        try pick("Start a group", menu.parts)
        let started = await eventually { model.notice != nil }
        XCTAssertTrue(started)
        XCTAssertEqual(model.notice?.text, "Started Test’s group. Anything you play now, everyone sees.")
    }

    func testSomeoneWhoMayOnlyJoinCantStartOne() throws {
        let model = try model()
        model.user = try JSONDecoder.jellyfin.decode(User.self, from: Data(#"{"Id":"one","Name":"Test","Policy":{"SyncPlayAccess":"JoinGroups"}}"#.utf8))
        let parts = model.parts(of: .together)
        XCTAssertEqual(titles(parts), [["No groups"]])
        XCTAssertEqual(parts[0].title, "SyncPlay")
    }

    func testAGroupShowsWhosInItAndTheWayOut() throws {
        let model = try model { _ in .status(204) }
        join(model, ["Anna", "Test"])
        let parts = model.parts(of: .together)
        XCTAssertNil(model.lookUp(for: .together))
        XCTAssertEqual(parts.map(\.title), ["Friday", nil])
        XCTAssertEqual(titles(parts), [["Anna", "Test"], ["Leave"]])
        XCTAssertEqual(parts[0].entries.map { $0.run != nil }, [false, false])
        try pick("Leave", parts)
        XCTAssertFalse(model.playback.sync.isActive)
        XCTAssertEqual(titles(model.parts(of: .together)), [["Start a group"], ["No groups"]])
    }

    #if os(macOS)
    /// The line under the pointer is still the same one after the rest has come in.
    func testTheMacsMenuChangesInPlace() throws {
        var picked: [String] = []
        func entry(_ name: String, _ isOn: Bool = false) -> BarEntry { BarEntry(name, isOn: isOn) { picked.append(name) } }
        let list = BarList(), head = BarPart(title: "Play on", entries: [entry("This Mac", true)])
        list.show([head, BarPart(entries: [entry("TV")])])
        let before = list.items
        XCTAssertEqual(before.map(\.title), ["Play on", "This Mac", "", "TV"])
        XCTAssertTrue(before[0].isSectionHeader && before[2].isSeparatorItem)
        XCTAssertEqual(before.map(\.state), [.off, .on, .off, .off])
        list.show([head, BarPart(entries: [BarEntry("TV"), entry("iPad")])])
        XCTAssertEqual(list.items.map(\.title), ["Play on", "This Mac", "", "TV", "iPad"])
        XCTAssertTrue(zip(before, list.items).allSatisfy { $0 === $1 })
        XCTAssertFalse(list.items[3].isEnabled)
        list.performActionForItem(at: 4)
        XCTAssertEqual(picked, ["iPad"])
        list.show([head, BarPart(entries: [BarEntry("No other devices")])])
        XCTAssertEqual(list.items.map(\.title), ["Play on", "This Mac", "", "No other devices"])
        // An open menu draws a blank line where a styled title is taken away again.
        XCTAssertTrue(list.items.allSatisfy { $0.attributedTitle == nil })
        // The note's own line becomes a device that can be picked.
        list.show([head, BarPart(entries: [entry("Bedroom")])])
        XCTAssertEqual(list.items.map(\.title), ["Play on", "This Mac", "", "Bedroom"])
        XCTAssertTrue(before[3] === list.items[3] && list.items[3].isEnabled)
        // A menu with other parts is put together again.
        list.show([BarPart(entries: [entry("Leave")])])
        XCTAssertEqual(list.items.map(\.title), ["Leave"])
    }
    #else
    func testThePhonesMenuHasEveryLine() throws {
        let menu = UIMenu([BarPart(title: "Play on", entries: [BarEntry("This iPhone", isOn: true) {}]), BarPart(entries: [BarEntry("No other devices")])])
        let parts = try menu.children.map { try XCTUnwrap($0 as? UIMenu) }
        XCTAssertEqual(parts.map(\.title), ["Play on", ""])
        XCTAssertTrue(parts.allSatisfy { $0.options.contains(.displayInline) })
        let lines = parts.flatMap(\.children).compactMap { $0 as? UIAction }
        XCTAssertEqual(lines.map(\.title), ["This iPhone", "No other devices"])
        XCTAssertEqual(lines.map(\.state), [.on, .off])
        XCTAssertEqual(lines.map { $0.attributes.contains(.disabled) }, [false, true])
    }
    #endif
}
