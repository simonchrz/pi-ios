import Foundation
import Observation
import PiProto
import SwiftProtobuf

// MARK: - Requests und Aktionen

extension PiClient {

    func request(_ s: SessionState, _ body: SessionMessage.OneOf_Body, requestID: String,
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

    func failPending(to ref: SessionRef, _ message: String) {
        for (id, p) in pending where p.to.sameSession(as: ref) {
            pending[id] = nil
            p.timeout.cancel()
            p.continuation.resume(returning: Self.errorReply(id, .sessionGone, message))
        }
    }

    func failAllPending(_ message: String) {
        let all = pending
        pending = [:]
        for (id, p) in all {
            p.timeout.cancel()
            p.continuation.resume(returning: Self.errorReply(id, .sessionGone, message))
        }
    }

    static func errorReply(_ requestID: String, _ code: ErrorCode, _ message: String) -> SessionMessage {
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

    /// Bricht den laufenden Turn ab und schickt den Prompt, sobald pi ruht.
    /// Anders als `.steer`, das erst nach der laufenden Antwort samt ihren
    /// Tool-Aufrufen greift, beginnt pi so sofort neu; was die laufende
    /// Antwort noch geschrieben hätte, geht verloren. Ruht pi nicht binnen
    /// `limit`, geht nichts raus: ein Prompt hinter einem abgebrochenen
    /// Turn bliebe sonst womöglich in pis Warteschlange liegen.
    public func promptInterrupting(_ text: String, images: [PreparedImage] = [], files: [PreparedFile] = [],
                                   to id: String, limit: Duration = .seconds(10)) async throws {
        guard state.isReady else { throw PiError.notConnected() }
        if sessions[id]?.info.working == true {
            // Schlägt das fehl, war der Turn meist schon vorbei; ob pi
            // ruht, zeigt erst `working`.
            try? await abort(id)
            try await waitUntilIdle(id, limit: limit)
        }
        _ = try await submit(text, images: images, files: files, to: id, delivery: .followUp)
    }

    /// Wartet, bis die Session nicht mehr arbeitet, höchstens `limit`.
    func waitUntilIdle(_ id: String, limit: Duration) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        while sessions[id]?.info.working == true {
            guard clock.now < deadline else {
                throw PiError(code: .busy, message: "pi hat den Turn nicht abgebrochen. Nachricht nicht gesendet.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard sessions[id] != nil else {
            throw PiError(code: .sessionGone, message: "Die Session gibt es nicht mehr.")
        }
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
