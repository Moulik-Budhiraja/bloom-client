import SwiftUI
import XCTest
@testable import Bloom

@MainActor final class TransferTests: XCTestCase {
    func testRecentImportKeepsOutstandingSeasonRequestsInWaiting() throws {
        let ready = Transfer(mediaType: "tv", tmdbId: 12, id: "one", stage: .ready, size: 100, left: 0,
                             episodes: [.init(seasonNumber: 1, episodeNumber: 8)])
        let owner = SeerrUser(id: 7, permissions: 32)
        for status in [1, 2, 4] {
            let request = SeerrRequest(id: 8, status: status, type: "tv", media: SeerrMedia(tmdbId: 12),
                                       seasons: [.init(seasonNumber: 2)], requestedBy: owner)
            let wishes = Wish.all([request], [ready.title: [ready.arrival]])
            XCTAssertTrue(Wish.coming(wishes).isEmpty)
            XCTAssertTrue(try XCTUnwrap(wishes.first).recentlyImported)
            let waiting = Wish.waiting(wishes, release: { _ in nil })
            XCTAssertEqual(waiting, Wish.all([request], [:]), "The same request should remain visible after history expires")
            let row = try XCTUnwrap(waiting.first)
            XCTAssertEqual(row.seasons, [2])
            XCTAssertFalse(row.isPartlyDecided)
            XCTAssertEqual(row.undecided.map(\.id), status == 1 ? [8] : [])
            XCTAssertEqual(row.requests.filter(owner.canCancel).map(\.id), status == 1 ? [8] : [])
        }
    }

    func testFinishedTransfersAloneDoNotCreateWaitingRowsOrHideActiveEpisodes() {
        let movie = Transfer(mediaType: "movie", tmdbId: 12, id: "movie", stage: .ready, size: 100, left: 0)
        let approved = SeerrRequest(id: 3, status: 2, type: "movie", media: SeerrMedia(tmdbId: 12))
        let ready = Transfer(mediaType: "tv", tmdbId: 12, id: "one", stage: .ready, size: 100, left: 0)
        let finished = Wish.all([approved], [movie.title: [movie.arrival], ready.title: [ready.arrival]])
        XCTAssertTrue(Wish.coming(finished).isEmpty)
        XCTAssertTrue(Wish.waiting(finished, release: { _ in nil }).isEmpty)

        let pending = SeerrRequest(id: 4, status: 1, type: "tv", media: SeerrMedia(tmdbId: 12), seasons: [.init(seasonNumber: 3)])
        let active = Transfer(mediaType: "tv", tmdbId: 12, id: "two", stage: .importing, size: 100, left: 50)
        let mixed = Wish.all([pending], [ready.title: [active.arrival, ready.arrival]])
        XCTAssertEqual(Wish.coming(mixed), mixed)
        XCTAssertTrue(mixed.first?.isPartlyDecided == true)
        XCTAssertTrue(Wish.waiting(mixed, release: { _ in nil }).isEmpty)
    }

    func testMeasurementsBelongToTheCurrentStage() throws {
        let data = Data(#"[{"id":"a","mediaType":"movie","tmdbId":12,"stage":"importing","size":32000000000,"left":24000000000,"speed":80000000,"eta":300,"quality":"2160p"}]"#.utf8)
        let copy = try XCTUnwrap(decodeJSON([Transfer].self, from: data).first)
        XCTAssertEqual(copy.fraction, 0.25)
        XCTAssertEqual(copy.rate, "80 MB/s")
        XCTAssertEqual(copy.remaining, "5 min left")
        XCTAssertEqual(copy.arrival.transfer, copy)
        XCTAssertEqual(Transfer.group([copy, copy])[copy.title]?.count, 1)
        let complete = Arrival(id: "a", size: 100, left: 0, state: .adding).progress(for: copy.title, now: .now)
        XCTAssertNil(complete.fraction)
        XCTAssertNil(complete.rate)
        for stage in [Transfer.Stage.downloaded, .checking, .ready, .scanning] {
            let transfer = Transfer(mediaType: "movie", tmdbId: 12, id: "b", stage: stage, size: 100, left: 0, speed: 0, eta: 90)
            XCTAssertNil(transfer.fraction)
            XCTAssertNil(transfer.remaining)
        }
    }

    func testActionsNeverResizeTheTrack() throws {
        for width in [350, 744, 960, 1440, 1920] {
            func render(_ count: Int) throws -> Data {
                let row = ActiveRow {
                    Color.clear.frame(height: 60)
                } readings: {
                    TransferTrack(share: 0.5)
                } actions: {
                    ForEach(0 ..< count, id: \.self) { _ in Color.clear.frame(width: 42, height: 42) }
                }
                .environment(\.metrics, Metrics(width: CGFloat(width)))
                .frame(width: CGFloat(width), height: 100)
                .background(Color.black)
                let image = try XCTUnwrap(ImageRenderer(content: row).cgImage)
                return try XCTUnwrap(image.dataProvider?.data) as Data
            }
            let empty = try render(0)
            XCTAssertEqual(empty, try render(1))
            XCTAssertEqual(empty, try render(2))
        }
    }
}
