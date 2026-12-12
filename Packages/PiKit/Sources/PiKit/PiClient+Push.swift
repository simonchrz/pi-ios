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
        var m = Pirc_V1alpha1_UnregisterPush()
        _ = try await relayRequest(.unregisterPush(m))
        pushHandle = nil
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
}