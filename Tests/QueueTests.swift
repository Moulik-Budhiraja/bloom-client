import XCTest
@testable import Bloom

final class QueueTests: XCTestCase {
    private func episode(_ id: String, _ season: Int, _ number: Int?) -> Item {
        var item = Item(id: id, type: "Episode")
        item.parentIndexNumber = season
        item.indexNumber = number
        return item
    }

    /// A library with a 1080p and a 4K copy of each episode plays every episode once.
    func testCopiesOfAnEpisodePlayOnce() {
        let all = [episode("1a", 1, 1), episode("1b", 1, 1), episode("2a", 1, 2), episode("2b", 1, 2), episode("3a", 1, 3)]
        let first = QueueBuilder.withoutCopies(all, start: 0)
        XCTAssertEqual(first.0.map(\.id), ["1a", "2a", "3a"])
        XCTAssertEqual(first.1, 0)
        // Starting with the second copy stays with the second copies, as far as there are any.
        let second = QueueBuilder.withoutCopies(all, start: 3)
        XCTAssertEqual(second.0.map(\.id), ["1b", "2b", "3a"])
        XCTAssertEqual(second.1, 1)
    }

    func testEpisodesWithoutNumbersAreNotCopies() {
        let all = [episode("a", 1, nil), episode("b", 1, nil)]
        XCTAssertEqual(QueueBuilder.withoutCopies(all, start: 1).0.map(\.id), ["a", "b"])
        XCTAssertEqual(QueueBuilder.withoutCopies([], start: 0).0, [])
    }

    func testSpecialsDoNotFollowTheLastEpisode() async throws {
        let server = try FakeServer { _ in .json(#"""
        {"Items":[{"Id":"s1","Type":"Episode","ParentIndexNumber":0,"IndexNumber":1},{"Id":"e1","Type":"Episode","ParentIndexNumber":1,"IndexNumber":1},
        {"Id":"missing","Type":"Episode","ParentIndexNumber":1,"IndexNumber":2,"LocationType":"Virtual"},{"Id":"e3","Type":"Episode","ParentIndexNumber":1,"IndexNumber":3}],"TotalRecordCount":4}
        """#) }
        var start = episode("e3", 1, 3)
        start.seriesId = "show"
        let (queue, index) = try await QueueBuilder(client: JellyfinClient(base: server.url, userID: "u")).build(for: start)
        XCTAssertEqual(queue.map(\.id), ["e1", "e3"])
        XCTAssertEqual(index, 1)
    }

    @MainActor func testTracksCarryOverToTheNextEpisode() throws {
        let streams = try JSONDecoder.jellyfin.decode([MediaStream].self, from: Data(#"""
        [{"Index":2,"Type":"Subtitle","Language":"eng","IsForced":true},{"Index":3,"Type":"Subtitle","Language":"eng"},
         {"Index":4,"Type":"Subtitle","Language":"eng","Title":"SDH","IsHearingImpaired":true},{"Index":5,"Type":"Subtitle","Language":"fre"}]
        """#.utf8))
        XCTAssertEqual(PlaybackManager.match(streams[1], in: streams), 3)
        XCTAssertEqual(PlaybackManager.match(streams[2], in: streams), 4)
        XCTAssertEqual(PlaybackManager.match(streams[3], in: streams), 5)
        XCTAssertNil(PlaybackManager.match(streams[3], in: Array(streams.prefix(3))))
        XCTAssertNil(PlaybackManager.match(nil, in: streams))
    }

    func testHomeAddresses() {
        for address in ["192.168.1.232", "10.0.0.4", "172.16.0.1", "127.0.0.1", "::1", "fe80::1"] { XCTAssertTrue(JellyfinClient.isPrivate(address), address) }
        for address in ["8.8.8.8", "172.32.0.1", "192.169.0.1", "2606:4700::1"] { XCTAssertFalse(JellyfinClient.isPrivate(address), address) }
    }
}
