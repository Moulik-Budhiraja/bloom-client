import Foundation

/// The server's live connection: library changes, remote control and SyncPlay.
@MainActor
final class ServerSocket {
    struct Message: Sendable { let type: String; let data: Data }

    var onMessage: ((Message) -> Void)?
    /// Called after each successful connection, including reconnections.
    var onConnect: (() -> Void)?

    private let client: JellyfinClient
    private var task: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    init(client: JellyfinClient) { self.client = client }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            var delay = 1.0
            while !Task.isCancelled {
                let started = Date()
                await self?.run()
                if Date().timeIntervalSince(started) > 30 { delay = 1 }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private func run() async {
        guard client.token != nil,
              var components = URLComponents(url: client.url("/socket", ["deviceId": client.deviceID]), resolvingAgainstBaseURL: false)
        else { return }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        var request = URLRequest(url: components.url!)
        request.setValue(client.authorization, forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.maximumMessageSize = 16 << 20
        self.socket = socket
        socket.resume()
        send("KeepAlive")
        var connected = false
        while !Task.isCancelled {
            guard let message = try? await socket.receive() else { return }
            if !connected { connected = true; onConnect?() }
            let data: Data = switch message {
            case let .string(text): Data(text.utf8)
            case let .data(data): data
            @unknown default: Data()
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = object["MessageType"] as? String else { continue }
            if type == "ForceKeepAlive" {
                keepAlive(every: max(5, ((object["Data"] as? Double) ?? 60) / 2), on: socket)
                continue
            }
            guard type != "KeepAlive" else { continue }
            let payload = object["Data"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) } ?? Data("null".utf8)
            onMessage?(Message(type: type, data: payload))
        }
    }

    private func keepAlive(every seconds: Double, on socket: URLSessionWebSocketTask) {
        Task { [weak self, weak socket] in
            while let self, let socket, self.socket === socket, socket.state == .running {
                self.send("KeepAlive")
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    private func send(_ type: String) {
        socket?.send(.string("{\"MessageType\":\"\(type)\"}")) { _ in }
    }
}
