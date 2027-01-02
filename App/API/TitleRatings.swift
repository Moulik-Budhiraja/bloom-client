import Foundation

struct TitleRatings: Codable, Equatable, Sendable {
    var critics: Int?
    var audience: Int?
    var imdb: Double?

    init(critics: Double? = nil, audience: Double? = nil, imdb: Double? = nil) {
        func percent(_ value: Double?) -> Int? {
            guard let value, (0...100).contains(value) else { return nil }
            return Int(value.rounded())
        }
        self.critics = percent(critics)
        self.audience = percent(audience)
        if let imdb, imdb > 0, imdb <= 10 { self.imdb = imdb }
    }

    var isEmpty: Bool { critics == nil && audience == nil && imdb == nil }

    /// Seerr doesn't give IMDb scores for shows. Look up just the public ID when someone asks for ratings.
    static func imdbScore(_ id: String, isShow: Bool) async throws -> Double {
        guard id.range(of: "^tt[0-9]{7,10}$", options: .regularExpression) != nil,
              let url = URL(string: "https://v3-cinemeta.strem.io/meta/\(isShow ? "series" : "movie")/\(id).json") else { throw URLError(.badURL) }
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5))
        return try imdbScore(in: data, for: id)
    }

    static func imdbScore(in data: Data, for id: String) throws -> Double {
        struct Response: Decodable {
            struct Meta: Decodable { var imdb_id: String; var imdbRating: String }
            var meta: Meta
        }
        let meta = try JSONDecoder().decode(Response.self, from: data).meta
        guard meta.imdb_id == id, let score = Double(meta.imdbRating), score > 0, score <= 10 else { throw URLError(.badServerResponse) }
        return score
    }
}

extension SeerrClient {
    func ratings(_ title: TitleID) async throws -> TitleRatings {
        struct Tomatoes: Decodable { var criticsScore: Double?; var audienceScore: Double? }
        struct Combined: Decodable {
            struct IMDb: Decodable { var criticsScore: Double?; var criticsScoreCount: Int? }
            var rt: Tomatoes?
            var imdb: IMDb?
        }
        if !title.isShow {
            do {
                let response: Combined = try await get(title.path + "/ratingscombined")
                return TitleRatings(critics: response.rt?.criticsScore, audience: response.rt?.audienceScore,
                                    imdb: response.imdb?.criticsScoreCount == 0 ? nil : response.imdb?.criticsScore)
            } catch SeerrError.refused {
                // Older servers only offer Rotten Tomatoes.
            }
        }
        let rt: Tomatoes = try await get(title.path + "/ratings")
        return TitleRatings(critics: rt.criticsScore, audience: rt.audienceScore)
    }
}
