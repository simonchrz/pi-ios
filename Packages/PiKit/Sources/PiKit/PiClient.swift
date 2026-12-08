import Foundation
import Observation
import PiProto
import SwiftProtobuf

/// Ein Fehler, den die Oberfläche zeigen kann: von der Session, vom Relay
/// oder hier entstanden (Timeout, keine Verbindung).
public struct PiError: Error, LocalizedError, Equatable, Sendable {
    public var code: ErrorCode
    public var message: String

    public init(code: ErrorCode, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        if !message.isEmpty { return message }
        switch code {
        case .busy: return "pi ist gerade beschäftigt."
        case .timeout: return "Keine Antwort von pi."
        case .sessionGone, .sessionNotFound: return "Die Session gibt es nicht mehr."
        default: return "Fehler \(code.rawValue)"
        }
    }

    static func notConnected() -> PiError { .init(code: .busy, message: "Keine Verbindung zum Relay.") }
}

/// Eine pi-Session, wie die App sie hält: ihre Infos und ihr Chat.
@MainActor
@Observable
public final class SessionState: Identifiable {
    public let id: String
    public internal(set) var info: SessionInfo
    public internal(set) var chat = Chat()
    /// Ob das aktuelle Modell Bilder annimmt; nil, solange unbekannt.
    public internal(set) var acceptsImages: Bool?
    /// Die Befehle aus ListCommands; nil, solange unbekannt.
    public internal(set) var commands: [SlashCommand]?
    /// Ein vorgemerkter Prompt, den pi nach dem Wiederverbinden abgelehnt hat.
    public internal(set) var queueError: String?

    @ObservationIgnored var ref: SessionRef
    /// Für welches Modell acceptsImages gilt oder gerade erfragt wird.
    @ObservationIgnored var imagesCheckedFor: ModelRef??
    /// Für welche pi-Session `commands` gilt oder gerade geholt wird.
    @ObservationIgnored var commandsFor: String?
    /// Ein Reload läuft: die nächste Ankündigung bringt neue Befehle.
    @ObservationIgnored var reloadPending = false
    /// Mit welcher Session dieser Verbindung zuletzt Attach gesendet wurde.
    @ObservationIgnored var attachedRef: SessionRef?
    /// Das letzte angewandte Event; nil, bis die History da ist.
    @ObservationIgnored var lastSeq: UInt64?
    /// Events, die kamen, während die History geholt wurde.
    @ObservationIgnored var buffered: [SessionEvent]?
    @ObservationIgnored var historyID: String?
    /// Der Verlauf, wie er gespeichert ist (HistoryCache); nil, solange
    /// keiner geladen oder geholt wurde.
    @ObservationIgnored var cachedHistory: History?
    @ObservationIgnored var endTask: Task<Void, Never>?

    init(info: SessionInfo, ref: SessionRef) {
        id = info.id
        self.info = info
        self.ref = ref
    }
}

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
    /// Die Version dieser App aus ihrer Info.plist.
    public var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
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
    private let historyCache: HistoryCache
    /// Schreiben und Löschen im HistoryCache, der Reihe nach und abseits des
    /// Main Threads: ein älterer Stand überschreibt nie einen neueren.
    private let historyWrites: AsyncStream<HistoryWrite>.Continuation

    enum HistoryWrite: Sendable {
        case store(Data, session: String)
        case removeAll
    }
    private let deviceLabel: String
    private let software: String
    private var key: DeviceKey?
    private var connection: RelayConnection?
    /// Eine Session-Liste, die in mehreren Frames kommt.
    private var listing: [SessionEntry]?
    /// Die Sessions, deren Events die App will, zuletzt geöffnete zuletzt.
    private var wanted: [String] = []
    private var pending: [String: Pending] = [:]
    /// Relay-Verwaltung: request_id → Warter auf HostDecided, KeyChanged
    /// oder TokenIssued.
    private var relayPending: [String: Waiting<Result<Frame?, PiError>>] = [:]
    /// Sessions, die ein Launch gestartet hat: launch_id → Session.
    private var launched: [String: String] = [:]
    /// Prompts, die auf die Verbindung warten, je Session (PromptQueue.swift).
    var outbox: [String: [QueuedPrompt]] = [:]
    @ObservationIgnored var flushing: Set<String> = []
    @ObservationIgnored var sentWaiters: [String: CheckedContinuation<Result<Void, PiError>, Never>] = [:]
    /// launch_ids in der Reihenfolge, in der sie kamen: die ältesten fallen zuerst.
    private var launchOrder: [String] = []
    private var launchWaiters: [String: Waiting<String?>] = [:]
    /// So lange wartet der Start auf den neuen pi, nachdem der Launcher lief.
    @ObservationIgnored var launchTimeout: Duration = .seconds(30)

    /// Ein Warter samt seinem Timeout; wer ihn weckt, bricht den Timeout ab.
    private struct Waiting<Value: Sendable> {
        let continuation: CheckedContinuation<Value, Never>
        var timeout: Task<Void, Never>?

        func resume(_ value: Value) {
            timeout?.cancel()
            continuation.resume(returning: value)
        }
    }

    private struct Pending {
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
                case .store(let data, let session): historyCache.store(data, session: session)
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
        c.onRegistered = { [weak self] in self?.tokenUsed() }
        connection = c
    }

    private func tokenUsed() {
        guard let relayURL else { return }
        try? store.write(Names.relay, (try? JSONEncoder().encode(StoredRelay(url: relayURL, token: nil))) ?? Data())
    }

    // MARK: - Verbindung

    public func connect() { connection?.start() }

    public func disconnect() { connection?.stop() }

    public func reconnectNow() { connection?.reconnectNow() }

    private func reset() {
        for s in sessions.values { s.endTask?.cancel() }
        sessions = [:]
        launchers = [:]
        wanted = []
        listing = nil
        pendingHosts = []
        registeredKeys = []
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
            break
        default:
            failAllPending("Verbindung zum Relay verloren")
            for c in relayPending.values { c.resume(.failure(.notConnected())) }
            relayPending = [:]
            for s in sessions.values { s.historyID = nil }
        }
    }

    @discardableResult
    private func send(_ body: Frame.OneOf_Body) -> Bool {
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
        case .routed(let r):
            onRouted(r.session, r.payload)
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
            if wanted.last == s.id { checkImages(s) }
        }

        if s.ref.sessionID != e.session.sessionID {
            // Der Prozess hat die Session gewechselt: der Chat beginnt neu.
            failPending(to: s.ref, "Die Session wurde ersetzt.")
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

    // MARK: - Sessions öffnen

    /// Holt den Chat einer Session und hält ihn live. Höchstens `maxAttached`
    /// bleiben verbunden; die am längsten nicht geöffnete wird getrennt.
    public func open(_ id: String) {
        wanted.removeAll { $0 == id }
        wanted.append(id)
        while wanted.count > Self.maxAttached {
            let old = wanted.removeFirst()
            if let s = sessions[old], let ref = s.attachedRef {
                var d = Pirc_V1alpha1_Detach()
                d.session = ref
                send(.detach(d))
                s.attachedRef = nil
            }
        }
        guard let s = sessions[id], state.isReady else { return }
        checkImages(s)
        loadCommands(s)
        if s.attachedRef == nil || !(s.attachedRef!.sameSession(as: s.ref)) {
            attach(s)
        } else if s.lastSeq == nil, s.historyID == nil {
            fetchHistory(s)
        }
    }

    /// Fragt, ob das Modell der Session Bilder annimmt (ModelInfo.images),
    /// einmal je Modell.
    private func checkImages(_ s: SessionState) {
        let model = s.info.model
        guard s.imagesCheckedFor != .some(model) else { return }
        guard s.info.takes("list_models") else { return }
        s.imagesCheckedFor = .some(model)
        s.acceptsImages = nil
        Task {
            guard let answer = try? await models(s.id), sessions[s.id] === s, s.info.model == model else {
                if s.imagesCheckedFor == .some(model) { s.imagesCheckedFor = nil }
                return
            }
            // current kann fehlen; dann das Modell der Ankündigung. Verglichen
            // nach Provider und ID, der Anzeigename kann abweichen.
            guard let current = answer.current ?? model else { return }
            s.acceptsImages = answer.models.first { $0.model.sameModel(as: current) }?.images
        }
    }

    /// Holt die Befehle der Session (ListCommands), einmal je pi-Session und
    /// nach jedem Reload.
    private func loadCommands(_ s: SessionState) {
        let session = s.ref.sessionID
        guard s.commandsFor != session, s.info.takes("list_commands"), !s.info.requests.isEmpty else { return }
        s.commandsFor = session
        Task {
            let list = try? await commands(s.id)
            guard sessions[s.id] === s, s.ref.sessionID == session else { return }
            if let list {
                s.commands = list
            } else if s.commandsFor == session {
                s.commandsFor = nil
            }
        }
    }

    private func attach(_ s: SessionState) {
        guard state.isReady else { return }
        var a = Pirc_V1alpha1_Attach()
        a.session = s.ref
        send(.attach(a))
        s.attachedRef = s.ref
        fetchHistory(s)
    }

    private func fetchHistory(_ s: SessionState) {
        guard s.historyID == nil else { return }
        if s.buffered == nil { s.buffered = [] }
        let key = s.ref.sessionID
        // Beim ersten Öffnen den gespeicherten Verlauf zeigen; geholt wird
        // dann nur, was danach kam.
        if s.chat.items.isEmpty, s.cachedHistory == nil, !key.isEmpty,
           let data = historyCache.load(session: key), let cached = try? History(serializedBytes: data) {
            s.chat.apply(history: cached, after: nil)
            s.cachedHistory = cached
        }
        s.chat.loading = true
        let requestID = UUID().uuidString
        s.historyID = requestID
        let after = s.chat.lastEntryID
        var h = Pirc_V1alpha1_HistoryRequest()
        h.requestID = requestID
        h.limit = Self.historyLimit
        if let after { h.afterEntryID = after }
        Task {
            let reply = await request(s, .historyRequest(h), requestID: requestID)
            guard sessions[s.id] === s, s.historyID == requestID else { return }
            s.historyID = nil
            guard case .history(let history) = reply.body else {
                // Beim nächsten Reconnect oder Öffnen erneut; bis dahin bleibt, was da ist.
                s.chat.loading = false
                s.buffered = nil
                return
            }
            s.chat.apply(history: history, after: after)
            s.lastSeq = history.seq
            if !key.isEmpty, let merged = HistoryMerge.merge(cached: s.cachedHistory, reply: history, after: after) {
                s.cachedHistory = merged
                saveHistory(merged, session: key)
            }
            let later = s.buffered ?? []
            s.buffered = nil
            for ev in later { apply(ev, to: s) }
        }
    }

    /// Schreibt den Verlauf abseits des Main Threads.
    private func saveHistory(_ history: History, session key: String) {
        guard let data: Data = try? history.serializedBytes() else { return }
        historyWrites.yield(.store(data, session: key))
    }

    private func onRouted(_ ref: SessionRef, _ payload: Data) {
        guard let m = try? SessionMessage(serializedBytes: payload) else { return }
        if case .event(let ev) = m.body {
            guard let s = sessions[SessionInfo.viewID(ref)], s.ref.sessionID == ref.sessionID else { return }
            if s.buffered != nil {
                s.buffered!.append(ev)
            } else {
                apply(ev, to: s)
            }
            return
        }
        let requestID = m.answeredRequestID
        guard !requestID.isEmpty, let p = pending[requestID], p.to.sameSession(as: ref) else { return }
        pending[requestID] = nil
        p.timeout.cancel()
        p.continuation.resume(returning: m)
    }

    private func apply(_ ev: SessionEvent, to s: SessionState) {
        if let last = s.lastSeq {
            if ev.seq <= last { return }
            if ev.seq != last + 1 {
                // Events verpasst: History neu holen, was inzwischen kommt, puffern.
                s.lastSeq = nil
                s.buffered = [ev]
                fetchHistory(s)
                return
            }
        }
        s.lastSeq = ev.seq
        let at = ev.at.dateOrNil ?? Date()
        switch ev.body {
        case .item(let item):
            s.chat.apply(item)
            // Der gespeicherte Verlauf wächst mit: so passt er beim nächsten
            // Nachholen (after_entry_id) wieder zum Chat.
            s.cachedHistory?.items.append(item)
        case .assistantDelta(let d):
            s.chat.apply(delta: d, at: at)
        case .toolProgress(let p):
            s.chat.apply(progress: p)
        case .branchChanged:
            // Die Session ist im Baum woanders: ein anderer Verlauf.
            s.lastSeq = nil
            s.buffered = []
            fetchHistory(s)
        case .extensionUi(let ui):
            s.chat.apply(extensionUI: ui)
        case .workingChanged(let w):
            // Kommt vor der neuen Ankündigung: sofort zeigen.
            s.info.working = w.working
            // Turn vorbei: jetzt speichern, nicht bei jedem Eintrag.
            if !w.working, let h = s.cachedHistory, !s.ref.sessionID.isEmpty {
                let trimmed = HistoryMerge.trimmed(h)
                s.cachedHistory = trimmed
                saveHistory(trimmed, session: s.ref.sessionID)
            }
        default:
            break
        }
    }

    // MARK: - Requests

    private func request(_ s: SessionState, _ body: SessionMessage.OneOf_Body, requestID: String,
                         timeout limit: Duration = requestTimeout) async -> SessionMessage {
        var m = SessionMessage()
        m.requestID = requestID
        m.body = body
        var r = Pirc_V1alpha1_Routed()
        r.session = s.ref
        guard let payload: Data = try? m.serializedBytes() else {
            return Self.errorReply(requestID, .internal, "Request nicht kodierbar")
        }
        r.payload = payload
        let to = s.ref
        return await withCheckedContinuation { c in
            guard send(.routed(r)) else {
                c.resume(returning: Self.errorReply(requestID, .busy, "Keine Verbindung zum Relay."))
                return
            }
            let timeout = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled, let self, let p = self.pending.removeValue(forKey: requestID) else { return }
                p.continuation.resume(returning: Self.errorReply(requestID, .timeout, "Keine Antwort von pi."))
            }
            pending[requestID] = Pending(to: to, continuation: c, timeout: timeout)
        }
    }

    /// Schickt einen Request und wirft, wenn die Antwort ein Error ist.
    func ask(_ id: String, _ name: String, requestID: String = UUID().uuidString,
                     timeout: Duration = requestTimeout,
                     _ make: (String) -> SessionMessage.OneOf_Body) async throws -> SessionMessage {
        guard let s = sessions[id] ?? launchers[id] else {
            throw PiError(code: .sessionGone, message: "Die Session gibt es nicht mehr.")
        }
        guard s.info.takes(name) else {
            throw PiError(code: .invalid, message: "Die pi-Extension dieser Session (\(s.info.extensionVersion)) kann das nicht. Bitte aktualisieren.")
        }
        guard state.isReady else { throw PiError.notConnected() }
        let reply = await request(s, make(requestID), requestID: requestID, timeout: timeout)
        if case .error(let e) = reply.body { throw PiError(code: e.code, message: e.message) }
        return reply
    }

    private func failPending(to ref: SessionRef, _ message: String) {
        for (id, p) in pending where p.to.sameSession(as: ref) {
            pending[id] = nil
            p.timeout.cancel()
            p.continuation.resume(returning: Self.errorReply(id, .sessionGone, message))
        }
    }

    private func failAllPending(_ message: String) {
        let all = pending
        pending = [:]
        for (id, p) in all {
            p.timeout.cancel()
            p.continuation.resume(returning: Self.errorReply(id, .sessionGone, message))
        }
    }

    private static func errorReply(_ requestID: String, _ code: ErrorCode, _ message: String) -> SessionMessage {
        var e = ProtoError()
        e.code = code
        e.message = message
        e.requestID = requestID
        var m = SessionMessage()
        m.requestID = requestID
        m.body = .error(e)
        return m
    }

    // MARK: - Aktionen

    public enum Delivery: Sendable {
        /// Läuft pi gerade, wird der Prompt nach dem Turn ausgeführt.
        case followUp
        /// Läuft pi gerade, unterbricht der Prompt den Turn.
        case steer
    }

    /// Platz für Bilder in einem Prompt: der größte Frame des Relays abzüglich
    /// einer Reserve für Text und Umschlag.
    public var imageByteLimit: Int {
        let frame = connection?.maxFrameBytes ?? 0
        return max(0, (frame > 0 ? frame : Self.assumedFrameBytes) - Self.frameReserve)
    }

    /// Wie viele Bytes Bilder neben `text` in einem Prompt noch Platz haben.
    /// Wirft, wenn schon der Text allein nicht in einen Frame passt.
    public func imageRoom(for text: String) throws -> Int {
        let bytes = text.utf8.count
        let limit = imageByteLimit
        guard bytes <= limit else { throw PromptSizeError.textTooLarge(bytes: bytes, limit: limit) }
        return limit - bytes
    }

    static let assumedFrameBytes = 1 << 20
    static let frameReserve = 64 << 10

    /// Schickt einen Prompt. Er erscheint sofort im Chat und wird ersetzt,
    /// sobald pi ihn bestätigt. `files` gehen vorher als AttachmentChunks.
    public func prompt(_ text: String, images: [PreparedImage] = [], files: [PreparedFile] = [],
                       to id: String, delivery: Delivery = .followUp) async throws {
        _ = try await submit(text, images: images, files: files, to: id, delivery: delivery)
    }

    /// Prüft und sendet einen Prompt oder merkt ihn vor, wenn keine
    /// Verbindung besteht (oder sie beim Senden abriss). Vorgemerkte gehen
    /// beim Wiederverbinden der Reihe nach raus (`flushOutbox`).
    /// `waitForSession`: eine Session, die der Client (noch) nicht kennt,
    /// ist kein Fehler; der Prompt wartet auf ihre Ankündigung.
    func submit(_ text: String, images: [PreparedImage], files: [PreparedFile],
                to id: String, delivery: Delivery,
                waitForSession: Bool = false) async throws -> (requestID: String, queued: Bool) {
        let room = try imageRoom(for: text)
        let imageBytes = images.reduce(0) { $0 + $1.data.count }
        if imageBytes > room {
            throw ImagePreparationError.tooLarge(bytes: imageBytes, limit: room)
        }
        if !files.isEmpty, let s = sessions[id], !s.info.requests.contains("attachment_chunk") {
            throw PiError(code: .invalid,
                         message: "Die pi-Extension dieser Session kann keine Dateien anhängen. Bitte aktualisieren.")
        }
        guard sessions[id] != nil || !state.isReady || waitForSession else {
            throw PiError(code: .sessionGone, message: "Die Session gibt es nicht mehr.")
        }
        let q = QueuedPrompt(requestID: UUID().uuidString, text: text, images: images, files: files, delivery: delivery)
        sessions[id]?.chat.addPending(q)
        // Ohne Verbindung, Session noch unbekannt, oder es warten schon
        // ältere: hinten anstellen.
        if !state.isReady || sessions[id] == nil || !(outbox[id]?.isEmpty ?? true) {
            enqueue(q, for: id)
            return (q.requestID, true)
        }
        do {
            try await deliver(q, to: id)
            return (q.requestID, false)
        } catch where !state.isReady {
            // Die Verbindung riss beim Senden ab. Dieselbe request_id macht
            // ein erneutes Senden unschädlich, falls pi ihn schon hatte.
            enqueue(q, for: id)
            return (q.requestID, true)
        } catch {
            sessions[id]?.chat.removePending(requestID: q.requestID)
            throw error
        }
    }

    /// Schickt einen Prompt samt Datei-Chunks und wartet auf Accepted.
    func deliver(_ q: QueuedPrompt, to id: String) async throws {
        for file in q.files { sendChunks(file, requestID: q.requestID, to: id) }
        _ = try await ask(id, "prompt", requestID: q.requestID) { _ in
            var p = Pirc_V1alpha1_Prompt()
            p.requestID = q.requestID
            p.text = q.text
            p.images = q.images.map { i in
                var img = Pirc_V1alpha1_Image()
                img.mimeType = i.mimeType
                img.data = i.data
                return img
            }
            p.delivery = .init(rawValue: q.delivery == .steer ? 1 : 2) ?? .init()
            p.attachments = q.files.map { f in
                var a = Pirc_V1alpha1_Attachment()
                a.id = f.id
                a.name = f.name
                a.mimeType = f.effectiveMimeType
                a.size = f.size
                return a
            }
            return .prompt(p)
        }
    }

    /// Schickt die Bytes einer Datei als AttachmentChunks, jeder Frame
    /// höchstens `imageByteLimit` Bytes groß (Relay-Limit abzüglich
    /// Reserve). Ohne Antwort; das Prompt-Ergebnis trägt das Resultat.
    func sendChunks(_ file: PreparedFile, requestID: String, to id: String) {
        guard let s = sessions[id] else { return }
        let chunkBytes = max(1, imageByteLimit)
        var offset: UInt64 = 0
        while offset < file.size {
            let end = min(file.size, offset + UInt64(chunkBytes))
            let start = file.data.startIndex + Int(offset)
            var c = Pirc_V1alpha1_AttachmentChunk()
            c.id = file.id
            c.offset = offset
            c.data = file.data[start ..< start + Int(end - offset)]
            var m = SessionMessage()
            m.requestID = requestID
            m.body = .attachmentChunk(c)
            let payload: Data? = try? m.serializedBytes()
            if let payload {
                var r = Pirc_V1alpha1_Routed()
                r.session = s.ref
                r.payload = payload
                send(.routed(r))
            }
            offset = end
        }
    }

    public func abort(_ id: String) async throws {
        _ = try await ask(id, "abort") { rid in
            var a = Pirc_V1alpha1_Abort()
            a.requestID = rid
            return .abort(a)
        }
    }

    public func models(_ id: String) async throws -> (models: [ModelChoice], current: ModelRef?) {
        let reply = try await ask(id, "list_models") { rid in
            var l = Pirc_V1alpha1_ListModels()
            l.requestID = rid
            return .listModels(l)
        }
        guard case .models(let m) = reply.body else { throw PiError(code: .internal, message: "Unerwartete Antwort") }
        return (m.models.map(ModelChoice.init), m.hasCurrent ? ModelRef(m.current.model) : nil)
    }

    public func setModel(_ model: ModelRef, for id: String) async throws {
        _ = try await ask(id, "set_model") { rid in
            var s = Pirc_V1alpha1_SetModel()
            s.requestID = rid
            s.model = model.proto
            return .setModel(s)
        }
    }

    public func setThinking(_ level: ThinkingLevel, for id: String) async throws {
        _ = try await ask(id, "set_thinking_level") { rid in
            var s = Pirc_V1alpha1_SetThinkingLevel()
            s.requestID = rid
            s.level = level.proto
            return .setThinkingLevel(s)
        }
    }

    /// Kompaktiert den Kontext; kann Minuten dauern. Die Ankündigung zeigt
    /// solange `compacting`.
    public func compact(_ id: String, instructions: String = "") async throws {
        _ = try await ask(id, "compact", timeout: Self.longTimeout) { rid in
            var c = Pirc_V1alpha1_Compact()
            c.requestID = rid
            c.instructions = instructions
            return .compact(c)
        }
    }

    public func newSession(_ id: String) async throws {
        _ = try await ask(id, "new_session") { rid in
            var n = Pirc_V1alpha1_NewSession()
            n.requestID = rid
            return .newSession(n)
        }
    }

    public func rename(_ id: String, to name: String) async throws {
        _ = try await ask(id, "rename") { rid in
            var r = Pirc_V1alpha1_Rename()
            r.requestID = rid
            r.name = name
            return .rename(r)
        }
    }

    public enum AnswerValue: Sendable {
        case option(Int)
        case confirmed(Bool)
        case text(String)
        case dismissed
        case questionnaire([QuestionnaireReply])
    }

    /// Beantwortet eine Frage, die pi im Terminal zeigt.
    public func answer(_ questionID: String, with value: AnswerValue, in id: String) async throws {
        _ = try await ask(id, "answer") { rid in
            var a = Pirc_V1alpha1_Answer()
            a.requestID = rid
            a.questionID = questionID
            switch value {
            case .option(let i): a.value = .option(UInt32(i))
            case .confirmed(let b): a.value = .confirmed(b)
            case .text(let t): a.value = .text(t)
            case .dismissed: a.value = .dismissed(true)
            case .questionnaire(let replies):
                var q = Pirc_V1alpha1_QuestionnaireAnswer()
                q.replies = replies.map { r in
                    var reply = Pirc_V1alpha1_QuestionnaireReply()
                    reply.options = r.options.map { UInt32($0) }
                    reply.text = r.text
                    reply.note = r.note
                    return reply
                }
                a.value = .questionnaire(q)
            }
            return .answer(a)
        }
    }
}

/// Eine Antwort auf eine Frage eines Fragebogens: Options-Indizes, die
/// eigene Antwort und eine Notiz, jeweils leer für keine.
public struct QuestionnaireReply: Equatable, Sendable {
    public var options: [Int]
    public var text: String
    public var note: String

    public init(options: [Int] = [], text: String = "", note: String = "") {
        self.options = options
        self.text = text
        self.note = note
    }
}

// MARK: - Neue Agents

extension PiClient {

    /// Ordner für einen neuen Agent auf `host`: die der laufenden Sessions,
    /// dann die gespeicherter Sessions (ListPastSessions), neueste zuerst.
    public func folders(on host: AgentHost) async -> [String] {
        await folderUses(on: host).map(\.path)
    }

    /// Wie `folders(on:)`, mit der letzten Benutzung je Ordner.
    public func folderUses(on host: AgentHost) async -> [FolderUse] {
        // Wo pi gerade läuft, ist jetzt benutzt.
        let now = Date()
        var uses = host.liveFolders.map { FolderUse(path: $0, lastUsed: now) }
        guard let target = host.targetID,
              let reply = try? await ask(target, "list_past_sessions", { rid in
                  var l = Pirc_V1alpha1_ListPastSessions()
                  l.requestID = rid
                  l.allFolders = true
                  return .listPastSessions(l)
              }),
              case .pastSessions(let past) = reply.body
        else { return uses }
        let sorted = past.sessions.sorted { $0.modifiedAt.dateOrNil ?? .distantPast > $1.modifiedAt.dateOrNil ?? .distantPast }
        for p in sorted where !p.cwd.isEmpty {
            if let i = uses.firstIndex(where: { $0.path == p.cwd }) {
                if let d = p.modifiedAt.dateOrNil, uses[i].lastUsed.map({ d > $0 }) ?? true { uses[i].lastUsed = d }
            } else {
                uses.append(FolderUse(path: p.cwd, lastUsed: p.modifiedAt.dateOrNil))
            }
        }
        return uses
    }

    /// Ob `path` auf `host` ein Ordner ist, in dem ein Agent starten kann.
    /// Wirft mit pis Begründung ("no such folder: …"), wenn nicht.
    public func checkFolder(_ path: String, on host: AgentHost) async throws {
        guard let target = host.targetID else { throw Self.cannotLaunch(host) }
        _ = try await ask(target, "check_folder") { rid in
            var c = Pirc_V1alpha1_CheckFolder()
            c.requestID = rid
            c.path = path
            return .checkFolder(c)
        }
    }

    /// Startet einen neuen pi in `folder` auf `host` und gibt die ID seiner
    /// Session zurück, sobald er sich meldet. `name` benennt das tmux-Fenster
    /// bzw. den herdr-Tab und wird der Name der Session.
    public func launch(in folder: String, name: String, on host: AgentHost) async throws -> String {
        guard let target = host.targetID else { throw Self.cannotLaunch(host) }
        let requestID = UUID().uuidString
        _ = try await ask(target, "launch", requestID: requestID) { rid in
            var l = Pirc_V1alpha1_Launch()
            l.requestID = rid
            l.cwd = folder
            l.name = name
            return .launch(l)
        }
        guard let id = await waitForLaunch(requestID) else {
            throw PiError(code: .timeout, message: "Der Agent wurde gestartet, hat sich aber nicht gemeldet. Läuft pi im neuen Fenster?")
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let s = sessions[id], s.info.name.isEmpty, s.info.takes("rename") {
            try? await rename(id, to: trimmed)
        }
        return id
    }

    private static func cannotLaunch(_ host: AgentHost) -> PiError {
        PiError(code: .invalid, message: host.unavailableReason.isEmpty
            ? "Auf \(host.name) kann gerade kein Agent starten."
            : host.unavailableReason)
    }

    /// So viele gestartete Sessions merkt sich der Client für `waitForLaunch`.
    static let launchMemory = 32

    func noteLaunched(_ launchID: String, session id: String) {
        if launched.updateValue(id, forKey: launchID) == nil {
            launchOrder.append(launchID)
            if launchOrder.count > Self.launchMemory {
                launched.removeValue(forKey: launchOrder.removeFirst())
            }
        }
        launchWaiters.removeValue(forKey: launchID)?.resume(id)
    }

    /// Ob ein launch_id noch bekannt ist (für Tests).
    func knowsLaunch(_ launchID: String) -> Bool { launched[launchID] != nil }

    private func waitForLaunch(_ requestID: String) async -> String? {
        if let id = launched[requestID] { return id }
        let limit = launchTimeout
        return await withCheckedContinuation { c in
            let timeout = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                self?.launchWaiters.removeValue(forKey: requestID)?.resume(nil)
            }
            launchWaiters[requestID] = Waiting(continuation: c, timeout: timeout)
        }
    }

    // MARK: - Host-Freigabe und Schlüsselverwaltung

    /// Schickt einen Request ans Relay und wartet auf die Bestätigung
    /// (HostDecided, KeyChanged, TokenIssued); wirft bei einem Error.
    private func relayRequest(_ incoming: Frame.OneOf_Body, timeout limit: Duration = requestTimeout) async throws -> Frame? {
        guard state.isReady else { throw PiError.notConnected() }
        let requestID = UUID().uuidString
        var body = incoming
        // request_id in die eine Nachricht des Requests schreiben.
        if case .approveHost(var v) = body { v.requestID = requestID; body = .approveHost(v) }
        if case .rejectHost(var v) = body { v.requestID = requestID; body = .rejectHost(v) }
        if case .renameKey(var v) = body { v.requestID = requestID; body = .renameKey(v) }
        if case .removeKey(var v) = body { v.requestID = requestID; body = .removeKey(v) }
        if case .issueToken(var v) = body { v.requestID = requestID; body = .issueToken(v) }
        let outcome: Result<Frame?, PiError> = await withCheckedContinuation { (c: CheckedContinuation<Result<Frame?, PiError>, Never>) in
            guard send(body) else {
                c.resume(returning: .failure(PiError.notConnected()))
                return
            }
            let timeout = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled, let self, let w = self.relayPending.removeValue(forKey: requestID) else { return }
                w.resume(.failure(PiError(code: .timeout, message: "Keine Antwort vom Relay.")))
            }
            relayPending[requestID] = Waiting(continuation: c, timeout: timeout)
        }
        return try outcome.get()
    }

    /// Gib einen wartenden Rechner frei (optional mit neuem Label).
    public func approveHost(_ host: PendingHostInfo, label: String = "") async throws {
        var a = Pirc_V1alpha1_ApproveHost()
        a.publicKey = host.publicKey
        a.label = label
        _ = try await relayRequest(.approveHost(a))
    }

    /// Weijs einen wartenden Rechner ab; er fragt beim nächsten Mal wieder an.
    public func rejectHost(_ host: PendingHostInfo) async throws {
        var r = Pirc_V1alpha1_RejectHost()
        r.publicKey = host.publicKey
        _ = try await relayRequest(.rejectHost(r))
    }

    /// Benennt ein registriertes Gerät um.
    public func renameKey(_ key: RegisteredDeviceInfo, to label: String) async throws {
        var r = Pirc_V1alpha1_RenameKey()
        r.publicKey = key.publicKey
        r.label = label
        _ = try await relayRequest(.renameKey(r))
    }

    /// Nimmt ein registriertes Gerät aus der Liste; seine Verbindungen
    /// fallen sofort. Das eigene Gerät kann so nicht entfernt werden.
    public func removeKey(_ key: RegisteredDeviceInfo) async throws {
        var r = Pirc_V1alpha1_RemoveKey()
        r.publicKey = key.publicKey
        _ = try await relayRequest(.removeKey(r))
    }

    /// Stellt ein einmaliges Registrierungs-Token für ein neues Gerät aus.
    public func issueToken(role: RelayRole, label: String = "",
                           lifetime: Duration = .seconds(900)) async throws -> (token: String, expiresAt: Date?) {
        var t = Pirc_V1alpha1_IssueToken()
        t.role = role == .host ? .host : .client
        t.label = label
        t.lifetime = .init(seconds: Int64(lifetime.components.seconds))
        guard let reply = try await relayRequest(.issueToken(t)),
              case .tokenIssued(let issued)? = reply.body else {
            throw PiError(code: .internal, message: "Unerwartete Antwort")
        }
        return (issued.token, issued.expiresAt.dateOrNil)
    }
}
