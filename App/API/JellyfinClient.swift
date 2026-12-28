import Foundation
import Network

enum JellyfinError: LocalizedError, Equatable {
    case unreachable
    /// The system asks before an app may use the local network, and the answer was no or is still waiting.
    case blocked
    case notJellyfin
    case unauthorized
    case server(Int, String)
    case badResponse

    /// The same can work in a minute, such as while the server starts.
    var isPassing: Bool {
        switch self {
        case .unreachable, .blocked: true
        case let .server(code, _): code >= 500 || code == 408 || code == 429
        default: false
        }
    }

    /// Nobody answered, which says nothing about what was asked.
    var isSilence: Bool { self == .unreachable || self == .blocked }

    var errorDescription: String? {
        switch self {
        case .unreachable: "Can't reach the server."
        #if os(macOS)
        case .blocked: "macOS is keeping Bloom off your local network. Allow it in System Settings, under Privacy & Security, Local Network."
        #else
        case .blocked: "Bloom isn't allowed on your local network. Turn on Local Network for it in Settings."
        #endif
        case .notJellyfin: "There's no Jellyfin server at that address."
        case .unauthorized: "Your sign-in has expired."
        case let .server(code, message): message.isEmpty ? "The server returned error \(code)." : message
        case .badResponse: "The server sent a reply Bloom can't read."
        }
    }
}

struct ServerVersion: Comparable, Sendable {
    var parts: [Int]
    init(_ text: String) { parts = text.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
    static func < (a: Self, b: Self) -> Bool {
        for index in 0 ..< max(a.parts.count, b.parts.count) {
            let x = index < a.parts.count ? a.parts[index] : 0, y = index < b.parts.count ? b.parts[index] : 0
            if x != y { return x < y }
        }
        return false
    }
}

enum Device {
    static let client = "Bloom"
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    #if os(macOS)
    private static let ownName = Host.current().localizedName ?? "Mac"
    #else
    /// iOS keeps the name its owner gave it to itself.
    private static let ownName = {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machine).hasPrefix("iPad") ? "iPad" : "iPhone"
    }()
    #endif
    static let name = ownName
        .folding(options: .diacriticInsensitive, locale: nil)
        .filter { $0.isASCII && $0 != "\"" && $0 != "," }
    static let id: String = {
        let key = "deviceID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: key)
        return created
    }()
}

typealias Query = [String: String?]

/// Talks to one Jellyfin server as one user.
final class JellyfinClient: Sendable {
    let base: URL
    let token: String?
    let userID: String
    let version: ServerVersion
    private let session: URLSession

    init(base: URL, token: String? = nil, userID: String = "", version: String = "10.8.0") {
        self.base = base
        self.token = token
        self.userID = userID
        self.version = ServerVersion(version)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["Accept": "application/json"]
        session = URLSession(configuration: configuration)
    }

    /// 10.9 moved user routes from /Users/{id}/… to top-level paths.
    var isModern: Bool { version >= ServerVersion("10.9") }

    var authorization: String {
        var fields = [
            "Client=\"\(Device.client)\"", "Device=\"\(Device.name)\"",
            "DeviceId=\"\(deviceID)\"", "Version=\"\(Device.version)\"",
        ]
        if let token { fields.append("Token=\"\(token)\"") }
        return "MediaBrowser " + fields.joined(separator: ", ")
    }

    /// Jellyfin allows one token per device, so users on the same Mac need different device IDs.
    var deviceID: String { userID.isEmpty ? Device.id : Device.id + "-" + userID.prefix(8) }

    // MARK: Requests

    func url(_ path: String, _ query: Query = [:]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        let prefix = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = prefix + path
        let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }.sorted { $0.name < $1.name }
        if !items.isEmpty {
            components.queryItems = items
            // "+" means a space in query strings, and URLComponents leaves it alone.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url!
    }

    /// Resolves a path the server returned, such as a transcoding or subtitle URL.
    func resolve(_ serverPath: String) -> URL? {
        if serverPath.hasPrefix("http://") || serverPath.hasPrefix("https://") { return URL(string: serverPath) }
        var root = base.absoluteString
        if root.hasSuffix("/") { root.removeLast() }
        return URL(string: root + (serverPath.hasPrefix("/") ? "" : "/") + serverPath)
    }

    func request(_ method: String, _ path: String, _ query: Query = [:], body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url(path, query))
        if path == "/GetUtcTime" { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue(authorization, forHTTPHeaderField: "X-Emby-Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if method == "POST" {
            request.setValue("0", forHTTPHeaderField: "Content-Length")
        }
        return request
    }

    /// Asks for as little as possible of a title's file. The server can know a title whose disk is away, and only the file itself shows it.
    func firstByte(of id: String) -> URLRequest {
        var request = request("GET", "/Items/\(id)/File")
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        return request
    }

    /// What the server says to that. Nothing if it can't be asked.
    func fileStatus(of id: String) async -> Int? {
        guard let (bytes, response) = try? await session.bytes(for: firstByte(of: id)) else { return nil }
        // One that knows nothing of parts would send all of it.
        bytes.task.cancel()
        return Self.status(of: response)
    }

    /// The sign-in page of a hotel's network, or what a proxy shows while the server is away, can come as if all were well. It says nothing about the server.
    static func status(of response: URLResponse?) -> Int? {
        guard let http = response as? HTTPURLResponse, !(http.mimeType == "text/html" && 200 ..< 300 ~= http.statusCode) else { return nil }
        return http.statusCode
    }

    /// Whether it's the system that refuses the connection. The error itself looks the same as having no network.
    private func isBlocked() async -> Bool {
        guard let host = base.host() else { return false }
        let port = base.port ?? (base.scheme == "https" ? 443 : 80)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(clamping: port)), using: .tcp)
        defer { connection.cancel() }
        let states = AsyncStream<Bool> { continuation in
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .setup, .preparing: return
                default: continuation.yield(connection?.currentPath?.unsatisfiedReason == .localNetworkDenied)
                }
                continuation.finish()
            }
            connection.start(queue: .global())
            Task { try? await Task.sleep(for: .seconds(1)); continuation.finish() }
        }
        for await answer in states { return answer }
        return false
    }

    @discardableResult
    func data(_ method: String = "GET", _ path: String, _ query: Query = [:], body: Data? = nil) async throws -> Data {
        do {
            let data = try await answer(to: request(method, path, query, body: body))
            Reach.note(nil)
            return data
        } catch { Reach.note(error); throw error }
    }

    private func answer(to request: URLRequest) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .notConnectedToInternet, await isBlocked() { throw JellyfinError.blocked }
            throw JellyfinError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.badResponse }
        switch http.statusCode {
        case 200 ..< 300: return data
        case 401: throw JellyfinError.unauthorized
        default:
            let isText = (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/plain")
            let text = isText ? String(decoding: data.prefix(200), as: UTF8.self) : ""
            throw JellyfinError.server(http.statusCode, text)
        }
    }

    func get<T: Decodable>(_ path: String, _ query: Query = [:], as type: T.Type = T.self) async throws -> T {
        try decodeJSON(T.self, from: await data("GET", path, query))
    }

    func post(_ path: String, _ query: Query = [:], body: (any Encodable & Sendable)? = nil) async throws {
        try await data("POST", path, query, body: body.map(encodeJSON))
    }

    func post<T: Decodable>(_ path: String, _ query: Query = [:], body: (any Encodable & Sendable)? = nil, as type: T.Type) async throws -> T {
        try decodeJSON(T.self, from: await data("POST", path, query, body: body.map(encodeJSON)))
    }
}

/// Gives up on the server sooner than usual, for when there's something else to fall back on.
@MainActor
func within<T: Sendable>(seconds: Double, _ work: @escaping @MainActor @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask { try await Task.sleep(for: .seconds(seconds)); throw JellyfinError.unreachable }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do {
        return try JSONDecoder.jellyfin.decode(T.self, from: data)
    } catch {
        NSLog("Bloom: couldn't decode %@: %@", String(describing: T.self), String(describing: error))
        throw JellyfinError.badResponse
    }
}

func encodeJSON(_ value: any Encodable) throws -> Data { try JSONEncoder.jellyfin.encode(value) }

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension JSONDecoder {
    /// Jellyfin's keys are PascalCase.
    static let jellyfin: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            let key = path.last!
            guard key.intValue == nil, let first = key.stringValue.first, first.isUppercase else { return key }
            return AnyKey(stringValue: first.lowercased() + key.stringValue.dropFirst())
        }
        return decoder
    }()
}

extension JSONEncoder {
    static let jellyfin: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { path in
            let key = path.last!
            guard key.intValue == nil, let first = key.stringValue.first else { return key }
            return AnyKey(stringValue: first.uppercased() + key.stringValue.dropFirst())
        }
        return encoder
    }()
}
