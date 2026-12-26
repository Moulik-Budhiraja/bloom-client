import XCTest
@testable import Bloom

final class FilmSourceTests: XCTestCase {
    private func read(_ server: FakeServer) throws -> Data {
        let source = FilmSource(server.url.appending(path: "film"), waits: [0, 0])
        defer { source.stop() }
        try source.open()
        return try source.read(128)
    }

    func testTheNextPartMustStartWhereTheLastOneEnded() throws {
        let film = Data(0 ..< 128)
        for part in [0 ..< 64, 32 ..< 96] {
            let server = try FakeServer { _ in .slice(film, part) }
            XCTAssertThrowsError(try read(server)) { error in
                guard case .connection = error as? FilmError else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(server.requests.count, part.lowerBound == 0 ? 2 : 1)
        }
    }

    func testShortRepliesFitTogether() throws {
        let film = Data(0 ..< 128)
        let server = try FakeServer { request in
            guard let range = request.range, let start = Int(range.dropFirst(6).prefix { $0.isNumber }), start < film.count else { return .status(416) }
            return .slice(film, start ..< min(start + 32, film.count))
        }
        XCTAssertEqual(try read(server), film)
        XCTAssertEqual(server.requests.count, 4)
    }

    func testAnErrorPageCannotFinishAPart() throws {
        let film = Data(0 ..< 128)
        let server = try FakeServer { request in
            if request.range?.hasPrefix("bytes=0-") == true { return .cut(film, after: 64) }
            return .page(503, String(repeating: "Unavailable", count: 20))
        }
        XCTAssertThrowsError(try read(server)) { error in
            guard case .connection = error as? FilmError else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(server.requests.contains { $0.range?.hasPrefix("bytes=64-") == true })
    }
}
