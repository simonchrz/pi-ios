import Foundation
import Observation
import PiProto
import SwiftProtobuf

// MARK: - Push-Registrierung beim Relay

extension PiClient {

    /// Die Gateway-Adresse, von der Relay-Adresse abgeleitet (siehe
    /// `PushGatewayURL`); nil, solange kein Relay bekannt ist oder das Schema
    /// nicht ws/wss ist.
    public var pushGatewayURL: URL? {
        relayURL.flatMap { PushGatewayURL.from(relay: $0) }
    }

    /// Meldet das Gateway-Handle für diesen Clientschlüssel beim Relay an
    /// (`RegisterPush`). Das Relay merkt sich den Handle je Schlüssel und weckt
    /// das Telefon über das Gateway, wenn ein Turn endet oder gefragt wird und
    /// die App nicht verbunden ist.
    ///
    /// Den Handle liefert das Gateway (`PushGateway.register` mit dem APNs-
    /// Token); diese Methode gibt ihn nur ans Relay weiter.
    public func registerPush(handle: PushHandle) async throws {
        var m = Pirc_V1alpha1_RegisterPush()
        m.handle = handle.value
        _ = try await relayRequest(.registerPush(m))
        pushHandle = handle
    }

    /// Nimmt die Push-Registrierung zurück (`UnregisterPush`); das Relay weckt
    /// das Telefon dann nicht mehr.
    public func unregisterPush() async throws {
        let m = Pirc_V1alpha1_UnregisterPush()
        _ = try await relayRequest(.unregisterPush(m))
        pushHandle = nil
    }

    /// Meldet das Gateway-Handle für die Live Activity einer Session beim
    /// Relay an (`RegisterActivity`). Das Relay behält den Handle je Session
    /// im Speicher und schickt Inhaltsänderungen der Session
    /// (ActivityUpdate) dem Gateway; endet die Session, stößt das Relay das
    /// Ende der Activity an. Erneutes Anmelden ersetzt den Handle — die App
    /// tut das, wenn sie eine Activity startet oder das System ein frisches
    /// Token liefert.
    public func registerActivity(handle: PushHandle, for sessionID: String) async throws {
        guard let s = sessions[sessionID] else {
            throw PiError(code: .sessionGone, message: "Die Session gibt es nicht mehr.")
        }
        var m = Pirc_V1alpha1_RegisterActivity()
        m.session = s.ref
        m.handle = handle.value
        _ = try await relayRequest(.registerActivity(m))
        activityHandles[sessionID] = handle
    }

    /// Nimmt die Aktivitäts-Anmeldung einer Session zurück
    /// (`UnregisterActivity`); das Relay schickt ihr dann keine Inhalte mehr.
    /// Ist die Session schon weg, ist nichts zu tun: das Relay hat den Handle
    /// mit ihr verworfen.
    public func unregisterActivity(for sessionID: String) async throws {
        activityHandles[sessionID] = nil
        guard let s = sessions[sessionID] else { return }
        var m = Pirc_V1alpha1_UnregisterActivity()
        m.session = s.ref
        _ = try await relayRequest(.unregisterActivity(m))
    }

    /// Vollständige Push-Einschreibung: meldet das APNs-Token am Gateway an
    /// und gibt das Handle ans Relay weiter (`RegisterPush`).
    ///
    /// Das Gateway bringt die abgeleitete URL plus Bundle-ID/Version und — für
    /// Tests — einen injizierten Transport mit.
    public func enablePush(apnsToken: Data, environment: String, gateway: PushGateway) async throws {
        let handle = try await gateway.register(token: apnsToken, environment: environment)
        try await registerPush(handle: handle)
    }

    /// Meldet `readKey` als Nur-Lese-Schlüssel dieses Geräts an
    /// (`RegisterReadKey`). Mit ihm liest die Notification-Extension nach
    /// einem Push die Sessionliste, auch vom Sperrbildschirm; mehr darf er
    /// nicht. Ein neuer ersetzt den alten.
    public func registerReadKey(_ readKey: DeviceKey) async throws {
        var m = Pirc_V1alpha1_RegisterReadKey()
        m.publicKey = readKey.publicKey
        _ = try await relayRequest(.registerReadKey(m))
    }

    /// Sorgt dafür, dass die Notification-Extension nach einem Push lesen
    /// kann: ein Nur-Lese-Schlüssel in `store`, beim Relay für diesen
    /// Geräteschlüssel eingetragen, mit der Relay-Adresse. Schon erledigt
    /// (gleiches Relay, gleicher Geräteschlüssel), passiert nichts.
    public func ensureReadKey(in store: NoticeShareStore) async throws {
        guard let relayURL, let key else { throw PiError.notConnected() }
        var share = store.load()
        let readKey = share.readKey.flatMap { try? DeviceKey(rawRepresentation: $0) } ?? DeviceKey()
        if share.relay == relayURL, share.registeredFor == key.publicKey,
           share.readKey == readKey.rawRepresentation { return }
        try await registerReadKey(readKey)
        share.relay = relayURL
        share.readKey = readKey.rawRepresentation
        share.registeredFor = key.publicKey
        try store.save(share)
    }
}
