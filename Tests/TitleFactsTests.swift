import SwiftUI
import XCTest
@testable import Bloom

final class TitleFactsTests: XCTestCase {
    @MainActor func testFormatBadgesHaveNoShadowOverTheArtwork() throws {
        var film = Item(id: "film", type: "Movie")
        film.mediaStreams = [MediaStream(type: "Video", width: 3840, height: 1600, videoRangeType: "HDR10"),
                             MediaStream(type: "Audio", codec: "ac3", channels: 8)]
        let model = AppModel(defaults: UserDefaults(suiteName: "tests.badges")!, monitorsNetwork: false)
        let row = TitleFacts(item: film, target: film, seasons: nil).environment(model)
        let renderer = ImageRenderer(content: row)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        // Through the middle of a badge only its two edges can be partly transparent.
        let strip = try XCTUnwrap(image.cropping(to: CGRect(x: image.width / 2, y: 0, width: 1, height: image.height)))
        var alpha = [UInt8](repeating: 0, count: strip.height)
        try alpha.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: strip.height, bitsPerComponent: 8,
                                                 bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
            context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: strip.height))
        }
        XCTAssertTrue(alpha.contains(255))
        XCTAssertLessThanOrEqual(alpha.filter { $0 > 0 && $0 < 255 }.count, 2)
    }

    func testBadgesDescribeOneFileAndItsDefaultTrack() {
        var film = Item(id: "film", type: "Movie")
        let stereo = MediaStream(index: 1, type: "Audio", codec: "aac", channels: 2)
        let surround = MediaStream(index: 2, type: "Audio", codec: "ac3", channels: 6)
        let picture = MediaStream(type: "Video", width: 3840, height: 1600, videoRangeType: "HDR10Plus")
        let cover = MediaStream(type: "Video", codec: "mjpeg", width: 480, height: 720)
        let copy = MediaSource(mediaStreams: [MediaStream(type: "Video", width: 1280, height: 540), stereo])
        film.mediaSources = [MediaSource(defaultAudioStreamIndex: 2, mediaStreams: [cover, picture, stereo, surround]), copy]
        XCTAssertEqual(film.formatBadges(), ["4K", "HDR10+", "5.1"])
        XCTAssertEqual(film.formatBadges(local: copy), ["720p", "Stereo"])
        film.mediaSources = nil
        film.mediaStreams = [picture, stereo, surround]
        XCTAssertEqual(film.formatBadges(), ["4K", "HDR10+", "Stereo"])
        film.locationType = "Virtual"
        XCTAssertEqual(film.formatBadges(), [])
    }

    func testOnlyKnownFormatsAreShown() {
        var item = Item(id: "episode", type: "Episode")
        XCTAssertEqual(item.formatBadges(), [])
        item.mediaStreams = [MediaStream(type: "Video", videoRangeType: "DOVIWithHDR10"),
                             MediaStream(type: "Audio", codec: "truehd", channels: 8, audioSpatialFormat: "DolbyAtmos")]
        XCTAssertEqual(item.formatBadges(), ["DV", "Atmos"])
        item.type = "Book"
        XCTAssertEqual(item.formatBadges(), [])
    }

    func testMovieAndShowScoresAreDistinct() async throws {
        let server = try FakeServer { request in
            switch request.path {
            case "/api/v1/movie/1/ratingscombined":
                return .json(#"{"rt":{"criticsScore":0,"audienceScore":97},"imdb":{"criticsScore":8.4,"criticsScoreCount":100}}"#)
            case "/api/v1/tv/1/ratings": return .json(#"{"criticsScore":95,"audienceScore":84}"#)
            case "/api/v1/movie/2/ratings": return .json(#"{"audienceScore":90}"#)
            case "/api/v1/movie/3/ratingscombined": return .json(#"{"imdb":{"criticsScore":9.9,"criticsScoreCount":0}}"#)
            default: return .status(404)
            }
        }
        let client = SeerrClient(base: server.url)
        let movie = try await client.ratings(TitleID(isShow: false, id: 1))
        XCTAssertEqual(movie, TitleRatings(critics: 0, audience: 97, imdb: 8.4))
        let series = try await client.ratings(TitleID(isShow: true, id: 1))
        XCTAssertEqual(series, TitleRatings(critics: 95, audience: 84))
        let older = try await client.ratings(TitleID(isShow: false, id: 2))
        XCTAssertEqual(older, TitleRatings(audience: 90))
        let noVotes = try await client.ratings(TitleID(isShow: false, id: 3))
        XCTAssertTrue(noVotes.isEmpty)
        XCTAssertTrue(TitleRatings(critics: -1, audience: 101, imdb: 11).isEmpty)
    }

    func testIMDbMatchesOnlyTheRequestedTitle() throws {
        let data = Data(#"{"meta":{"imdb_id":"tt1856101","imdbRating":"8.0"}}"#.utf8)
        XCTAssertEqual(try TitleRatings.imdbScore(in: data, for: "tt1856101"), 8)
        XCTAssertThrowsError(try TitleRatings.imdbScore(in: data, for: "tt1234567"))
    }
}
