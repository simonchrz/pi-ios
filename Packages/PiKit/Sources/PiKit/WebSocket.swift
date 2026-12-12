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
    /// Ping an die Gegenseite; liefert die Round-Trip-Zeit bis zum Pong.
    @discardableResult func ping() async throws -> Duration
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

    /// Der WebSocket-Endgrund als SocketClosed; nil, wenn das URLSession
    /// noch keinen Close-Code kennt (dann gilt der eigene Fehler).
    static func closed(code: URLSessionWebSocketTask.CloseCode, reason: Data?) -> SocketClosed? {
        guard code != .invalid else { return nil }
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return SocketClosed(code: code.rawValue, reason: text)
    }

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
            if let closed = Self.closed(code: task.closeCode, reason: task.closeReason) {
                throw closed
            }
            throw error
        }
    }

    func ping() async throws -> Duration {
        // Abbrechbar: haengt das Pong-Ergebnis mal (unter Last beobachtet),
        // darf ein Abbruch der Verbindung nicht blockieren - sonst wartet
        // RelayConnection.serve fuer immer auf diese Aufgabe.
        let start = ContinuousClock.now
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                task.sendPing { error in
                    if let error { c.resume(throwing: error) } else { c.resume() }
                }
            }
        } onCancel: {
            task.cancel()
        }
        // Der Pong ist eingetroffen: die vergangene Zeit ist die Round-Trip-Zeit.
        return ContinuousClock.now - start
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
