import Foundation

extension Taste {
    /// A collection can have completely different names for its parts.
    static func isSameSeries(_ a: Item, _ b: Item) -> Bool {
        if let set = a.providerIds?["TmdbCollection"], !set.isEmpty, set == b.providerIds?["TmdbCollection"] { return true }
        return isSameSeries(a.title, b.title)
    }

    /// A row about one film or show should resemble that title even if the viewer usually watches something else.
    static func because(_ item: Item, known: SeerrTitle?, titles: [SeerrTitle]) -> [SeerrTitle] {
        let genres = (item.genres ?? []).compactMap { genreNumbers[$0.lowercased()] }
        let own = Set(genres.isEmpty ? known?.genreIds ?? [] : genres)
        let language = item.originalLanguage ?? known?.originalLanguage
        func score(_ title: SeerrTitle, at place: Int) -> Double {
            var score = worth(place) + 0.25 * (quality(title) - 6.3)
            let other = Set(title.genreIds ?? [])
            if !own.isEmpty, !other.isEmpty {
                score += Double(own.intersection(other).count) / sqrt(Double(own.count * other.count))
                // A shared subject alone can put live action ahead of other animated films.
                if own.contains(16), other.contains(16) { score += 0.4 }
            }
            if let language, title.originalLanguage == language { score += 0.15 }
            return score
        }
        return titles.enumerated().map { (title: $1, score: score($1, at: $0)) }
            .sorted { $0.score > $1.score }.map(\.title)
    }
}
