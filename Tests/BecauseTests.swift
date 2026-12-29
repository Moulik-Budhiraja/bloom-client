import XCTest
@testable import Bloom

final class BecauseTests: XCTestCase {
    func testTwoRowsWouldBeAboutTheSameSeries() {
        var first = Item(id: "a", name: "A New Hope"), next = Item(id: "b", name: "The Empire Strikes Back")
        first.providerIds = ["TmdbCollection": "10"]
        next.providerIds = first.providerIds
        XCTAssertTrue(Taste.isSameSeries(first, next))
        XCTAssertTrue(Taste.isSameSeries(Item(id: "c", name: "Frozen"), Item(id: "d", name: "Frozen II")))
        XCTAssertFalse(Taste.isSameSeries(first, Item(id: "e", name: "Arrival")))
    }

    func testAnimationAndSubjectTogetherOutrankAHitWithOnlyTheSubjectInCommon() {
        var watched = Item(id: "a")
        watched.genres = ["Animation", "Science Fiction", "Crime"]
        let hit = SeerrTitle(id: 1, genreIds: [878, 80], voteAverage: 7.8, voteCount: 30000, popularity: 5000)
        let closer = SeerrTitle(id: 2, genreIds: [16, 878], voteAverage: 7.6, voteCount: 1000)
        XCTAssertEqual(Taste.because(watched, known: nil, titles: [hit, closer]).first?.id, 2)
    }

    func testLocalisedGenresCanUseSeerrAndMissingDetailsKeepTheOriginalOrder() {
        var watched = Item(id: "a")
        watched.genres = ["Dramma"]
        let different = SeerrTitle(id: 1, genreIds: [80])
        let close = SeerrTitle(id: 2, genreIds: [18])
        let both = [different, close]
        XCTAssertEqual(Taste.because(watched, known: SeerrTitle(id: 3, genreIds: [18]), titles: both).first?.id, 2)
        XCTAssertEqual(Taste.because(watched, known: nil, titles: both), both)
    }
}
