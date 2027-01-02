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

    func testOneTrackReportsOnlyTheCurrentStage() {
        func row(_ stage: Transfer.Stage, size: Double = 100) -> Transfer {
            Transfer(mediaType: "movie", tmdbId: 12, id: String(repeating: "b", count: 32), stage: stage, size: size, left: 25, priority: false)
        }
        for stage in [Transfer.Stage.downloading, .importing] {
            XCTAssertEqual(row(stage).trackShare, 0.75)
            XCTAssertNil(row(stage, size: 0).trackShare)
        }
        for stage in [Transfer.Stage.checking, .scanning] {
            XCTAssertNil(row(stage).trackShare)
            XCTAssertTrue(row(stage).measurements.isEmpty)
        }
        XCTAssertEqual(row(.downloaded).trackShare, 0)
        XCTAssertEqual(row(.ready).trackShare, 1)
        XCTAssertTrue(row(.queued).canPrioritize)
        XCTAssertFalse(row(.importing).canPrioritize)
    }

    func testCollapsedShowsLeadWithActiveWorkAndQueuedPriorityComesFirst() throws {
        func row(_ id: Int, _ stage: Transfer.Stage, high: Bool = false) -> Transfer {
            Transfer(mediaType: "tv", tmdbId: id, id: "\(id)\(stage)", stage: stage, size: 10, left: 10, priority: high)
        }
        let queue = [row(1, .queued), row(2, .queued, high: true), row(3, .queued)].map {
            Wish(title: $0.title, arrivals: [$0.arrival])
        }
        let copying = row(4, .importing)
        let mixed = Wish(title: copying.title, arrivals: [row(4, .ready).arrival, row(4, .queued).arrival, copying.arrival])
        XCTAssertFalse(mixed.isQueued)
        XCTAssertEqual(mixed.displayParts.first, copying.arrival)
        XCTAssertEqual(Wish.upNext(queue + [mixed]), [queue[1], queue[0], queue[2]])
        let queued = Wish(title: copying.title, arrivals: [row(4, .ready).arrival, row(4, .queued).arrival])
        XCTAssertTrue(queued.isQueued)
        XCTAssertEqual(queued.displayParts, [row(4, .queued).arrival])
    }

    func testActionsNeverResizeTheTrack() throws {
        for width in [350, 744, 960, 1440, 1920] {
            func render(_ count: Int) throws -> CGRect {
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
                // Measure the track itself. Font and colour rounding can vary between renders.
                let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 100, bitsPerComponent: 8,
                                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: 100))
                let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                var bounds = CGRect.null
                for offset in 0 ..< width * 100 where pixels[offset] > 18 {
                    bounds = bounds.union(CGRect(x: offset % width, y: offset / width, width: 1, height: 1))
                }
                return bounds
            }
            let empty = try render(0)
            XCTAssertGreaterThan(empty.width, CGFloat(width) * 0.4)
            XCTAssertEqual(empty.height, TransferLayout.thickness, accuracy: 1)
            XCTAssertEqual(empty, try render(1))
            XCTAssertEqual(empty, try render(2))
        }
    }
}
