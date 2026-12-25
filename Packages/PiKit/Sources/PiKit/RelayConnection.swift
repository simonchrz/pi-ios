import Foundation
import PiProto
import SwiftProtobuf

/// Der Zustand der Verbindung zum Relay, wie die Oberfläche ihn zeigt.
public enum RelayState: Equatable, Sendable {
    case idle
    case connecting
    case ready
    /// Getrennt, ein neuer Versuch folgt.
    case offline(reason: String)
    /// Das Relay lehnt dieses Gerät ab. Kein neuer Versuch, bis die App neu gekoppelt wird.
    case refused(reason: String)

    public var isReady: Bool { self == .ready }
}

/// Ein Error-Frame während des Logins.
struct LoginRefused: Error {
    let code: ErrorCode
    let message: String
}

/// Die Verbindung eines Clients zum Relay: Login (Hello, Challenge, Auth,
/// Welcome), Keepalive und Wiederverbinden mit Backoff
/// (relay.proto; relay-client/connection.ts im PiRC-Repo).
@MainActor
final class RelayConnection {
    struct Options {
        var url: URL
        var key: DeviceKey
        var label: String
        var software: String
        var pingInterval: Duration = .seconds(25)
        var loginTimeout: Duration = .seconds(15)
        var minBackoff: Duration = .seconds(1)
        var maxBackoff: Duration = .seconds(30)
        /// Größer als die 16 MiB, die ein Relay höchstens schickt.
        var maxMessageBytes = 17 << 20
    }

    var options: Options
    /// Einmal-Token für die Registrierung, bis der erste Login damit gelingt.
    var token: String?

    var onState: (RelayState) -> Void = { _ in }
    var onFrame: (Frame) -> Void = { _ in }
    var onRouted: (SessionRef, SessionMessage) -> Void = { _, _ in }
    /// Der Login mit Token ist gelungen: das Token ist verbraucht.
    var onRegistered: () -> Void = {}
    /// Wird nach jedem Ping mit der Round-Trip-Zeit zum Relay aufgerufen.
    var onRTT: (Duration) -> Void = { _ in }

    /// Der größte Frame, den das Relay annimmt (Welcome); 0 bis zum ersten Login.
    private(set) var maxFrameBytes = 0

    /// Software und Version des Relays (Welcome); leer bis zum ersten Login.
    private(set) var relaySoftware = ""

    /// Die Round-Trip-Zeit des letzten Pings; nil bis zum ersten.
    private(set) var lastRTT: Duration?

    private(set) var state: RelayState = .idle {
        didSet { if state != oldValue { onState(state) } }
    }

    private let connector: WebSocketConnector
    private var runTask: Task<Void, Never>?
    private var wake: CheckedContinuation<Void, Never>?
    private var outbox: AsyncStream<Data>.Continuation?
    private var attempt = 0
    private var wakeGeneration = 0
    private var socket: WebSocket?

    init(options: Options, token: String?, connector: WebSocketConnector) {
        self.options = options
        self.token = token
        self.connector = connector
    }

    func start() {
        guard runTask == nil else {
            reconnectNow()
            return
        }
        runTask = Task { [weak self] in await self?.run() }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        socket?.close()
        socket = nil
        outbox?.finish()
        outbox = nil
        wake?.resume()
        wake = nil
        state = .idle
    }

    /// Wartet die App gerade auf den nächsten Versuch, beginnt er sofort.
    func reconnectNow() {
        attempt = 0
        wake?.resume()
        wake = nil
    }

    /// Schickt einen Frame. false, wenn keine Verbindung besteht.
    @discardableResult
    func send(_ frame: Frame) -> Bool {
        guard state == .ready, let outbox else { return false }
        guard let data: Data = try? frame.serializedBytes() else { return false }
        outbox.yield(data)
        return true
    }

    // MARK: - Ablauf

    private func run() async {
        while !Task.isCancelled {
            state = .connecting
            let socket = connector.connect(to: options.url, maxMessageBytes: options.maxMessageBytes)
            self.socket = socket
            do {
                try await withLoginTimeout(socket) { try await login(socket) }
                attempt = 0
                try await serve(socket)
            } catch is CancellationError {
                socket.close()
                return
            } catch let refused as LoginRefused {
                socket.close()
                if Self.isFinal(refused.code) {
                    state = .refused(reason: Self.describe(refused))
                    runTask = nil
                    return
                }
                state = .offline(reason: Self.describe(refused))
            } catch let closed as SocketClosed where closed.isRevoked {
                socket.close()
                state = .refused(reason: "Das Relay hat dieses Gerät entfernt.")
                runTask = nil
                return
            } catch {
                socket.close()
                if Task.isCancelled { return }
                state = .offline(reason: Self.describe(error))
            }
            outbox?.finish()
            outbox = nil
            self.socket = nil
            if Task.isCancelled { return }
            await backoff()
        }
    }

    private func login(_ socket: WebSocket) async throws {
        var hello = Pirc_V1alpha1_Hello()
        hello.protocolVersion = .current
        hello.role = .client
        hello.publicKey = options.key.publicKey
        hello.label = options.label
        hello.software = options.software
        let usedToken = token
        if let usedToken { hello.registrationToken = usedToken }
        try await write(socket, .hello(hello))

        let challenge = try await read(socket)
        guard case .challenge(let c) = challenge.body else {
            throw Self.unexpected(challenge, expected: "Challenge")
        }
        var auth = Pirc_V1alpha1_Auth()
        auth.signature = try options.key.signChallenge(c.nonce)
        try await write(socket, .auth(auth))

        let welcome = try await read(socket)
        guard case .welcome(let w) = welcome.body else {
            throw Self.unexpected(welcome, expected: "Welcome")
        }
        maxFrameBytes = Int(w.maxFrameBytes)
        relaySoftware = w.software
        if w.maxFrameBytes > 0 { options.maxMessageBytes = max(options.maxMessageBytes, Int(w.maxFrameBytes) + 1024) }
        if usedToken != nil {
            token = nil
            onRegistered()
        }
    }

    private func serve(_ socket: WebSocket) async throws {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        outbox = continuation
        state = .ready

        try await withThrowingTaskGroup(of: Void.self) { group in
            // Senden, in der Reihenfolge, in der send() aufgerufen wurde.
            group.addTask {
                for await data in stream { try await socket.send(data) }
            }
            // Das Relay pingt uns; wir pingen es, um eine tote Verbindung zu
            // bemerken - und missen dabei die Round-Trip-Zeit.
            let interval = options.pingInterval
            group.addTask { [weak self] in
                while !Task.isCancelled {
                    try await Task.sleep(for: interval)
                    let rtt = try await socket.ping()
                    await self?.recordRTT(rtt)
                }
            }
            group.addTask { [weak self] in
                while true {
                    let data = try await socket.receive()
                    let frame = try Frame(serializedBytes: data)
                    // Der innere Protobuf kann einen ganzen Verlauf enthalten.
                    // Im Empfangstask dekodieren, nicht auf dem MainActor.
                    // Ein einziger Task bewahrt die Reihenfolge aller Frames.
                    if case .routed(let routed) = frame.body {
                        guard let message = try? SessionMessage(serializedBytes: routed.payload) else { continue }
                        try Task.checkCancellation()
                        await self?.deliver(routed.session, message)
                    } else {
                        try Task.checkCancellation()
                        await self?.deliver(frame)
                    }
                }
            }
            // Endet eine der drei Aufgaben (meist mit einem Fehler), ist die
            // Verbindung vorbei. Schließen beendet auch ein wartendes receive().
            defer {
                group.cancelAll()
                socket.close()
            }
            try await group.next()
            throw SocketClosed(code: 1000, reason: "Verbindung beendet")
        }
    }

    private func deliver(_ frame: Frame) {
        onFrame(frame)
    }

    private func deliver(_ ref: SessionRef, _ message: SessionMessage) {
        onRouted(ref, message)
    }

    private func recordRTT(_ rtt: Duration) {
        lastRTT = rtt
        onRTT(rtt)
    }

    private func backoff() async {
        let min = options.minBackoff.components.seconds
        let max = options.maxBackoff.components.seconds
        let base = Double(Swift.min(max, min << Swift.min(attempt, 10)))
        attempt += 1
        let wait = base / 2 + Double.random(in: 0...(base / 2))
        wakeGeneration += 1
        let generation = wakeGeneration
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            wake = c
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                self?.wakeUp(generation)
            }
        }
    }

    /// Setzt das Warten fort, wenn es noch dasselbe ist und weder
    /// reconnectNow() noch stop() es schon beendet haben.
    private func wakeUp(_ generation: Int) {
        guard generation == wakeGeneration, let c = wake else { return }
        wake = nil
        c.resume()
    }

    // MARK: - Hilfen

    /// Antwortet das Relay beim Login nicht, wird die Verbindung geschlossen.
    private func withLoginTimeout(_ socket: WebSocket, _ body: () async throws -> Void) async throws {
        let limit = options.loginTimeout
        let watchdog = Task<Bool, Never> {
            do { try await Task.sleep(for: limit) } catch { return false }
            socket.close()
            return true
        }
        do {
            try await body()
            watchdog.cancel()
        } catch {
            watchdog.cancel()
            if await watchdog.value { throw LoginRefused(code: .timeout, message: "Das Relay antwortet nicht.") }
            throw error
        }
    }

    private func write(_ socket: WebSocket, _ body: Frame.OneOf_Body) async throws {
        var frame = Frame()
        frame.body = body
        let data: Data = try frame.serializedBytes()
        try await socket.send(data)
    }

    private func read(_ socket: WebSocket) async throws -> Frame {
        let frame = try Frame(serializedBytes: try await socket.receive())
        if case .error(let e) = frame.body {
            throw LoginRefused(code: e.code, message: e.message)
        }
        return frame
    }

    private static func unexpected(_ frame: Frame, expected: String) -> Error {
        LoginRefused(code: .invalid, message: "Relay antwortet unerwartet (erwartet: \(expected))")
    }

    /// Fehler, bei denen ein neuer Versuch nichts ändert.
    static func isFinal(_ code: ErrorCode) -> Bool {
        switch code {
        case .tokenInvalid, .unauthenticated, .permissionDenied, .versionUnsupported: return true
        default: return false
        }
    }

    static func describe(_ refused: LoginRefused) -> String {
        switch refused.code {
        case .tokenInvalid:
            return "Der Kopplungs-Code ist ungültig, verbraucht oder abgelaufen. Erzeuge einen neuen mit pirc-relay add-client."
        case .unauthenticated:
            return "Das Relay kennt dieses Gerät nicht (mehr). Bitte neu koppeln."
        case .versionUnsupported:
            return "Das Relay spricht eine andere Protokollversion: \(refused.message)"
        default:
            return refused.message.isEmpty ? "Relay-Fehler \(refused.code.rawValue)" : refused.message
        }
    }

    static func describe(_ error: Error) -> String {
        if let closed = error as? SocketClosed {
            return closed.reason.isEmpty ? "Verbindung getrennt (\(closed.code))" : closed.reason
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .timedOut:
                return "Relay nicht erreichbar. Bist du im WLAN zuhause?"
            case .notConnectedToInternet, .networkConnectionLost:
                return "Kein Netz"
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
