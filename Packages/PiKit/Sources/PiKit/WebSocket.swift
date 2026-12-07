import Foundation

/// Wie eine WebSocket-Verbindung endete, soweit die App es wissen muss.
public struct SocketClosed: Error, Sendable, Equatable {
    public var code: Int
    public var reason: String

    public init(code: Int, reason: String) {
        self.code = code
        self.reason = reason
    }

    /// 1008 "key revoked": der Schlüssel wurde vom Relay entfernt
    /// (relay.proto, Frame.error). Nicht erneut versuchen.
    public var isRevoked: Bool { code == 1008 }
}

/// Eine binäre WebSocket-Verbindung. Abstrahiert, damit Tests ohne Netz laufen.
public protocol WebSocket: AnyObject, Sendable {
    func send(_ data: Data) async throws
    /// Die nächste binäre Nachricht. Wirft beim Ende der Verbindung.
    func receive() async throws -> Data
    func ping() async throws
    func close()
}

public protocol WebSocketConnector: Sendable {
    func connect(to url: URL, maxMessageBytes: Int) -> WebSocket
}

// MARK: - URLSession

public struct URLSessionConnector: WebSocketConnector {
    public init() {}

    public func connect(to url: URL, maxMessageBytes: Int) -> WebSocket {
        URLSessionSocket(url: url, maxMessageBytes: maxMessageBytes)
    }
}

final class URLSessionSocket: WebSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let session: URLSession

    init(url: URL, maxMessageBytes: Int) {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        task = session.webSocketTask(with: request)
        // Ohne das bricht URLSession bei Nachrichten über 1 MiB ab; das Relay
        // schickt bis zu 16 MiB (Welcome.max_frame_bytes).
        task.maximumMessageSize = maxMessageBytes
        task.resume()
    }

    func send(_ data: Data) async throws {
        try await task.send(.data(data))
    }

    func receive() async throws -> Data {
        do {
            switch try await task.receive() {
            case .data(let data): return data
            case .string(let text): return Data(text.utf8)
            @unknown default: return Data()
            }
        } catch {
            if task.closeCode != .invalid {
                let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                throw SocketClosed(code: task.closeCode.rawValue, reason: reason)
            }
            throw error
        }
    }

    func ping() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
