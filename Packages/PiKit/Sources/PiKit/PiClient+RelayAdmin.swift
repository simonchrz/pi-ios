import Foundation
import Observation
import PiProto
import SwiftProtobuf

// MARK: - Host-Freigabe und Schlüsselverwaltung

extension PiClient {

    /// Schickt einen Request ans Relay und wartet auf die Bestätigung
    /// (HostDecided, KeyChanged, TokenIssued, PushChanged, ActivityChanged); wirft bei einem Error.
    func relayRequest(_ incoming: Frame.OneOf_Body, timeout limit: Duration = requestTimeout) async throws -> Frame? {
        guard state.isReady else { throw PiError.notConnected() }
        let requestID = UUID().uuidString
        var body = incoming
        // request_id in die eine Nachricht des Requests schreiben.
        if case .approveHost(var v) = body { v.requestID = requestID; body = .approveHost(v) }
        if case .rejectHost(var v) = body { v.requestID = requestID; body = .rejectHost(v) }
        if case .renameKey(var v) = body { v.requestID = requestID; body = .renameKey(v) }
        if case .removeKey(var v) = body { v.requestID = requestID; body = .removeKey(v) }
        if case .issueToken(var v) = body { v.requestID = requestID; body = .issueToken(v) }
        if case .registerPush(var v) = body { v.requestID = requestID; body = .registerPush(v) }
        if case .unregisterPush(var v) = body { v.requestID = requestID; body = .unregisterPush(v) }
        if case .registerReadKey(var v) = body { v.requestID = requestID; body = .registerReadKey(v) }
        if case .registerActivity(var v) = body { v.requestID = requestID; body = .registerActivity(v) }
        if case .unregisterActivity(var v) = body { v.requestID = requestID; body = .unregisterActivity(v) }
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
