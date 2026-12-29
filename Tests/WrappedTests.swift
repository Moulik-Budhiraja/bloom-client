import XCTest
@testable import Bloom

final class WrappedTests: XCTestCase {
    func testWholeHistoryForTheCurrentAccountOnly() async throws {
        let page = (0 ..< 500).map { #"{"Id":"\#($0)","Type":"Movie","RunTimeTicks":600000000,"UserData":{"Played":true,"LastPlayedDate":"2024-06-15T12:00:00Z","PlayCount":15}}"# }.joined(separator: ",")
        let server = try FakeServer { request in
            guard request.query["userId"] == "a" else { return .json(#"{"Items":[]}"#) }
            if request.query["startIndex"] == "0" { return .json(#"{"Items":[\#(page)],"TotalRecordCount":502}"#) }
            return .json(#"{"Items":[{"Id":"1","Type":"Movie","UserData":{"Played":true,"LastPlayedDate":"2024-06-15T12:00:00Z"}},{"Id":"old","Type":"Movie","UserData":{"Played":true,"LastPlayedDate":"2023-06-15T12:00:00Z"}}]}"#)
        }
        let result = try await WrappedYear.load(from: JellyfinClient(base: server.url, userID: "a"))
        XCTAssertEqual(result.map(\.year), [2024, 2023])
        XCTAssertEqual(result.map(\.movies), [500, 1])
        XCTAssertEqual(result.map(\.seconds), [30000, 0])
        XCTAssertEqual(result.map { $0.films.count }, [3, 0])
        let other = try await WrappedYear.load(from: JellyfinClient(base: server.url, userID: "b"))
        XCTAssertTrue(other.isEmpty)
        XCTAssertEqual(server.requests.map { $0.query["startIndex"] }, ["0", "500", "0"])
        for request in server.requests {
            XCTAssertEqual(request.query["isPlayed"], "true")
            XCTAssertEqual(request.query["collapseBoxSetItems"], "false")
            XCTAssertEqual(request.query["includeItemTypes"], "Movie,Episode")
        }
    }

    func testLocalYearRanksAndMissingMetadata() async throws {
        let server = try FakeServer { request in
            guard request.query["startIndex"] == "0" else { return .json(#"{"Items":[]}"#) }
            return .json(#"""
            {"Items":[
            {"Id":"a","Type":"Episode","SeriesName":"First","SeriesId":"1","Genres":["Drama","Drama"],"UserData":{"Played":true,"LastPlayedDate":"2025-01-01T00:00:00.1234567Z"}},
            {"Id":"b","Type":"Episode","SeriesName":"First","SeriesId":"1","SeriesPrimaryImageTag":"art","Genres":["Action"],"UserData":{"Played":true,"LastPlayedDate":"2024-12-20T00:00:00Z"}},
            {"Id":"c","Type":"Episode","SeriesName":"First","SeriesId":"2","Genres":["Action"],"UserData":{"Played":true,"LastPlayedDate":"2024-04-20T00:00:00Z"}},
            {"Id":"d","Type":"Episode","UserData":{"Played":true,"LastPlayedDate":"2024-12-15T00:00:00Z"}},
            {"Id":"e","Type":"Movie","RunTimeTicks":-1,"UserData":{"Played":true,"LastPlayedDate":"2024-02-01T00:00:00Z"}},
            {"Id":"f","Type":"Movie","UserData":{"Played":false,"LastPlayedDate":"2024-12-01T00:00:00Z"}},
            {"Id":"g","Type":"Movie","UserData":{"Played":true,"LastPlayedDate":"invalid"}},
            {"Id":"h","Type":"Movie","UserData":{"Played":true,"LastPlayedDate":"2028-12-01T00:00:00Z"}},
            {"Id":"invalid-day","Type":"Movie","UserData":{"Played":true,"LastPlayedDate":"2024-02-30T00:00:00Z"}},
            {"Id":"i","Type":"Movie","UserData":{"Played":true}}
            ]}
            """#)
        }
        let result = try await WrappedYear.load(from: JellyfinClient(base: server.url), now: try XCTUnwrap(parseDate("2025-07-04T00:00:00Z")), timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: -18000)))
        XCTAssertEqual(result.map(\.year), [2024])
        let entry = try XCTUnwrap(result.first)
        XCTAssertEqual(entry.episodes, 4)
        XCTAssertEqual(entry.movies, 1)
        XCTAssertEqual(entry.month, "December")
        XCTAssertEqual(entry.genre, "Action")
        XCTAssertEqual(entry.shows.map(\.count), [2, 1])
        XCTAssertEqual(entry.shows.first?.item.imageTags?["Primary"], "art")
        XCTAssertTrue(entry.films.isEmpty)
        XCTAssertEqual(entry.seconds, 0)
    }

    func testRepeatedPagesFailInsteadOfGivingAPartialRecap() async throws {
        let server = try FakeServer { _ in .json(#"{"Items":[{"Id":"1"}],"TotalRecordCount":20}"#) }
        do {
            _ = try await WrappedYear.load(from: JellyfinClient(base: server.url))
            XCTFail("Expected a bad response")
        } catch { XCTAssertEqual(error as? JellyfinError, .badResponse) }
        XCTAssertEqual(server.requests.count, 2)
    }
}
