import XCTest
@testable import Bloom

/// What this account plays on its other devices, seen and controlled from here.
@MainActor final class DevicesTests: XCTestCase {
    /// The server's list of sessions, which a test can change while the app is asking.
    private final class House: @unchecked Sendable {
        private let lock = NSLock()
        private var list = "[]"
        var sessions: String { get { lock.withLock { list } } set { lock.withLock { list = newValue } } }
    }

    private let house = House()
    private var server: FakeServer!

    private func model(_ name: String = #function) throws -> AppModel {
        let defaults = UserDefaults(suiteName: "tests.devices." + name)!
        defaults.removePersistentDomain(forName: "tests.devices." + name)
        let house = house
        server = try FakeServer { request in
            switch request.path {
            case "/Sessions": .json(house.sessions)
            case "/Items/dune", "/Items/sicario": .json(#"{"Id":"\#(request.path.dropFirst(7))","Name":"Film","Type":"Movie","RunTimeTicks":72000000000}"#)
            case let path where path.hasPrefix("/Sessions/"): .status(204)
            default: .json("{}")
            }
        }
        let model = AppModel(defaults: defaults)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"0a1b","Name":"Test"}}"#.utf8))
        let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"devices","Version":"12.1.0","ServerName":"Home"}"#.utf8))
        model.accounts.add(result, info: info, url: server.url)
        addTeardownBlock { @MainActor in model.devices.forget(); for account in model.accounts.all { model.accounts.signOut(account) } }
        model.playback.use(model.client)
        return model
    }

    private func json(_ id: String, _ name: String, user: String = "0a1b", item: String? = "dune", type: String = "Movie", at seconds: Double = 0, isPaused: Bool = false, volume: Int = 50, isConnected: Bool = true) -> String {
        let playing = item.map { #","NowPlayingItem":{"Id":"\#($0)","Name":"\#($0)","Type":"\#(type)","RunTimeTicks":72000000000}"# } ?? ""
        return #"{"Id":"\#(id)","UserId":"\#(user)","DeviceName":"\#(name)","DeviceId":"d\#(id)","SupportsRemoteControl":\#(isConnected),"PlayableMediaTypes":["Video"],"SupportedCommands":["SetVolume"]\#(playing),"PlayState":{"PositionTicks":\#(Int64(seconds * 10_000_000)),"CanSeek":true,"IsPaused":\#(isPaused),"VolumeLevel":\#(volume)}}"#
    }

    private func sessions(_ all: String...) throws -> [RemoteSession] { try JSONDecoder.jellyfin.decode([RemoteSession].self, from: Data("[\(all.joined(separator: ","))]".utf8)) }
    private func one(_ text: String) throws -> RemoteSession { try sessions(text)[0] }

    // MARK: Whose they are

    /// The server tells an administrator about everybody's devices.
    func testOtherPeoplesDevicesAreLeftOut() async throws {
        let model = try model()
        house.sessions = "[" + [json("1", "TV", user: "0A-1B"), json("2", "Bobs MacBook Pro", user: "9f9f"), json("3", "iPad", item: nil)].joined(separator: ",") + "]"
        await model.devices.refresh()
        XCTAssertEqual(model.devices.available.map(\.name), ["TV", "iPad"])
        XCTAssertEqual(model.devices.playing.map(\.deviceName), ["TV"])
    }

    /// A device that can't be told anything is still seen, but nothing can be sent to it.
    func testADeviceThatIsntConnectedIsOnlySeen() async throws {
        let model = try model()
        house.sessions = "[\(json("1", "Old TV", isConnected: false))]"
        await model.devices.refresh()
        XCTAssertEqual(model.devices.available, [])
        XCTAssertEqual(model.devices.bar?.deviceName, "Old TV")
        XCTAssertEqual(model.devices.bar?.canControl, false)
        XCTAssertEqual(model.devices.bar?.takes("SetVolume"), false)
    }

    func testOnlyThisAccountHasASayInWhatPlaysHere() async throws {
        let model = try model()
        func send(_ type: String, _ data: String) { model.handle(.init(type: type, data: Data(data.utf8))) }
        let volume = model.playback.volume
        send("GeneralCommand", #"{"Name":"SetVolume","ControllingUserId":"9f9f","Arguments":{"Volume":"13"}}"#)
        XCTAssertEqual(model.playback.volume, volume)
        send("GeneralCommand", #"{"Name":"SetVolume","ControllingUserId":"0A-1B","Arguments":{"Volume":"13"}}"#)
        XCTAssertEqual(model.playback.volume, 13)
        // The server itself has no name.
        send("GeneralCommand", #"{"Name":"SetVolume","ControllingUserId":"00000000-0000-0000-0000-000000000000","Arguments":{"Volume":"14"}}"#)
        XCTAssertEqual(model.playback.volume, 14)
        send("GeneralCommand", #"{"Name":"SetVolume","Arguments":{"Volume":"15"}}"#)
        XCTAssertEqual(model.playback.volume, 15)
        // A message from whoever runs the server is for everybody.
        send("GeneralCommand", #"{"Name":"DisplayMessage","ControllingUserId":"9f9f","Arguments":{"Text":"Back in five minutes"}}"#)
        XCTAssertEqual(model.notice?.text, "Back in five minutes")
        send("Play", #"{"ItemIds":["dune"],"PlayCommand":"PlayNow","ControllingUserId":"9f9f"}"#)
        send("Playstate", #"{"Command":"Stop","ControllingUserId":"9f9f"}"#)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.requests(to: "/Items").count, 0)
        send("Play", #"{"ItemIds":["dune"],"PlayCommand":"PlayNow","ControllingUserId":"0a1b"}"#)
        let asked = await eventually { self.server.requests(to: "/Items").count == 1 }
        XCTAssertTrue(asked)
    }

    func testWhatAnotherDeviceAsksForLeavesTheControlsAlone() throws {
        let model = try model()
        func send(_ command: String, from user: String) { model.handle(.init(type: "Playstate", data: Data(#"{"Command":"\#(command)","ControllingUserId":"\#(user)"}"#.utf8))) }
        XCTAssertFalse(model.playback.isSteered)
        send("Pause", from: "9f9f")
        XCTAssertFalse(model.playback.isSteered)
        send("Pause", from: "0a1b")
        XCTAssertTrue(model.playback.isSteered)
        // A pause a little later is somebody's here.
        model.playback.steeredAt = .now - 5
        XCTAssertFalse(model.playback.isSteered)
    }

    // MARK: Counting on

    func testItCountsOnBetweenAnswers() throws {
        let start = Date(timeIntervalSince1970: 1000)
        var player = RemotePlayer(try one(json("1", "TV", at: 100)), at: start)
        XCTAssertEqual(player.position(at: start + 4), 104)
        // The device only says where it is every ten seconds, and the server repeats that until then.
        player.hear(try one(json("1", "TV", at: 100)), at: start + 5)
        XCTAssertEqual(player.position(at: start + 6), 106)
        // This is from somewhere since the last time it was asked, so it says nothing new.
        player.hear(try one(json("1", "TV", at: 108)), at: start + 10)
        XCTAssertEqual(player.position(at: start + 10), 110)
        // Someone went back on the device itself, and then ahead.
        player.hear(try one(json("1", "TV", at: 80)), at: start + 15)
        XCTAssertEqual(player.position(at: start + 15), 80)
        player.hear(try one(json("1", "TV", at: 900)), at: start + 20)
        XCTAssertEqual(player.position(at: start + 20), 900)
        // It holds still when it's paused, at the place it says.
        player.hear(try one(json("1", "TV", at: 902, isPaused: true)), at: start + 25)
        XCTAssertEqual(player.position(at: start + 60), 902)
        // Never past the end.
        player.hear(try one(json("1", "TV", at: 7190)), at: start + 65)
        XCTAssertEqual(player.position(at: start + 500), 7200)
        // Another film starts over.
        player.hear(try one(json("1", "TV", item: "sicario", at: 3)), at: start + 505)
        XCTAssertEqual(player.position(at: start + 505), 3)
    }

    /// What's asked for shows at once, and the server's older answer doesn't undo it.
    func testWhatWasAskedForHoldsUntilTheDeviceFollows() throws {
        let start = Date(timeIntervalSince1970: 1000), before = try one(json("1", "TV", at: 100, volume: 50))
        var player = RemotePlayer(before, at: start)
        player.pause(true, at: start + 5)
        player.setVolume(20, at: start + 5)
        player.hear(before, at: start + 6)
        XCTAssertTrue(player.isPaused)
        XCTAssertEqual(player.volume, 20)
        XCTAssertEqual(player.position(at: start + 7), 105)
        // One that never follows has the last word in the end.
        player.hear(before, at: start + 14)
        XCTAssertFalse(player.isPaused)
        XCTAssertEqual(player.volume, 50)
        player.seek(to: 3000, at: start + 20)
        player.hear(try one(json("1", "TV", at: 118)), at: start + 21)
        XCTAssertEqual(player.position(at: start + 21), 3001)
        player.hear(try one(json("1", "TV", at: 3002)), at: start + 23)
        XCTAssertEqual(player.position(at: start + 23), 3003)
        player.hear(try one(json("1", "TV", at: 3010)), at: start + 31)
        XCTAssertEqual(player.position(at: start + 31), 3011)
    }

    // MARK: The bar

    func testTheBarShowsWhatsOnElsewhereAndCanBePutAway() throws {
        let model = try model(), devices = model.devices, start = Date.now
        XCTAssertFalse(model.showsFooter)
        devices.take(try sessions(json("1", "iPad", isPaused: true), json("2", "TV")), at: start)
        // One that's moving goes before one that's paused.
        XCTAssertEqual(devices.bar?.deviceName, "TV")
        XCTAssertTrue(model.showsFooter)
        // Playing something here still plays it here.
        XCTAssertNil(devices.target)
        // It stays with that one when it's paused.
        devices.take(try sessions(json("1", "iPad"), json("2", "TV", isPaused: true)), at: start + 5)
        XCTAssertEqual(devices.bar?.deviceName, "TV")
        devices.putAway()
        XCTAssertEqual(devices.bar?.deviceName, "iPad")
        devices.putAway()
        XCTAssertNil(devices.bar)
        XCTAssertFalse(model.showsFooter)
        // The next episode doesn't bring it back, and what's played after a break does.
        devices.take(try sessions(json("2", "TV", item: "two")), at: start + 10)
        XCTAssertNil(devices.bar)
        devices.take([], at: start + 20)
        devices.take([], at: start + 90)
        devices.take(try sessions(json("2", "TV", item: "three")), at: start + 95)
        XCTAssertEqual(devices.bar?.deviceName, "TV")
    }

    func testAChosenDeviceIsInTheBarWithNothingOn() throws {
        let model = try model(), devices = model.devices, tv = try one(json("1", "TV", item: nil))
        devices.take([tv])
        XCTAssertNil(devices.bar)
        devices.choose(tv)
        XCTAssertEqual(devices.bar?.deviceName, "TV")
        XCTAssertNil(devices.bar?.item)
        XCTAssertTrue(model.showsFooter)
        devices.take(try sessions(json("1", "TV")))
        XCTAssertEqual(devices.bar?.item?.id, "dune")
        devices.putAway()
        XCTAssertNil(devices.target)
        XCTAssertNil(devices.bar)
    }

    // MARK: The page

    /// Between two episodes nothing is on for a moment.
    func testThePageStaysThroughTheNextEpisodeAndLeavesAtTheEnd() throws {
        let model = try model(), devices = model.devices, start = Date.now
        devices.take(try sessions(json("1", "TV", item: "one", type: "Episode")), at: start)
        model.open(.elsewhere)
        XCTAssertFalse(model.showsFooter)
        devices.take(try sessions(json("1", "TV", item: nil)), at: start + 2)
        XCTAssertEqual(devices.shown?.item?.id, "one")
        devices.take(try sessions(json("1", "TV", item: "two", type: "Episode")), at: start + 4)
        XCTAssertEqual(devices.shown?.item?.id, "two")
        XCTAssertEqual(model.page.route, .elsewhere)
        devices.take(try sessions(json("1", "TV", item: nil)), at: start + 9)
        devices.take([], at: start + 15)
        XCTAssertNil(devices.shown)
        XCTAssertEqual(model.stack.map(\.route), [.home])
    }

    func testStoppingItDoesntWaitForTheServer() async throws {
        let model = try model(), devices = model.devices
        devices.take(try sessions(json("1", "TV")))
        model.open(.elsewhere)
        devices.stop(try XCTUnwrap(devices.shown))
        XCTAssertEqual(devices.playing, [])
        XCTAssertEqual(model.page.route, .home)
        // The server hasn't heard yet.
        devices.take(try sessions(json("1", "TV")))
        XCTAssertNil(devices.bar)
        let told = await eventually { self.server.requests(to: "/Sessions/1/Playing/Stop").count == 1 }
        XCTAssertTrue(told)
    }

    func testADeviceThatWasSwitchedOffGoes() throws {
        let devices = try model().devices, start = Date.now, both = try sessions(json("1", "TV", at: 100), json("2", "iPad", at: 50, isPaused: true))
        for seconds in stride(from: 0.0, through: 44, by: 4) { devices.take(both, at: start + seconds) }
        XCTAssertEqual(devices.playing.map(\.deviceName), ["TV", "iPad"])
        devices.take(both, at: start + 46)
        devices.take(both, at: start + 52)
        // What's paused is allowed to stand still.
        XCTAssertEqual(devices.playing.map(\.deviceName), ["iPad"])
        devices.take(try sessions(json("1", "TV", at: 110), json("2", "iPad", at: 50, isPaused: true)), at: start + 60)
        XCTAssertEqual(devices.playing.map(\.deviceName), ["iPad", "TV"])
    }

    func testStoppingOneDeviceMovesThePageOnToTheOther() throws {
        let model = try model(), devices = model.devices
        devices.take(try sessions(json("1", "TV"), json("2", "iPad", isPaused: true)))
        model.open(.elsewhere)
        devices.stop(try XCTUnwrap(devices.shown))
        XCTAssertEqual(devices.shown?.deviceName, "iPad")
        XCTAssertEqual(model.page.route, .elsewhere)
        devices.stop(try XCTUnwrap(devices.shown))
        XCTAssertEqual(model.page.route, .home)
    }

    func testCommandsGoToTheDeviceThatsShown() async throws {
        let model = try model(), devices = model.devices
        devices.take(try sessions(json("1", "TV", at: 100), json("2", "iPad", at: 500, isPaused: true)))
        let ipad = try XCTUnwrap(devices.playing.last)
        devices.show(ipad)
        devices.togglePlay(ipad)
        XCTAssertEqual(devices.shown?.isPaused, false)
        devices.seek(ipad, to: 60)
        for volume in 20 ... 40 { devices.setVolume(ipad, volume) }
        let told = await eventually { self.server.requests(to: "/Sessions/2/Playing/Unpause").count == 1 && self.server.requests(to: "/Sessions/2/Playing/Seek").count == 1 && !self.server.requests(to: "/Sessions/2/Command").isEmpty }
        XCTAssertTrue(told)
        XCTAssertEqual(server.requests(to: "/Sessions/2/Playing/Seek").first?.query["seekPositionTicks"], "600000000")
        // A drag is one change of volume.
        XCTAssertEqual(server.requests(to: "/Sessions/2/Command").compactMap { ($0.json["Arguments"] as? [String: String])?["Volume"] }, ["40"])
    }

    func testPlayHereTakesOverWhatIsOnByThen() async throws {
        let model = try model(), devices = model.devices
        devices.take(try sessions(json("1", "TV", at: 7000)))
        devices.playHere(try XCTUnwrap(devices.playing.first))
        // It ends before the server has said what it is.
        devices.take(try sessions(json("1", "TV", item: "sicario", at: 12)))
        let asked = await eventually { !self.server.requests(to: "/Items/sicario/PlaybackInfo").isEmpty }
        XCTAssertTrue(asked)
        XCTAssertEqual(Double(server.requests(to: "/Items/sicario/PlaybackInfo").first?.json["StartTimeTicks"] as? Int64 ?? 0) / 10_000_000, 12, accuracy: 5)
        XCTAssertTrue(server.requests(to: "/Items/dune/PlaybackInfo").isEmpty)
        XCTAssertEqual(server.requests(to: "/Sessions/1/Playing/Stop").count, 1)
    }

    func testPlayHereTakesItOver() async throws {
        let model = try model(), devices = model.devices
        devices.take(try sessions(json("1", "TV", at: 1800)))
        devices.choose(devices.available.first)
        model.open(.elsewhere)
        devices.playHere(try XCTUnwrap(devices.shown))
        let started = await eventually { model.playback.item?.id == "dune" || model.playback.entry?.item.id == "dune" }
        XCTAssertTrue(started)
        let asked = await eventually { !self.server.requests(to: "/Items/dune/PlaybackInfo").isEmpty }
        XCTAssertTrue(asked)
        XCTAssertEqual(Double(server.requests(to: "/Items/dune/PlaybackInfo").first?.json["StartTimeTicks"] as? Int64 ?? 0) / 10_000_000, 1800, accuracy: 5)
        XCTAssertNil(devices.target)
        XCTAssertEqual(model.page.route, .home)
        let told = await eventually { self.server.requests(to: "/Sessions/1/Playing/Stop").count == 1 }
        XCTAssertTrue(told)
        model.playback.stop()
    }
}
