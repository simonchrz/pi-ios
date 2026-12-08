import Foundation
import Observation
import PiProto
import SwiftProtobuf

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
}
