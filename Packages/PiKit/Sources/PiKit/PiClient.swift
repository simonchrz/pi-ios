import Foundation
import Observation
import PiProto
import SwiftProtobuf

/// Der Client: Kopplung, Verbindung, Session-Liste, Chats und Requests.
@MainActor
@Observable
public final class PiClient {
    // MARK: Konstanten (wie web/core/client.ts im PiRC-Repo)

    /// So lange darf ein Prozess ohne Session sein, bevor er als weg gilt.
    static let endGrace: Duration = .seconds(3)
    /// So lange wartet ein Request auf seine Antwort.
    static let requestTimeout: Duration = .seconds(45)
    /// So lange darf, was pi zusammenfassen lässt, dauern (Compact, Tree).
    static let longTimeout: Duration = .seconds(600)
    /// So viele Einträge holt die History.
    static let historyLimit: UInt32 = 200
    /// So viele Sessions bleiben gleichzeitig verbunden.
    static let maxAttached = 8

    // MARK: Zustand für die Oberfläche

    public private(set) var state: RelayState = .idle
    public private(set) var sessions: [String: SessionState] = [:]
    /// Prozesse, die nur Agents starten (pi --pirc-launcher): keine Sessions.
    public private(set) var launchers: [String: SessionState] = [:]

    /// Die Rechner, auf denen Agents laufen oder starten können.
    public var agentHosts: [AgentHost] {
        AgentHost.collect(sessions.values.map(\.info) + launchers.values.map(\.info))
    }
    public private(set) var relayURL: URL?
    /// Die letzte neue Notice einer schon bekannten Session (Turn fertig,
    /// Fehler, Frage), für Haptik im Vordergrund; nil bis zur ersten.
    public private(set) var latestNotice: NoticeEvent?
    /// Das beim Relay gemerkte Gateway-Handle für diesen Schlüssel; nil, wenn
    /// für Push nicht (mehr) registriert. Setter ist internal: schreibt nur die
    /// Push-Registrierung in PiKit, die App liest nur.
    public internal(set) var pushHandle: PushHandle?

    /// Gateway-Handles für Live-Aktivitäten, je Session-ID
    /// (`registerActivity`). Das Relay behält sie pro Session, bis die
    /// Session endet; die App merkt sich sie, um bei einem frischen Token
    /// neu zu registrieren.
    var activityHandles: [String: PushHandle] = [:]

    public var isPaired: Bool { relayURL != nil }
    public var publicKeyText: String { key?.publicKeyText ?? "" }
    /// Der öffentliche Schlüssel dieses Geräts als Rohe Daten, wie er
    /// in `RegisteredKey.publicKey` ankommt.
    public var publicKeyData: Data { key?.publicKey ?? Data() }

    // MARK: Diagnose

    /// Software und Version des Relays (aus dem Welcome); leer, bis die
    /// Verbindung Established ist.
    public var relaySoftware: String { connection?.relaySoftware ?? "" }
    /// Der größte Frame, den das Relay annimmt, in Bytes; 0 bis zum Login.
    public var maxFrameBytes: Int { connection?.maxFrameBytes ?? 0 }
    /// Die Round-Trip-Zeit des letzten Relay-Pings; nil, bis gemessen wurde
    /// oder die Verbindung nicht steht.
    public private(set) var relayRTT: Duration?
    /// Die Version dieser App aus ihrer Info.plist.
    public var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }
    /// Zustand des Push-Gateways (geprüft gegen `/healthz`); `.unknown`, bis
    /// zur ersten Prüfung.
    public private(set) var gatewayStatus: GatewayStatus = .unknown

    /// Schnappschuss des Verbindungszustands für die Ansicht (Einstellungen,
    /// „Verbindung“): Relay-Zustand, Netzpfad, Push, Latenz, Gateway.
    public var connectionHealth: ConnectionHealth {
        ConnectionHealth(relay: state,
                         network: netPath,
                         pushRegistered: pushHandle != nil,
                         relayIsLocal: relayURL.map(NetworkGate.isLocal) ?? false,
                         latencyMillis: relayRTT?.milliseconds,
                         gateway: gatewayStatus)
    }

    /// Prüft das Push-Gateway gegen `/healthz` und legt das Ergebnis in
    /// `gatewayStatus`. Ohne abgeleitete Gateway-Adresse gilt sie als nicht
    /// eingerichtet. Der Transport ist injizbar (Tests).
    public func refreshGatewayHealth(transport: PushGatewayTransport = URLSessionPushTransport()) async {
        guard let url = pushGatewayURL else { gatewayStatus = .notConfigured; return }
        gatewayStatus = await PushGateway(baseURL: url,
                                          app: Bundle.main.bundleIdentifier ?? "",
                                          version: appVersion,
                                          transport: transport).health()
    }

    // MARK: Relay-Verwaltung

    /// Rechner, die auf eine Freigabe warten, älteste zuerst.
    public private(set) var pendingHosts: [PendingHostInfo] = []
    /// Alle beim Relay registrierten Geräte (Hosts und Clients).
    public private(set) var registeredKeys: [RegisteredDeviceInfo] = []

    /// Arbeitende Sessions zuerst, dann die zuletzt gestarteten.
    public var sortedSessions: [SessionState] {
        sessions.values.sorted { a, b in
            if a.info.working != b.info.working { return a.info.working }
            let da = a.info.startedAt ?? .distantPast, db = b.info.startedAt ?? .distantPast
            if da != db { return da > db }
            return a.id < b.id
        }
    }

    // MARK: Intern

    private let store: SecretStore
    private let connector: WebSocketConnector
    let historyCache: HistoryCache
    /// Schreiben und Löschen im HistoryCache, der Reihe nach und abseits des
    /// Main Threads: ein älterer Stand überschreibt nie einen neueren.
    let historyWrites: AsyncStream<HistoryWrite>.Continuation

    enum HistoryWrite: Sendable {
        case store(History, session: String)
        case removeAll
    }
    private let deviceLabel: String
    private let software: String
    private(set) var key: DeviceKey?
    var connection: RelayConnection?
    /// Ob die App verbunden sein will (Vordergrund), unabhängig vom Netz.
    private var wantsConnection = false
    /// Das letzte gemeldete Netz und, falls es keins fürs Relay ist, warum.
    private var netPath: NetPath?
    private var networkPause: String?
    /// Eine Session-Liste, die in mehreren Frames kommt.
    private var listing: [SessionEntry]?
    /// Die Sessions, deren Events die App will, zuletzt geöffnete zuletzt.
    var wanted: [String] = []
    var pending: [String: Pending] = [:]
    /// Relay-Verwaltung: request_id → Warter auf HostDecided, KeyChanged
    /// oder TokenIssued.
    var relayPending: [String: Waiting<Result<Frame?, PiError>>] = [:]
    /// Sessions, die ein Launch gestartet hat: launch_id → Session.
    var launched: [String: String] = [:]
    /// Prompts, die auf die Verbindung warten, je Session (PromptQueue.swift).
    var outbox: [String: [QueuedPrompt]] = [:]
    @ObservationIgnored var flushing: Set<String> = []
    @ObservationIgnored var sentWaiters: [String: CheckedContinuation<Result<Void, PiError>, Never>] = [:]
    /// launch_ids in der Reihenfolge, in der sie kamen: die ältesten fallen zuerst.
    var launchOrder: [String] = []
    var launchWaiters: [String: Waiting<String?>] = [:]
    /// So lange wartet der Start auf den neuen pi, nachdem der Launcher lief.
    @ObservationIgnored var launchTimeout: Duration = .seconds(30)

    /// Ein Warter samt seinem Timeout; wer ihn weckt, bricht den Timeout ab.
    struct Waiting<Value: Sendable> {
        let continuation: CheckedContinuation<Value, Never>
        var timeout: Task<Void, Never>?

        func resume(_ value: Value) {
            timeout?.cancel()
            continuation.resume(returning: value)
        }
    }

    struct Pending {
        let to: SessionRef
        let continuation: CheckedContinuation<SessionMessage, Never>
        let timeout: Task<Void, Never>
    }

    private struct StoredRelay: Codable {
        var url: URL
        var token: String?
    }

    private enum Names {
        static let key = "device-key"
        static let relay = "relay"
    }

    /// `historyCache`: wo Verläufe zwischen App-Starts liegen; ohne Angabe
    /// nur im Speicher.
    public init(store: SecretStore = KeychainStore(), connector: WebSocketConnector = URLSessionConnector(),
                deviceLabel: String, software: String = "pi-ios/0.1.0",
                historyCache: HistoryCache = MemoryHistoryCache()) {
        self.store = store
        self.historyCache = historyCache
        let (writes, continuation) = AsyncStream.makeStream(of: HistoryWrite.self)
        historyWrites = continuation
        Task.detached(priority: .utility) {
            for await write in writes {
                switch write {
                case .store(let history, let session):
                    if let data: Data = try? history.serializedBytes() {
                        historyCache.store(data, session: session)
                    }
                case .removeAll: historyCache.removeAll()
                }
            }
        }
        self.connector = connector
        self.deviceLabel = deviceLabel
        self.software = software
        if let raw = try? store.read(Names.key), let k = try? DeviceKey(rawRepresentation: raw) {
            key = k
        }
        if let data = try? store.read(Names.relay), let relay = try? JSONDecoder().decode(StoredRelay.self, from: data) {
            relayURL = relay.url
            makeConnection(relay)
        }
    }

    // MARK: - Kopplung

    /// Koppelt die App mit einem Relay. Der erste Login registriert den
    /// Schlüssel mit dem Token; danach ist das Token verbraucht.
    public func pair(with link: JoinLink) throws {
        disconnect()
        reset()
        // Ein neuer Schlüssel je Kopplung: das Relay kennt den alten vielleicht noch.
        let k = DeviceKey()
        try store.write(Names.key, k.rawRepresentation)
        key = k
        let relay = StoredRelay(url: link.relay, token: link.token)
        try store.write(Names.relay, try JSONEncoder().encode(relay))
        relayURL = link.relay
        makeConnection(relay)
        connect()
    }

    /// Meldet das Gerät beim Relay ab (LeaveRelay), wenn verbunden, und
    /// vergisst Relay und Schlüssel.
    public func unpair() async {
        if state.isReady {
            let requestID = UUID().uuidString
            var leave = Pirc_V1alpha1_LeaveRelay()
            leave.requestID = requestID
            send(.leaveRelay(leave))
            // Kurz warten, damit der Frame rausgeht; die Antwort ist egal.
            try? await Task.sleep(for: .milliseconds(300))
        }
        disconnect()
        reset()
        try? store.delete(Names.relay)
        try? store.delete(Names.key)
        historyWrites.yield(.removeAll)
        key = nil
        relayURL = nil
        connection = nil
        state = .idle
    }

    private func makeConnection(_ relay: StoredRelay) {
        guard let key else { return }
        let c = RelayConnection(
            options: .init(url: relay.url, key: key, label: deviceLabel, software: software),
            token: relay.token,
            connector: connector
        )
        c.onState = { [weak self] in self?.onState($0) }
        c.onFrame = { [weak self] in self?.onFrame($0) }
        c.onRouted = { [weak self] ref, message in self?.onRouted(ref, message) }
        c.onRegistered = { [weak self] in self?.tokenUsed() }
        c.onRTT = { [weak self] in self?.relayRTT = $0 }
        connection = c
    }

    private func tokenUsed() {
        guard let relayURL else { return }
        try? store.write(Names.relay, (try? JSONEncoder().encode(StoredRelay(url: relayURL, token: nil))) ?? Data())
    }

    // MARK: - Verbindung

    /// Verbindet, sobald das Netz es erlaubt (`networkChanged`).
    public func connect() {
        wantsConnection = true
        if let networkPause {
            state = .offline(reason: networkPause)
        } else {
            connection?.start()
        }
    }

    public func disconnect() {
        wantsConnection = false
        connection?.stop()
    }

    /// Das Netz des Geräts hat sich geändert (NetworkMonitor). Zurück im
    /// WLAN wird sofort verbunden statt nach dem Backoff; ohne passendes
    /// Netz ruhen die Versuche, statt endlos zu scheitern.
    public func networkChanged(_ path: NetPath) {
        let action = NetworkGate.decide(previous: netPath, current: path,
                                        relayIsLocal: relayURL.map(NetworkGate.isLocal) ?? false,
                                        ready: state.isReady)
        netPath = path
        switch action {
        case .none:
            break
        case .pause(let reason):
            networkPause = reason
            connection?.stop()
            if wantsConnection, connection != nil { state = .offline(reason: reason) }
        case .reconnect:
            let paused = networkPause != nil
            networkPause = nil
            guard wantsConnection else { return }
            if paused { connection?.start() } else { connection?.reconnectNow() }
        }
    }

    public func reconnectNow() { connection?.reconnectNow() }

    private func reset() {
        for s in sessions.values { s.endTask?.cancel() }
        sessions = [:]
        launchers = [:]
        wanted = []
        listing = nil
        pendingHosts = []
        registeredKeys = []
        pushHandle = nil
        for c in relayPending.values { c.resume(.failure(.notConnected())) }
        relayPending = [:]
        failAllPending("Verbindung getrennt")
        dropOutbox(nil, PiError.notConnected())
    }

    private func onState(_ new: RelayState) {
        state = new
        switch new {
        case .ready:
            // Ein frischer Login: das Relay kennt keine Attachments mehr.
            listing = nil
            for s in sessions.values {
                s.attachedRef = nil
                s.historyID = nil
            }
            send(.subscribeSessions(.init()))
            send(.watchPendingHosts(.init()))
            send(.watchKeys(.init()))
        case .connecting:
            relayRTT = nil
        default:
            relayRTT = nil
            failAllPending("Verbindung zum Relay verloren")
            for c in relayPending.values { c.resume(.failure(.notConnected())) }
            relayPending = [:]
            for s in sessions.values {
                s.historyID = nil
                s.buffered = nil
                s.chat.loading = false
            }
        }
    }

    @discardableResult
    func send(_ body: Frame.OneOf_Body) -> Bool {
        var f = Frame()
        f.body = body
        return connection?.send(f) ?? false
    }

    // MARK: - Frames

    func onFrame(_ f: Frame) {
        switch f.body {
        case .sessionList(let l):
            var all = listing ?? []
            all.append(contentsOf: l.sessions)
            if l.more {
                listing = all
                return
            }
            listing = nil
            var seen = Set<String>()
            for e in all { if let id = upsert(e) { seen.insert(id) } }
            for s in sessions.values where !seen.contains(s.id) { endSoon(s) }
            for l in launchers.values where !seen.contains(l.id) { launchers[l.id] = nil }
            // Vorgemerktes für Sessions, die es nicht mehr gibt, fällt weg;
            // der Rest geht jetzt raus.
            for id in outbox.keys where !seen.contains(id) {
                dropOutbox(id, PiError(code: .sessionGone, message: "Die Session gibt es nicht mehr."))
            }
            for id in outbox.keys { flushOutbox(id) }
        case .sessionUpdated(let u):
            if let id = upsert(u.entry) { flushOutbox(id) }
        case .sessionEnded(let e):
            let id = SessionInfo.viewID(e.session)
            if let s = sessions[id], s.ref.sessionID == e.session.sessionID {
                endSoon(s)
            }
            if let l = launchers[id], l.ref.sessionID == e.session.sessionID {
                launchers[id] = nil
            }
            // Das Relay verwirft das Aktivitäts-Handle mit der Session.
            activityHandles[id] = nil
        case .error(let e):
            // Ein Fehler des Relays zu einem Request (z.B. SESSION_NOT_FOUND bei Routed).
            if !e.requestID.isEmpty, let p = pending.removeValue(forKey: e.requestID) {
                p.timeout.cancel()
                p.continuation.resume(returning: Self.errorReply(e.requestID, e.code, e.message))
            } else if !e.requestID.isEmpty,
                      let c = relayPending.removeValue(forKey: e.requestID) {
                c.resume(.failure(PiError(code: e.code, message: e.message)))
            }
        case .pendingHosts(let p):
            pendingHosts = p.hosts.map {
                PendingHostInfo(
                    publicKey: $0.publicKey,
                    label: $0.label,
                    software: $0.software,
                    remote: $0.remote,
                    firstSeen: $0.firstSeen.dateOrNil
                )
            }
        case .keys(let k):
            registeredKeys = k.keys.map {
                RegisteredDeviceInfo(
                    publicKey: $0.publicKey,
                    role: $0.role == .host ? .host : .client,
                    label: $0.label,
                    addedAt: $0.addedAt.dateOrNil,
                    online: $0.online
                )
            }
        case .hostDecided(let d):
            if let c = relayPending.removeValue(forKey: d.requestID) {
                c.resume(.success(nil))
            }
        case .keyChanged(let d):
            if let c = relayPending.removeValue(forKey: d.requestID) {
                c.resume(.success(nil))
            }
        case .tokenIssued(let t):
            if let c = relayPending.removeValue(forKey: t.requestID) {
                c.resume(.success(f))
            }
        case .pushChanged(let p):
            if let c = relayPending.removeValue(forKey: p.requestID) {
                c.resume(.success(f))
            }
        case .activityChanged(let a):
            if let c = relayPending.removeValue(forKey: a.requestID) {
                c.resume(.success(f))
            }
        default:
            break
        }
    }

    @discardableResult
    private func upsert(_ e: SessionEntry) -> String? {
        guard e.hasSession, let a = try? SessionAnnouncement(serializedBytes: e.payload) else { return nil }
        let info = SessionInfo(entry: e, announcement: a)
        // Ein Prozess, der nur Agents startet, ist keine Session: für "Neuer Agent" merken.
        if info.startsAgents {
            if let l = launchers[info.id] {
                l.info = info
                l.ref = e.session
            } else {
                launchers[info.id] = SessionState(info: info, ref: e.session)
            }
            return info.id
        }
        if !info.launchID.isEmpty { noteLaunched(info.launchID, session: info.id) }

        guard let s = sessions[info.id] else {
            let s = SessionState(info: info, ref: e.session)
            sessions[info.id] = s
            // Was vor dem Start der App vorgemerkt wurde (Antwort aus einer
            // Mitteilung), steht im Chat, bis es raus ist.
            for q in outbox[s.id] ?? [] { s.chat.addPending(q) }
            if wanted.contains(s.id) { attach(s) }
            return info.id
        }

        if s.reloadPending {
            s.reloadPending = false
            s.commandsFor = nil
        }
        let back = s.endTask != nil
        s.endTask?.cancel()
        s.endTask = nil
        if s.info != info {
            if let notice = info.notice, notice.number > (s.info.notice?.number ?? 0) {
                latestNotice = NoticeEvent(sessionID: s.id, number: notice.number, kind: notice.kind)
            }
            s.info = info
            s.refreshWaiting()
            if wanted.last == s.id { checkImages(s) }
        }

        if s.ref.sessionID != e.session.sessionID {
            // Der Prozess hat die Session gewechselt: der Chat beginnt neu.
            failPending(to: s.ref, "Die Session wurde ersetzt.")
            s.flushPendingDeltas()
            s.ref = e.session
            s.chat = Chat()
            s.lastSeq = nil
            s.buffered = nil
            s.historyID = nil
            s.cachedHistory = nil
            s.commands = nil
            s.commandsFor = nil
            if wanted.contains(s.id) { attach(s) }
        } else {
            s.ref = e.session
            // Nach einem Reconnect (unserem oder dem des Hosts) neu verbinden und aufholen.
            if wanted.contains(s.id), back || s.attachedRef == nil {
                s.historyID = nil
                attach(s)
            }
        }
        if wanted.last == s.id, state.isReady { loadCommands(s) }
        return info.id
    }

    private func endSoon(_ s: SessionState) {
        s.endTask?.cancel()
        s.endTask = Task { [weak self] in
            try? await Task.sleep(for: Self.endGrace)
            guard !Task.isCancelled, let self, self.sessions[s.id] === s else { return }
            self.sessions[s.id] = nil
            self.failPending(to: s.ref, "Die Session wurde beendet.")
            self.dropOutbox(s.id, PiError(code: .sessionGone, message: "Die Session wurde beendet."))
        }
    }
}
