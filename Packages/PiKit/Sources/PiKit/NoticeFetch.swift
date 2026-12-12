import Foundation
import PiProto
import SwiftProtobuf

// MARK: - Was ein Push auslöst (docs/design.md, Abschnitt 12, Schritt 13)
//
// Der Push vom Gateway trägt nichts ("A session needs you"). Die
// Notification-Service-Extension meldet sich mit dem Nur-Lese-Schlüssel beim
// Relay an, liest die Sessionliste einmal und schreibt die Mitteilung selbst:
// je Session mit einer Notice, die noch nicht gezeigt wurde, eine.

/// Was zuletzt gemeldet wurde: je Session (SessionInfo.id) die Nummer ihrer
/// letzten Notice, und wann die Liste zuletzt gelesen wurde (Millisekunden,
/// Uhr des Telefons). Überdauert die Wecks; die App schreibt es auch, wenn
/// sie in den Hintergrund geht, damit nichts gemeldet wird, was man schon
/// gesehen hat.
public struct ShownNotices: Codable, Equatable, Sendable {
    public var numbers: [String: UInt64]
    public var since: UInt64?

    public init(numbers: [String: UInt64] = [:], since: UInt64? = nil) {
        self.numbers = numbers
        self.since = since
    }

    /// Alles, was gerade in der Liste steht, gilt als gesehen.
    public static func seen(_ sessions: [SessionInfo], at now: UInt64) -> ShownNotices {
        ShownNotices(numbers: Dictionary(sessions.map { ($0.id, $0.notice?.number ?? 0) }, uniquingKeysWith: max),
                     since: now)
    }

    /// Jetzt in Millisekunden, wie `since` es braucht.
    public static var now: UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }
}

public enum NoticeNews {
    /// Die Mitteilungen für Sessions, deren Notice nach der zuletzt gezeigten
    /// kommt, und was danach als gezeigt gilt (web/core/notices.ts im
    /// PiRC-Repo). Eine Session, die zum ersten Mal auftaucht, ist nur neu,
    /// wenn ihre Notice nach `since` liegt (die Nummer ist die Uhr des
    /// Hosts); eine, die fehlt, wird vergessen. Stummgeschaltete zählen als
    /// gezeigt, damit Lautschalten keine alten meldet.
    public static func news(_ shown: ShownNotices, _ sessions: [SessionInfo], now: UInt64)
        -> (alerts: [BackgroundWatch.Alert], shown: ShownNotices) {
        var alerts: [BackgroundWatch.Alert] = []
        var next: [String: UInt64] = [:]
        for s in sessions where !s.startsAgents {
            let number = s.notice?.number ?? 0
            let last = shown.numbers[s.id] ?? shown.since ?? number
            if let notice = s.notice, number > last, !s.notificationsMuted {
                alerts.append(BackgroundWatch.alert(notice, in: s))
            }
            next[s.id] = max(number, shown.numbers[s.id] ?? 0)
        }
        return (alerts, ShownNotices(numbers: next, since: now))
    }
}

/// Was beim Lesen nach einem Push schiefgehen kann.
public enum NoticeFetchError: Error, Equatable {
    /// Das Relay lehnte ab oder schickte einen Error: Code und Text.
    case refused(String)
    /// Angemeldet, aber nicht als Nur-Lese-Schlüssel.
    case notReadOnly
    /// Etwas anderes als erwartet.
    case unexpected(String)
    case timedOut
}

public enum NoticeFetch {
    /// Meldet sich mit dem Nur-Lese-Schlüssel `key` an, liest die
    /// Sessionliste einmal und schließt.
    public static func sessions(relay: URL, key: DeviceKey, software: String = "pi-ios-notices/0.1",
                                connector: WebSocketConnector = URLSessionConnector(),
                                timeout: Duration = .seconds(20)) async throws -> [SessionInfo] {
        let socket = connector.connect(to: relay, maxMessageBytes: 17 << 20)
        defer { socket.close() }
        return try await withThrowingTaskGroup(of: [SessionInfo].self) { group in
            group.addTask { try await read(socket, key: key, software: software) }
            group.addTask {
                try await Task.sleep(for: timeout)
                socket.close()
                throw NoticeFetchError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw NoticeFetchError.timedOut }
            return first
        }
    }

    private static func read(_ socket: WebSocket, key: DeviceKey, software: String) async throws -> [SessionInfo] {
        var hello = Pirc_V1alpha1_Hello()
        hello.protocolVersion = .current
        hello.role = .client
        hello.publicKey = key.publicKey
        hello.software = software
        try await send(socket, .hello(hello))
        guard case .challenge(let c) = try await next(socket) else { throw NoticeFetchError.unexpected("Challenge") }
        var auth = Pirc_V1alpha1_Auth()
        auth.signature = try key.signChallenge(c.nonce)
        try await send(socket, .auth(auth))
        guard case .welcome(let w) = try await next(socket) else { throw NoticeFetchError.unexpected("Welcome") }
        guard w.readOnly else { throw NoticeFetchError.notReadOnly }

        try await send(socket, .subscribeSessions(Pirc_V1alpha1_SubscribeSessions()))
        var out: [SessionInfo] = []
        while true {
            guard case .sessionList(let l) = try await next(socket) else { continue }
            for e in l.sessions where e.hasSession {
                if let a = try? SessionAnnouncement(serializedBytes: e.payload) {
                    out.append(SessionInfo(entry: e, announcement: a))
                }
            }
            if !l.more { return out }
        }
    }

    private static func send(_ socket: WebSocket, _ body: Frame.OneOf_Body) async throws {
        var f = Frame()
        f.body = body
        try await socket.send(try f.serializedBytes())
    }

    /// Der nächste Frame; ein Error-Frame wird geworfen.
    private static func next(_ socket: WebSocket) async throws -> Frame.OneOf_Body? {
        let f = try Frame(serializedBytes: try await socket.receive())
        if case .error(let e) = f.body { throw NoticeFetchError.refused("\(e.code): \(e.message)") }
        return f.body
    }
}

// MARK: - Was App und Extension teilen

/// Relay, Nur-Lese-Schlüssel und das zuletzt Gemeldete, in der App Group:
/// die App schreibt Relay und Schlüssel, wenn Push eingerichtet ist, und das
/// Gesehene beim Wechsel in den Hintergrund; die Extension liest und schreibt
/// das Gemeldete. Nach dem ersten Entsperren lesbar, wie der Schlüssel des
/// Geräts — vorher bleibt es beim festen Text des Pushs.
public struct NoticeShare: Codable, Equatable, Sendable {
    public var relay: URL?
    /// Ed25519-Seed des Nur-Lese-Schlüssels (RegisterReadKey).
    public var readKey: Data?
    /// Der Nur-Lese-Schlüssel ist beim Relay unter dem Schlüssel des Geräts
    /// eingetragen (öffentlicher Teil des Geräteschlüssels).
    public var registeredFor: Data?
    public var shown = ShownNotices()

    public init(relay: URL? = nil, readKey: Data? = nil, registeredFor: Data? = nil, shown: ShownNotices = ShownNotices()) {
        self.relay = relay
        self.readKey = readKey
        self.registeredFor = registeredFor
        self.shown = shown
    }
}

/// Die Datei mit dem `NoticeShare`.
public struct NoticeShareStore: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    /// In der App Group; nil, wenn sie fehlt (etwa ohne Signing).
    public static func shared() -> NoticeShareStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ShareInbox.appGroup)
            .map { NoticeShareStore(file: $0.appending(path: "Notices/notices.json")) }
    }

    public func load() -> NoticeShare {
        guard let data = try? Data(contentsOf: file) else { return NoticeShare() }
        return (try? JSONDecoder().decode(NoticeShare.self, from: data)) ?? NoticeShare()
    }

    public func save(_ share: NoticeShare) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(share).write(to: file, options: options)
    }

    /// Alles, was die App gerade in der Liste hat, gilt als gesehen: ein
    /// späterer Push meldet nur, was danach kommt.
    public func markSeen(_ sessions: [SessionInfo], at now: UInt64 = ShownNotices.now) throws {
        try update { $0.shown = .seen(sessions, at: now) }
    }

    /// Beim Entkoppeln: Schlüssel und Relay vergessen.
    public func clear() {
        try? FileManager.default.removeItem(at: file)
    }

    /// Lesen, ändern, schreiben.
    public func update(_ change: (inout NoticeShare) -> Void) throws {
        var share = load()
        change(&share)
        try save(share)
    }
}
