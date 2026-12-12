import Foundation

/// Zustand des Push-Gateways, wie er gegen dessen `/healthz` geprüft wird.
public enum GatewayStatus: Equatable, Sendable {
    /// Keine Gateway-Adresse abgeleitet (Relay läuft ohne `-push-gateway`).
    case notConfigured
    /// `/healthz` antwortete mit 200.
    case healthy
    /// `/healthz` antwortete mit einem Status ungleich 200.
    case unhealthy(status: Int)
    /// Gateway nicht erreichbar (Netzwerkfehler oder Zeitüberschreitung).
    case unreachable
    /// Noch (nicht) geprüft.
    case unknown
}

/// Schnappschuss des Verbindungszustands für die Ansicht (Einstellungen,
/// „Verbindung“).
///
/// Reine Ableitung aus den Eingaben — Relay-Zustand, Netzpfad, Push-
/// Registrierung, Latenz und Gateway-Gesundheit —, damit die Regeln ohne
/// lebende Verbindung testbar sind. Die Ansicht zeigt nur, was hier steht.
public struct ConnectionHealth: Equatable, Sendable {
    public var relay: RelayState
    /// Aktueller Netzpfad; `nil`, wenn noch nicht gemessen.
    public var network: NetPath?
    /// Ob beim Relay ein Push-Handle registriert ist (RegisterPush geklappt).
    public var pushRegistered: Bool
    /// Ob die Relay-Adresse im Heimnetz liegt (von dort aus per WLAN/VPN
    /// erreichbar).
    public var relayIsLocal: Bool
    /// Letzte Round-Trip-Zeit aus dem Ping in Millisekunden; `nil`, wenn noch
    /// nicht gemessen.
    public var latencyMillis: Int?
    public var gateway: GatewayStatus

    public init(relay: RelayState,
                network: NetPath? = nil,
                pushRegistered: Bool = false,
                relayIsLocal: Bool = false,
                latencyMillis: Int? = nil,
                gateway: GatewayStatus = .unknown) {
        self.relay = relay
        self.network = network
        self.pushRegistered = pushRegistered
        self.relayIsLocal = relayIsLocal
        self.latencyMillis = latencyMillis
        self.gateway = gateway
    }

    /// Ob das Relay gerade erreichbar ist (Verbindung steht).
    public var isRelayReady: Bool { relay.isReady }

    /// Ob das Heimnetz — wo das Relay typischerweise läuft — über den aktuellen
    /// Pfad erreichbar ist. Für ein Relay ausserhalb des Heimnetzs immer true
    /// (dann genügt Mobilfunk).
    public var isHomeReachable: Bool {
        guard relayIsLocal else { return true }
        return network?.reachesHome ?? false
    }
}

extension Duration {
    /// Die Dauer in ganzen Millisekunden (abgerundet), für die Anzeige.
    var milliseconds: Int {
        let c = components
        return Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
    }
}
