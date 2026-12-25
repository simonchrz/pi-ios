import CryptoKit
import Foundation
import PiProto
import SwiftProtobuf
@testable import PiKit

/// Eine WebSocket-Verbindung im Speicher.
final class FakeSocket: WebSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [Data] = []
    private var waiter: CheckedContinuation<Data, Error>?
    private var closed = false
    let onSend: @Sendable (FakeSocket, Data) -> Void
    /// Die Round-Trip-Zeit, die ping() zurückgibt.
    var pingRTT: Duration = .milliseconds(20)

    init(onSend: @escaping @Sendable (FakeSocket, Data) -> Void) {
        self.onSend = onSend
    }

    func send(_ data: Data) async throws {
        if lock.withLock({ closed }) { throw SocketClosed(code: 1006, reason: "closed") }
        onSend(self, data)
    }

    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            if !inbox.isEmpty {
                let d = inbox.removeFirst()
                lock.unlock()
                c.resume(returning: d)
            } else if closed {
                lock.unlock()
                c.resume(throwing: SocketClosed(code: 1006, reason: "closed"))
            } else {
                waiter = c
                lock.unlock()
            }
        }
    }

    func push(_ frame: Pirc_V1alpha1_Frame) {
        let data: Data = try! frame.serializedBytes()
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.resume(returning: data)
        } else {
            inbox.append(data)
            lock.unlock()
        }
    }

    func ping() async throws -> Duration { pingRTT }

    func close() { close(code: 1000, reason: "") }

    func close(code: Int, reason: String) {
        lock.lock()
        closed = true
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume(throwing: SocketClosed(code: code, reason: reason))
    }
}

/// Ein Relay mit einer pi-Session, gerade genug für die Tests des Clients.
final class FakeRelay: WebSocketConnector, @unchecked Sendable {
    let hostKey = Data(repeating: 7, count: 32)
    let lock = NSLock()
    var validTokens: Set<String> = ["tok"]
    var registered: Set<Data> = []
    var helloTokens: [String] = []
    var sockets: [FakeSocket] = []
    var prompts: [String] = []
    var promptImages: [[Pirc_V1alpha1_Image]] = []
    var promptAttachments: [[Pirc_V1alpha1_Attachment]] = []
    /// Die Bytes von AttachmentChunks, in Reihenfolge.
    var chunks: [Pirc_V1alpha1_AttachmentChunk] = []
    /// Beantwortete Fragebögen.
    var answers: [Pirc_V1alpha1_QuestionnaireAnswer] = []
    /// Ob das Modell der Session laut ListModels Bilder annimmt.
    var modelTakesImages = true
    /// Wie groß der größte Frame des Relays ist (Welcome.max_frame_bytes).
    var maxFrameBytes = 16 << 20
    /// Die Round-Trip-Zeit, die die Test-Sockets beim Ping zurückgeben.
    var pingRTT: Duration = .milliseconds(20)
    /// Ob die Session eine Fragebogen-Frage stellt.
    var withQuestionnaire = false
    /// Ein Launcher-Prozess (pi --pirc-launcher) auf demselben Rechner.
    var withLauncher = false
    /// Ob die Session selbst neben sich starten kann (tmux).
    var sessionLaunches = false
    var launches: [Pirc_V1alpha1_Launch] = []
    var launchedTo: [String] = []
    /// Ob sich der gestartete pi meldet; false: er bleibt stumm.
    var launchAnnounces = true
    /// Der gespeicherte Verlauf der Session; Prompts hängen an.
    var conversation: [Pirc_V1alpha1_ConversationItem] = {
        var u = Pirc_V1alpha1_UserMessage()
        u.text = "erste Frage"
        var it = Pirc_V1alpha1_ConversationItem()
        it.entryID = "e1"
        it.turnID = "e1"
        it.body = .userMessage(u)
        return [it]
    }()
    /// after_entry_id jedes HistoryRequest ("" ohne).
    var historyAfter: [String] = []
    /// limit jedes HistoryRequest.
    var historyLimits: [UInt32] = []
    private var historyPaused = false
    private var heldHistory: [(FakeSocket, Pirc_V1alpha1_Frame)] = []

    func pauseHistory() { lock.withLock { historyPaused = true } }

    func releaseHistory() {
        lock.withLock {
            historyPaused = false
            for (socket, frame) in heldHistory { socket.push(frame) }
            heldHistory = []
        }
    }

    var hasHeldHistory: Bool { lock.withLock { !heldHistory.isEmpty } }

    /// Nach jedem Prompt den Turn mit WorkingChanged(false) beenden.
    var finishTurns = false
    /// Prompts mit diesem Text lehnt die Session ab (INVALID).
    var rejectedPrompts: Set<String> = []
    var renames: [String] = []
    /// Resume, Clone, Fork und NavigateTree, in Reihenfolge.
    var resumedPaths: [String] = []
    var clones = 0
    var forks: [String] = []
    var navigates: [(entryID: String, summarize: Bool)] = []
    var setModels: [Pirc_V1alpha1_Model] = []
    var thinkingLevels: [Pirc_V1alpha1_ThinkingLevel] = []
    var newSessions = 0
    /// Ob Reload mit INVALID abgewiesen wird.
    var refuseReload = false
    /// Ob jeder Stop mit BUSY abgewiesen wird (nie ruhig).
    var alwaysBusy = false
    /// Weitere Requests, die die Session annimmt.
    var extraRequests: [String] = []
    /// Was ListCommands liefert: Name und Herkunft (1 Extension, 2 Prompt, 3 Skill).
    var commandList: [(String, Int)] = []
    var listCommandsCalls = 0
    var compacts: [String] = []
    var reloads = 0
    /// Ob die Session bei der Ankündigung arbeitet (ein Turn läuft).
    var announceWorking = false
    /// Ob Abort den laufenden Turn beendet (WorkingChanged(false), Accepted);
    /// sonst antwortet er mit BUSY, als liefe nichts.
    var abortEndsTurn = false
    var aborts = 0
    /// Ob der erste Stop-Request mit BUSY abgewiesen wird.
    var busyOnStop = false
    var stopCalls = 0
    /// Rechner, die auf Freigabe warten (WatchPendingHosts / ApproveHost).
    var waitingHosts: [Pirc_V1alpha1_PendingHost] = []
    var approvedLabels: [String] = []
    var rejectedKeys: [Data] = []
    /// Registrierte Geräte (WatchKeys) und was damit passiert.
    var knownKeys: [Pirc_V1alpha1_RegisteredKey] = []
    var renamedLabels: [(Data, String)] = []
    var removedKeys: [Data] = []
    /// Ausgestellte Token: Rolle und Label, als Antwort das erste Token.
    var issuedTokens: [(Pirc_V1alpha1_Role, String)] = []
    /// Ob IssueToken mit INVALID abgewiesen wird.
    var refuseIssue = false
    /// Handles, die per RegisterPush gemeldet wurden, in Reihenfolge.
    var pushHandles: [String] = []
    /// Wie oft UnregisterPush ankam.
    var unregisteredPushes = 0
    /// Handles, die per RegisterActivity gemeldet wurden, je Session-ID.
    var activityHandles: [String: String] = [:]
    /// Session-IDs, für die UnregisterActivity ankam.
    var unregisteredActivities: [String] = []
    /// Ob RegisterActivity mit SESSION_NOT_FOUND abgewiesen wird.
    var refuseActivity = false
    /// Per RegisterReadKey eingetragene Nur-Lese-Schlüssel; mit ihnen
    /// angemeldet ist Welcome.read_only gesetzt.
    var readKeys: Set<Data> = []
    private var nonce = Data()
    private var clientKey = Data()
    private var seq: UInt64 = 5

    var ref: Pirc_V1alpha1_SessionRef { ref(session: "s1", instance: "i1") }

    func ref(session: String, instance: String) -> Pirc_V1alpha1_SessionRef {
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = hostKey
        r.sessionID = session
        r.instanceID = instance
        return r
    }

    func entry(_ a: Pirc_V1alpha1_SessionAnnouncement, _ r: Pirc_V1alpha1_SessionRef) -> Pirc_V1alpha1_SessionEntry {
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        e.hostLabel = "macbook"
        e.payload = try! a.serializedBytes()
        return e
    }

    func connect(to url: URL, maxMessageBytes: Int) -> WebSocket {
        let s = FakeSocket { [weak self] socket, data in self?.handle(socket, data) }
        s.pingRTT = pingRTT
        lock.withLock { sockets.append(s) }
        return s
    }

    /// Die Notice der Test-Session: Nummer, Art, Text.
    var notice: (UInt64, Pirc_V1alpha1_NoticeKind, String)?

    /// Kündigt die Test-Session neu an (etwa mit einer neuen Notice).
    func announceAgain() {
        var u = Pirc_V1alpha1_SessionUpdated()
        u.entry = entry(announcement(), ref)
        let socket = lock.withLock { sockets.last }
        socket?.push(frame(.sessionUpdated(u)))
    }

    /// Die Ankündigung der Test-Session.
    func announcement() -> Pirc_V1alpha1_SessionAnnouncement {
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.name = "Test"
        if let notice {
            a.notice.number = notice.0
            a.notice.kind = notice.1
            a.notice.text = notice.2
        }
        a.cwd = "/Users/simon/src/app"
        a.requests = ["prompt", "abort", "history_request", "list_models"] + extraRequests
        a.model.provider = "ollama"
        a.model.id = "qwen"
        a.working = announceWorking
        if withQuestionnaire {
            a.requests += ["answer"]
            var q = Pirc_V1alpha1_Question()
            q.id = "q1"
            q.kind = .questionnaire
            q.title = "Zwei Fragen"
            q.answerable = true
            var i1 = Pirc_V1alpha1_QuestionnaireItem()
            i1.header = "Eins"
            i1.question = "Wie heißt du?"
            var o1 = Pirc_V1alpha1_QuestionnaireOption()
            o1.label = "Simon"
            o1.description_p = "der Besitzer"
            i1.options = [o1]
            var i2 = Pirc_V1alpha1_QuestionnaireItem()
            i2.header = "Zwei"
            i2.question = "Welche farben?"
            i2.multiSelect = true
            i2.options = ["rot", "grün"].map { label in
                var o = Pirc_V1alpha1_QuestionnaireOption()
                o.label = label
                return o
            }
            q.items = [i1, i2]
            a.questions = [q]
        }
        if sessionLaunches {
            a.requests += ["launch", "check_folder", "list_past_sessions"]
            a.launcher = "tmux"
            a.launcherLabel = "neues tmux-Fenster"
        } else {
            a.launcherUnavailable = "pi läuft nicht in tmux"
        }
        return a
    }

    private func frame(_ body: Pirc_V1alpha1_Frame.OneOf_Body) -> Pirc_V1alpha1_Frame {
        var f = Pirc_V1alpha1_Frame()
        f.body = body
        return f
    }

    private func routed(_ m: Pirc_V1alpha1_SessionMessage, from: Pirc_V1alpha1_SessionRef? = nil) -> Pirc_V1alpha1_Frame {
        var r = Pirc_V1alpha1_Routed()
        r.session = from ?? ref
        r.payload = try! m.serializedBytes()
        return frame(.routed(r))
    }

    private func handle(_ socket: FakeSocket, _ data: Data) {
        let f = try! Pirc_V1alpha1_Frame(serializedBytes: data)
        lock.lock(); defer { lock.unlock() }
        switch f.body {
        case .hello(let h):
            helloTokens.append(h.registrationToken)
            clientKey = h.publicKey
            nonce = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
            var c = Pirc_V1alpha1_Challenge()
            c.nonce = nonce
            socket.push(frame(.challenge(c)))
            _ = h
        case .auth(let a):
            var signed = Data("pirc-auth-v1alpha1".utf8)
            signed.append(0)
            signed.append(nonce)
            let pub = try! Curve25519.Signing.PublicKey(rawRepresentation: clientKey)
            let token = helloTokens.last ?? ""
            let readOnly = readKeys.contains(clientKey)
            guard pub.isValidSignature(a.signature, for: signed),
                  readOnly || registered.contains(clientKey) || validTokens.remove(token) != nil
            else {
                var e = Pirc_V1alpha1_Error()
                e.code = .init(rawValue: 10)!
                e.message = "token invalid"
                socket.push(frame(.error(e)))
                return
            }
            if !readOnly { registered.insert(clientKey) }
            var w = Pirc_V1alpha1_Welcome()
            w.readOnly = readOnly
            w.protocolVersion = .init(rawValue: 1)!
            w.maxFrameBytes = UInt32(maxFrameBytes)
            socket.push(frame(.welcome(w)))
        case .watchPendingHosts:
            var p = Pirc_V1alpha1_PendingHosts()
            p.hosts = waitingHosts
            socket.push(frame(.pendingHosts(p)))
        case .approveHost(let a):
            approvedLabels.append(a.label)
            if let at = waitingHosts.firstIndex(where: { $0.publicKey == a.publicKey }) {
                waitingHosts.remove(at: at)
            }
            var d = Pirc_V1alpha1_HostDecided()
            d.requestID = a.requestID
            socket.push(frame(.hostDecided(d)))
            var p = Pirc_V1alpha1_PendingHosts()
            p.hosts = waitingHosts
            socket.push(frame(.pendingHosts(p)))
        case .rejectHost(let r):
            rejectedKeys.append(r.publicKey)
            if let at = waitingHosts.firstIndex(where: { $0.publicKey == r.publicKey }) {
                waitingHosts.remove(at: at)
            }
            var d = Pirc_V1alpha1_HostDecided()
            d.requestID = r.requestID
            socket.push(frame(.hostDecided(d)))
            var p = Pirc_V1alpha1_PendingHosts()
            p.hosts = waitingHosts
            socket.push(frame(.pendingHosts(p)))
        case .watchKeys:
            var k = Pirc_V1alpha1_Keys()
            k.keys = knownKeys
            socket.push(frame(.keys(k)))
        case .renameKey(let r):
            renamedLabels.append((r.publicKey, r.label))
            var c = Pirc_V1alpha1_KeyChanged()
            c.requestID = r.requestID
            socket.push(frame(.keyChanged(c)))
            var k = Pirc_V1alpha1_Keys()
            k.keys = knownKeys
            socket.push(frame(.keys(k)))
        case .removeKey(let r):
            removedKeys.append(r.publicKey)
            if let at = knownKeys.firstIndex(where: { $0.publicKey == r.publicKey }) {
                knownKeys.remove(at: at)
            }
            var c = Pirc_V1alpha1_KeyChanged()
            c.requestID = r.requestID
            socket.push(frame(.keyChanged(c)))
            var k = Pirc_V1alpha1_Keys()
            k.keys = knownKeys
            socket.push(frame(.keys(k)))
        case .issueToken(let i):
            if refuseIssue || i.role == .unspecified {
                var e = Pirc_V1alpha1_Error()
                e.code = .invalid
                e.message = "keine Rolle"
                e.requestID = i.requestID
                socket.push(frame(.error(e)))
                return
            }
            issuedTokens.append((i.role, i.label))
            var t = Pirc_V1alpha1_TokenIssued()
            t.requestID = i.requestID
            t.token = "neu-tok"
            var exp = Google_Protobuf_Timestamp()
            exp.seconds = 1_900_000_000
            t.expiresAt = exp
            socket.push(frame(.tokenIssued(t)))
        case .registerPush(let r):
            pushHandles.append(r.handle)
            var p = Pirc_V1alpha1_PushChanged()
            p.requestID = r.requestID
            socket.push(frame(.pushChanged(p)))
        case .registerReadKey(let r):
            readKeys.insert(r.publicKey)
            var c = Pirc_V1alpha1_KeyChanged()
            c.requestID = r.requestID
            socket.push(frame(.keyChanged(c)))
        case .unregisterPush(let r):
            unregisteredPushes += 1
            var p = Pirc_V1alpha1_PushChanged()
            p.requestID = r.requestID
            socket.push(frame(.pushChanged(p)))
        case .registerActivity(let r):
            // Wie das Relay: die Session muss leben.
            if refuseActivity || (r.session.sessionID != "s1" && r.session.sessionID.isEmpty) {
                var e = Pirc_V1alpha1_Error()
                e.code = .sessionNotFound
                e.message = "session not found"
                e.requestID = r.requestID
                socket.push(frame(.error(e)))
                return
            }
            activityHandles[r.session.sessionID] = r.handle
            var a = Pirc_V1alpha1_ActivityChanged()
            a.requestID = r.requestID
            socket.push(frame(.activityChanged(a)))
        case .unregisterActivity(let r):
            unregisteredActivities.append(r.session.sessionID)
            activityHandles[r.session.sessionID] = nil
            var a = Pirc_V1alpha1_ActivityChanged()
            a.requestID = r.requestID
            socket.push(frame(.activityChanged(a)))
        case .subscribeSessions:
            var l = Pirc_V1alpha1_SessionList()
            l.sessions = [entry(announcement(), ref)]
            if withLauncher {
                var la = Pirc_V1alpha1_SessionAnnouncement()
                la.startsAgents = true
                la.requests = ["launch", "list_past_sessions", "check_folder"]
                la.launcher = "tmux"
                la.launcherLabel = "neue tmux-Session"
                la.launcherDescription = "ein Fenster in tmux-Session pirc"
                l.sessions.append(entry(la, ref(session: "", instance: "l1")))
            }
            socket.push(frame(.sessionList(l)))
        case .routed(let r):
            let m = try! Pirc_V1alpha1_SessionMessage(serializedBytes: r.payload)
            func reply(_ body: Pirc_V1alpha1_SessionMessage.OneOf_Body) {
                var out = Pirc_V1alpha1_SessionMessage()
                out.body = body
                socket.push(routed(out, from: r.session))
            }
            switch m.body {
            case .launch(let l):
                launches.append(l)
                launchedTo.append(r.session.instanceID)
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = l.requestID
                reply(.accepted(acc))
                guard launchAnnounces else { break }
                // Der neue pi meldet sich mit der request_id als launch_id.
                var a = Pirc_V1alpha1_SessionAnnouncement()
                a.cwd = l.cwd
                a.launchID = l.requestID
                a.requests = ["prompt", "history_request", "rename"]
                var u = Pirc_V1alpha1_SessionUpdated()
                u.entry = entry(a, ref(session: "s2", instance: "i2"))
                socket.push(frame(.sessionUpdated(u)))
            case .checkFolder(let c):
                if c.path == "~/src/app" {
                    var acc = Pirc_V1alpha1_Accepted()
                    acc.requestID = c.requestID
                    reply(.accepted(acc))
                } else {
                    var e = Pirc_V1alpha1_Error()
                    e.code = .init(rawValue: 4)!
                    e.message = "no such folder: \(c.path)"
                    e.requestID = c.requestID
                    reply(.error(e))
                }
            case .listPastSessions(let lp):
                var past = Pirc_V1alpha1_PastSessions()
                past.requestID = lp.requestID
                for (i, cwd) in ["/Users/simon/src/alt", "/Users/simon/src/neu", "/Users/simon/src/app"].enumerated() {
                    var p = Pirc_V1alpha1_PastSession()
                    p.path = "/sessions/s\(i).json"
                    p.sessionID = "sid\(i)"
                    p.cwd = cwd
                    p.name = i == 0 ? "erste" : ""
                    p.firstPrompt = i == 0 ? "" : "prompt \(i)"
                    p.modifiedAt = .init(date: Date(timeIntervalSince1970: Double(1000 + i)))
                    p.messageCount = UInt32(3 + i)
                    past.sessions.append(p)
                }
                reply(.pastSessions(past))
            case .rename(let rn):
                renames.append(rn.name)
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = rn.requestID
                reply(.accepted(acc))
            case .historyRequest(let h):
                historyAfter.append(h.afterEntryID)
                historyLimits.append(h.limit)
                var hist = Pirc_V1alpha1_History()
                hist.requestID = h.requestID
                if !h.afterEntryID.isEmpty, let at = conversation.lastIndex(where: { $0.entryID == h.afterEntryID }) {
                    hist.items = Array(conversation[(at + 1)...])
                    hist.fromEntry = true
                } else {
                    hist.items = conversation
                }
                if h.limit > 0, hist.items.count > Int(h.limit) {
                    // Wie das Relay: die neuesten, ohne from_entry.
                    hist.items = Array(conversation.suffix(Int(h.limit)))
                    hist.fromEntry = false
                    hist.truncated = true
                }
                hist.seq = seq
                var reply = Pirc_V1alpha1_SessionMessage()
                reply.body = .history(hist)
                if historyPaused { heldHistory.append((socket, routed(reply))) }
                else { socket.push(routed(reply)) }
            case .listModels(let l):
                var info = Pirc_V1alpha1_ModelInfo()
                info.model.provider = "ollama"
                info.model.id = "qwen"
                info.images = modelTakesImages
                var models = Pirc_V1alpha1_Models()
                models.requestID = l.requestID
                models.models = [info]
                models.current = info
                var reply = Pirc_V1alpha1_SessionMessage()
                reply.body = .models(models)
                socket.push(routed(reply))
            case .prompt(let p):
                if rejectedPrompts.contains(p.text) {
                    var e = Pirc_V1alpha1_Error()
                    e.code = .init(rawValue: 4)!
                    e.message = "abgelehnt: \(p.text)"
                    e.requestID = p.requestID
                    reply(.error(e))
                    break
                }
                prompts.append(p.text)
                promptImages.append(p.images)
                promptAttachments.append(p.attachments)
                // Wie die Extension: erst das Event, dann Accepted.
                seq += 1
                var u = Pirc_V1alpha1_UserMessage()
                u.text = p.text
                u.requestID = p.requestID
                var it = Pirc_V1alpha1_ConversationItem()
                it.entryID = "e\(conversation.count + 1)"
                it.turnID = it.entryID
                it.body = .userMessage(u)
                conversation.append(it)
                var ev = Pirc_V1alpha1_SessionEvent()
                ev.seq = seq
                ev.body = .item(it)
                var evMsg = Pirc_V1alpha1_SessionMessage()
                evMsg.body = .event(ev)
                socket.push(routed(evMsg))
                if finishTurns {
                    seq += 1
                    var done = Pirc_V1alpha1_SessionEvent()
                    done.seq = seq
                    done.workingChanged.working = false
                    var doneMsg = Pirc_V1alpha1_SessionMessage()
                    doneMsg.body = .event(done)
                    socket.push(routed(doneMsg))
                }
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = p.requestID
                var accMsg = Pirc_V1alpha1_SessionMessage()
                accMsg.body = .accepted(acc)
                socket.push(routed(accMsg))
            case .listCommands(let lc):
                listCommandsCalls += 1
                var c = Pirc_V1alpha1_Commands()
                c.requestID = lc.requestID
                c.commands = commandList.map { name, source in
                    var info = Pirc_V1alpha1_CommandInfo()
                    info.name = name
                    info.description_p = "Beschreibung von \(name)"
                    info.source = .init(rawValue: source) ?? .init()
                    return info
                }
                reply(.commands(c))
            case .compact(let c):
                compacts.append(c.instructions)
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = c.requestID
                reply(.accepted(acc))
            case .reload(let rl):
                reloads += 1
                if refuseReload {
                    var e = Pirc_V1alpha1_Error()
                    e.code = .invalid
                    e.message = "keine Extensions"
                    e.requestID = rl.requestID
                    reply(.error(e))
                    break
                }
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = rl.requestID
                reply(.accepted(acc))
                // Nach dem Reload: neue Befehle, die Session wird neu angekündigt.
                commandList.append(("neu", 2))
                var u = Pirc_V1alpha1_SessionUpdated()
                u.entry = entry(announcement(), ref)
                socket.push(frame(.sessionUpdated(u)))
            case .statsRequest(let sr):
                var st = Pirc_V1alpha1_Stats()
                st.requestID = sr.requestID
                st.total.inputTokens = 1000
                st.total.outputTokens = 200
                st.total.cost = 0.5
                st.contextTokens = 3000
                st.contextWindow = 12000
                reply(.stats(st))
            case .abort(let a):
                aborts += 1
                if abortEndsTurn {
                    seq += 1
                    var done = Pirc_V1alpha1_SessionEvent()
                    done.seq = seq
                    done.workingChanged.working = false
                    var doneMsg = Pirc_V1alpha1_SessionMessage()
                    doneMsg.body = .event(done)
                    socket.push(routed(doneMsg))
                    var acc = Pirc_V1alpha1_Accepted()
                    acc.requestID = a.requestID
                    reply(.accepted(acc))
                    break
                }
                var e = Pirc_V1alpha1_Error()
                e.code = .init(rawValue: 8)!
                e.message = "nichts zu stoppen"
                e.requestID = a.requestID
                var reply = Pirc_V1alpha1_SessionMessage()
                reply.body = .error(e)
                socket.push(routed(reply))
            case .attachmentChunk(let c):
                // Wie die Extension: keine Antwort; das Prompt trägt das Resultat.
                chunks.append(c)
            case .answer(let a):
                if case .questionnaire(let q) = a.value {
                    answers.append(q)
                }
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = a.requestID
                reply(.accepted(acc))
            case .stop(let st):
                stopCalls += 1
                if busyOnStop || alwaysBusy {
                    busyOnStop = false
                    var e = Pirc_V1alpha1_Error()
                    e.code = .init(rawValue: 8)! // BUSY
                    e.message = "pi ist beschaeftigt"
                    e.requestID = st.requestID
                    var reply = Pirc_V1alpha1_SessionMessage()
                    reply.body = .error(e)
                    socket.push(routed(reply))
                } else {
                    var acc = Pirc_V1alpha1_Accepted()
                    acc.requestID = st.requestID
                    reply(.accepted(acc))
                }
            case .listTree(let lt):
                var t = Pirc_V1alpha1_Tree()
                t.requestID = lt.requestID
                var current = Pirc_V1alpha1_Branch()
                current.leafID = "leaf-aktuell"
                current.current = true
                current.prompt = "aktuelle Frage"
                current.last = "letzte Antwort"
                current.messageCount = 6
                var old = Pirc_V1alpha1_Branch()
                old.leafID = "leaf-alt"
                old.current = false
                old.prompt = "alte Frage"
                old.last = "alte Antwort"
                old.messageCount = 4
                t.branches = [current, old]
                reply(.tree(t))
            case .navigateTree(let n):
                navigates.append((n.entryID, n.summarize))
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = n.requestID
                reply(.accepted(acc))
            case .fork(let f):
                forks.append(f.entryID)
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = f.requestID
                reply(.accepted(acc))
            case .resume(let r):
                resumedPaths.append(r.path)
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = r.requestID
                reply(.accepted(acc))
            case .clone(let cl):
                clones += 1
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = cl.requestID
                reply(.accepted(acc))
            case .setModel(let sm):
                setModels.append(sm.model)
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = sm.requestID
                reply(.accepted(acc))
            case .setThinkingLevel(let st):
                thinkingLevels.append(st.level)
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = st.requestID
                reply(.accepted(acc))
            case .newSession(let ns):
                newSessions += 1
                var acc = Pirc_V1alpha1_Accepted()
                acc.requestID = ns.requestID
                reply(.accepted(acc))
            default:
                break
            }
        default:
            break
        }
    }
}
