import Foundation
import PiProto

/// Die Summen einer Session (Stats).
public struct SessionStats: Equatable, Sendable {
    public var inputTokens: UInt64
    public var outputTokens: UInt64
    public var cacheReadTokens: UInt64
    public var cacheWriteTokens: UInt64
    /// US-Dollar, wie pi es meldet.
    public var cost: Double
    /// Nil, wenn pi es gerade nicht weiß (z.B. direkt nach dem Kompaktieren).
    public var contextTokens: UInt64?
    public var contextWindow: UInt64

    public var totalTokens: UInt64 { inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens }

    public var contextUse: Double? {
        guard let contextTokens, contextWindow > 0 else { return nil }
        return min(1, Double(contextTokens) / Double(contextWindow))
    }

    init(_ s: Pirc_V1alpha1_Stats) {
        inputTokens = s.total.inputTokens
        outputTokens = s.total.outputTokens
        cacheReadTokens = s.total.cacheReadTokens
        cacheWriteTokens = s.total.cacheWriteTokens
        cost = s.total.cost
        contextTokens = s.hasContextTokens ? s.contextTokens : nil
        contextWindow = s.contextWindow
    }
}

/// Eine gespeicherte Session, die /resume fortsetzen kann.
public struct PastSessionInfo: Identifiable, Equatable, Sendable {
    public var path: String
    public var sessionID: String
    public var cwd: String
    public var name: String
    public var firstPrompt: String
    public var createdAt: Date?
    public var modifiedAt: Date?
    public var messageCount: Int

    public var id: String { path }

    public var title: String {
        if !name.isEmpty { return name }
        if !firstPrompt.isEmpty { return firstPrompt }
        return "Ohne Nachrichten"
    }

    init(_ p: Pirc_V1alpha1_PastSession) {
        path = p.path
        sessionID = p.sessionID
        cwd = p.cwd
        name = p.name
        firstPrompt = p.firstPrompt
        createdAt = p.hasCreatedAt ? p.createdAt.dateOrNil : nil
        modifiedAt = p.hasModifiedAt ? p.modifiedAt.dateOrNil : nil
        messageCount = Int(p.messageCount)
    }
}

/// Ein Zweig in pis Baum (/tree).
public struct BranchInfo: Identifiable, Equatable, Sendable {
    /// Wohin NavigateTree springt; leer bei einem leeren aktuellen Zweig.
    public var leafID: String
    public var current: Bool
    public var prompt: String
    public var last: String
    public var modifiedAt: Date?
    public var messageCount: Int

    public var id: String { leafID.isEmpty ? "current" : leafID }

    init(_ b: Pirc_V1alpha1_Branch) {
        leafID = b.leafID
        current = b.current
        prompt = b.prompt
        last = b.last
        modifiedAt = b.hasModifiedAt ? b.modifiedAt.dateOrNil : nil
        messageCount = Int(b.messageCount)
    }
}

extension PiClient {
    /// Befehle, die als Prompt-Text gehen: Extensions, Prompt-Templates, Skills.
    public func commands(_ id: String) async throws -> [SlashCommand] {
        let reply = try await ask(id, "list_commands") { rid in
            var l = Pirc_V1alpha1_ListCommands()
            l.requestID = rid
            return .listCommands(l)
        }
        guard case .commands(let c) = reply.body else { throw Self.unexpected }
        return c.commands.map { info in
            let origin: CommandOrigin = switch info.source.rawValue {
            case 2: .prompt
            case 3: .skill
            default: .extension
            }
            return SlashCommand(name: info.name, description: info.description_p, origin: origin)
        }
    }

    public func stats(_ id: String) async throws -> SessionStats {
        let reply = try await ask(id, "stats_request") { rid in
            var r = Pirc_V1alpha1_StatsRequest()
            r.requestID = rid
            return .statsRequest(r)
        }
        guard case .stats(let s) = reply.body else { throw Self.unexpected }
        return SessionStats(s)
    }

    /// Gespeicherte Sessions, neueste zuerst: aus dem Ordner der Session oder
    /// aus allen. `truncated`: ältere fehlen.
    public func pastSessions(_ id: String, allFolders: Bool) async throws -> (sessions: [PastSessionInfo], truncated: Bool) {
        let reply = try await ask(id, "list_past_sessions") { rid in
            var l = Pirc_V1alpha1_ListPastSessions()
            l.requestID = rid
            l.allFolders = allFolders
            return .listPastSessions(l)
        }
        guard case .pastSessions(let p) = reply.body else { throw Self.unexpected }
        return (p.sessions.map(PastSessionInfo.init), p.truncated)
    }

    /// Wechselt den pi-Prozess zu einer gespeicherten Session.
    public func resume(_ path: String, in id: String) async throws {
        _ = try await ask(id, "resume") { rid in
            var r = Pirc_V1alpha1_Resume()
            r.requestID = rid
            r.path = path
            return .resume(r)
        }
    }

    public func clone(_ id: String) async throws {
        _ = try await ask(id, "clone") { rid in
            var c = Pirc_V1alpha1_Clone()
            c.requestID = rid
            return .clone(c)
        }
    }

    /// Zweigt vor einer eigenen Nachricht ab; die Nachricht selbst bleibt
    /// draußen, die App bietet ihren Text wieder an.
    public func fork(at entryID: String, in id: String) async throws {
        _ = try await ask(id, "fork") { rid in
            var f = Pirc_V1alpha1_Fork()
            f.requestID = rid
            f.entryID = entryID
            return .fork(f)
        }
    }

    /// Lädt Extensions, Skills und Prompts neu; die Befehle werden danach neu geholt.
    public func reload(_ id: String) async throws {
        sessions[id]?.reloadPending = true
        do {
            _ = try await ask(id, "reload") { rid in
                var r = Pirc_V1alpha1_Reload()
                r.requestID = rid
                return .reload(r)
            }
        } catch {
            sessions[id]?.reloadPending = false
            throw error
        }
    }

    /// Beendet den pi-Prozess. Läuft gerade ein Turn (BUSY), bricht er
    /// erst den Turn ab und gibt pi kurz Zeit, bevor er erneut stoppt.
    public func stop(_ id: String) async throws {
        do {
            try await sendStop(id)
        } catch let error as PiError where error.code == .busy {
            try? await abort(id)
            // Pis Arbeitsstatus wird erst nach dem Abbruch ruhig; ein paar
            // kurze Versuche, dann mit einer eigenen Meldung durchgehen.
            var busy = error
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(300))
                do {
                    try await sendStop(id)
                    return
                } catch let stillBusy as PiError where stillBusy.code == .busy {
                    busy = stillBusy
                }
            }
            throw PiError(code: .busy, message: busy.message + " — bitte im Terminal abbrechen (Esc).")
        }
    }

    private func sendStop(_ id: String) async throws {
        _ = try await ask(id, "stop") { rid in
            var s = Pirc_V1alpha1_Stop()
            s.requestID = rid
            return .stop(s)
        }
    }

    /// Die Zweige der Session, der aktuelle zuerst.
    public func tree(_ id: String) async throws -> (branches: [BranchInfo], truncated: Bool) {
        let reply = try await ask(id, "list_tree") { rid in
            var l = Pirc_V1alpha1_ListTree()
            l.requestID = rid
            return .listTree(l)
        }
        guard case .tree(let t) = reply.body else { throw Self.unexpected }
        return (t.branches.map(BranchInfo.init), t.truncated)
    }

    /// Springt zu einem Zweig; mit `summarize` fasst pi den verlassenen zusammen.
    public func navigate(to entryID: String, summarize: Bool, in id: String) async throws {
        _ = try await ask(id, "navigate_tree", timeout: summarize ? Self.longTimeout : Self.requestTimeout) { rid in
            var n = Pirc_V1alpha1_NavigateTree()
            n.requestID = rid
            n.entryID = entryID
            n.summarize = summarize
            return .navigateTree(n)
        }
    }

    static var unexpected: PiError { PiError(code: .internal, message: "Unerwartete Antwort von pi.") }
}
