import SwiftUI
import XCTest
@testable import Bloom

@MainActor final class TransferTests: XCTestCase {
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
