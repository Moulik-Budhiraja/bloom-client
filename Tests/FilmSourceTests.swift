import MPVUI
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

    /// All the parts fit, but they must also belong to the same film.
    func testEachPartMustBelongToTheSameFile() throws {
        let first = "Last-Modified: Tue, 22 Dec 2026 10:00:00 GMT\r\n", next = "Last-Modified: Wed, 23 Dec 2026 10:00:00 GMT\r\n"
        let one = "ETag: \"one\"\r\n", two = "ETag: \"two\"\r\n"
        for (headers, changed) in [
            ([first + one, first + two, first + two, first + two], true),
            ([first + one, next + one, next + one, next + one], true),
            ([one, first, first + one, two], true),
            ([first, one, one, next], true),
            (["", one, "", two], true),
            ([one, first, first + one, ""], false),
            (["", first + one, first + one, first + one], false)
        ] {
            let server = try FakeServer { request in
                guard let range = request.range, let start = Int(range.dropFirst(6).prefix { $0.isNumber }), start < 128 else { return .status(416) }
                return .raw("HTTP/1.1 206 X\r\nContent-Range: bytes \(start)-\(start + 31)/128\r\nContent-Length: 32\r\n\(headers[start / 32])Connection: close\r\n\r\n" + String(repeating: "a", count: 32))
            }
            if changed {
                XCTAssertThrowsError(try read(server), "\(headers)") { XCTAssertEqual($0 as? FilmError, .connection("The file has changed.")) }
            } else {
                XCTAssertEqual(try read(server), Data(repeating: 97, count: 128))
            }
        }
    }

    /// A retry after a broken connection and a jump to the index both open a second reader.
    func testOpeningAnotherReaderDoesNotForgetTheFirstReply() throws {
        for jump in [false, true] {
            let opens = Flag.Value(0), far = 28 << 20
            let server = try FakeServer { request in
                guard let range = request.range, let start = Int(range.dropFirst(6).prefix { $0.isNumber }) else { return .status(416) }
                if start == 0 { opens.value += 1 }
                if !jump, start == 1, opens.value == 1 { return .status(503) }
                let total = jump ? far + 1 : 2
                return .raw("HTTP/1.1 206 X\r\nContent-Range: bytes \(start)-\(start)/\(total)\r\nContent-Length: 1\r\nETag: \"\(opens.value)\"\r\nConnection: close\r\n\r\nx")
            }
            let source = ConversionStream(server.url, waits: jump ? [10] : [0.05])
            let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1, alignment: 1)
            defer { source.cancel(); buffer.deallocate() }
            try source.open()
            XCTAssertThrowsError(try source.read(at: jump ? Int64(far) : 1, into: buffer)) { XCTAssertTrue($0 is MPVStreamGap, "\($0)") }
            XCTAssertEqual(server.requests.filter { $0.range?.hasPrefix("bytes=0-") == true }.count, 2)
        }
    }

    func testAnErrorPageCannotFinishAPart() throws {
        // The range promises the whole file. End the body cleanly after the first half,
        // so URLSession hands it to the reader before the retry gets an error page.
        let first = "HTTP/1.1 206 X\r\nContent-Range: bytes 0-127/128\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            + "40\r\n" + String(repeating: "x", count: 64) + "\r\n0\r\n\r\n"
        let server = try FakeServer { request in
            if request.range?.hasPrefix("bytes=0-") == true { return .raw(first) }
            return .page(503, String(repeating: "Unavailable", count: 20))
        }
        XCTAssertThrowsError(try read(server)) { error in
            guard case .connection = error as? FilmError else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(server.requests.contains { $0.range?.hasPrefix("bytes=64-") == true })
    }
}
