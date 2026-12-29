import XCTest
@testable import Bloom

final class TasteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func movie(_ id: String, _ genre: String, played: Bool = false) -> Item {
        var movie = Item(id: id, type: "Movie")
        movie.genres = [genre]
        movie.userData = UserData(played: played)
        return movie
    }

    func testMarkingABatchWatchedCountsAsOneChoiceButKeepsFavourites() {
        var items = (0 ..< 12).map { movie(String($0), "Action", played: true) }
        let dates = items.enumerated().map { ($0.element.id, Taste.Seen(date: now.addingTimeInterval(-Double($0.offset) * 4), count: 1)) }
        var history = Dictionary(uniqueKeysWithValues: dates)
        items.append(movie("separate", "Crime", played: true))
        history["separate"] = Taste.Seen(date: now.addingTimeInterval(-7200), count: 1)
        let weights = Taste.weights(items, history: history, now: now)
        XCTAssertEqual(weights["separate"] ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(weights.values.reduce(0, +), 2, accuracy: 0.01)
        items[0].userData?.isFavorite = true
        let favourite = Taste.weights(items, history: history, now: now)
        XCTAssertGreaterThan(favourite["0"] ?? 0, favourite["separate"] ?? 0)
        XCTAssertTrue(Taste.suggestions(Taste.Shelf(items), links: [:], history: history).isEmpty)
    }

    func testRecentViewingBreaksATieOnTheShelf() {
        let shelf = Taste.Shelf([movie("a", "Crime", played: true), movie("b", "Comedy", played: true), movie("c", "Crime"), movie("d", "Comedy")])
        let old = Taste.Seen(date: now.addingTimeInterval(-86400 * 365)), recent = Taste.Seen(date: now)
        XCTAssertEqual(Taste.suggestions(shelf, links: [:], history: ["a": old, "b": recent], now: now).first?.id, "d")
        XCTAssertEqual(Taste.suggestions(shelf, links: [:], history: ["a": recent, "b": old], now: now).first?.id, "c")
    }

    func testSimilarFilmsOnTheShelfLeaveRoomForAnotherGenre() {
        let items = [movie("a", "Crime", played: true), movie("b", "Drama", played: true),
                     movie("c", "Crime"), movie("d", "Crime"), movie("e", "Drama")]
        let picks = Taste.suggestions(Taste.Shelf(items), links: [:], day: 1)
        XCTAssertEqual(Set(picks.prefix(2).flatMap { $0.genres ?? [] }), ["Crime", "Drama"])
        XCTAssertEqual(Set(picks.map(\.id)), ["c", "d", "e"])
    }

    func testWithoutHistoryARareGenreDoesntCountAsAPreference() {
        let films = (1 ... 20).map { SeerrTitle(id: $0, mediaType: "movie", genreIds: [18], voteAverage: 7.5, voteCount: 4000) }
        let rare = SeerrTitle(id: 21, mediaType: "movie", genreIds: [99], voteAverage: 6, voteCount: 1500)
        let ranked = Taste.ranked(films + [rare], links: [:], profile: Taste.Profile([]), now: now)
        XCTAssertEqual(ranked.last?.title.id, rare.id)
    }

    func testSimilarReleaseYearsCountEvenAcrossDecades() {
        let seen = TitleID(isShow: false, id: 1)
        let profile = Taste.Profile([.init(id: seen, name: "Seen", weight: 1, genres: [18], language: "en", year: 1989)])
        let later = SeerrTitle(id: 2, mediaType: "movie", releaseDate: "2016-01-01", genreIds: [18])
        let close = SeerrTitle(id: 3, mediaType: "movie", releaseDate: "1990-01-01", genreIds: [18])
        XCTAssertEqual(Taste.ranked([later, close], links: [:], profile: profile, now: now).first?.title.id, 3)
    }

    func testPersonalMatchCanBeatAMuchMorePopularTitle() {
        let seen = TitleID(isShow: false, id: 1)
        let profile = Taste.Profile([.init(id: seen, name: "Seen", weight: 1, genres: [16], language: "en")])
        let popular = SeerrTitle(id: 2, mediaType: "movie", genreIds: [16], voteAverage: 7, voteCount: 50000)
        let close = SeerrTitle(id: 3, mediaType: "movie", genreIds: [16], voteAverage: 7, voteCount: 1500)
        let pool = [popular, close]
        XCTAssertEqual(Taste.ranked(pool, links: [:], profile: Taste.Profile([]), now: now).first?.title.id, 2)
        XCTAssertEqual(Taste.ranked(pool, links: [seen: [close.titleID!]], profile: profile, now: now).first?.title.id, 3)
    }

    func testForYouSpacesSimilarPicksAndStillPrefersStrongMatches() {
        func pick(_ id: Int, _ title: String, _ genres: [Int], _ score: Double) -> (SeerrTitle, Double) {
            (SeerrTitle(id: id, mediaType: "movie", title: title, genreIds: genres), score)
        }
        let ranked = [pick(1, "First Film", [28, 12], 5), pick(2, "First Film II", [28, 12], 4.9), pick(3, "Two", [12, 28], 4.8),
                      pick(4, "Three", [16, 35], 4.3), pick(5, "Four", [99], 2)]
        XCTAssertEqual(Taste.forYou(ranked).map(\.id), [1, 4, 3, 5])
        XCTAssertEqual(Taste.forYou(ranked, limit: 2).map(\.id), [1, 4])
        XCTAssertTrue(Taste.forYou([]).isEmpty)
    }
}
