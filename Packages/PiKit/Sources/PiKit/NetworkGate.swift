import Foundation
import Network

/// Was die App vom Netz wissen muss: ob es eins gibt und ob es ein lokales
/// ist (WLAN oder Kabel) oder ein VPN, über das ein Relay im Heimnetz
/// erreichbar wäre.
public struct NetPath: Equatable, Sendable {
    public var satisfied: Bool
    public var usesLAN: Bool
    /// Der Weg läuft durch einen Tunnel (WireGuard, IPsec der FRITZ!Box …):
    /// Darüber kann das Heimnetz auch über Mobilfunk erreichbar sein.
    public var usesVPN: Bool

    public init(satisfied: Bool, usesLAN: Bool, usesVPN: Bool = false) {
        self.satisfied = satisfied
        self.usesLAN = usesLAN
        self.usesVPN = usesVPN
    }

    /// Ob ein Relay im Heimnetz über diesen Weg erreichbar sein kann.
    public var reachesHome: Bool { usesLAN || usesVPN }
}

/// Entscheidet, was ein Netzwechsel für die Verbindung zum Relay bedeutet.
/// Ohne das wartet die App nach der Rückkehr ins WLAN bis zum nächsten
/// Backoff-Versuch (bis 30 s), und ohne WLAN versucht sie es endlos.
public enum NetworkGate {
    public enum Action: Equatable, Sendable {
        case none
        /// Jetzt neu verbinden, statt auf den Backoff zu warten.
        case reconnect
        /// Keine Versuche, bis ein passendes Netz da ist.
        case pause(reason: String)
    }

    public static let noNetwork = "Kein Netz."
    public static let noLAN = "Nicht im WLAN oder VPN: Das Relay ist nur im Heimnetz erreichbar."

    /// `relayIsLocal`: Das Relay hat eine Adresse im Heimnetz und ist über
    /// Mobilfunk nicht erreichbar. `ready`: Die Verbindung steht gerade.
    public static func decide(previous: NetPath?, current: NetPath, relayIsLocal: Bool, ready: Bool) -> Action {
        guard current.satisfied else { return .pause(reason: noNetwork) }
        if relayIsLocal, !current.reachesHome { return .pause(reason: noLAN) }
        // Eine stehende Verbindung bleibt; ist sie über das alte Netz
        // gelaufen, merkt das der nächste Ping.
        guard !ready else { return .none }
        return previous == current ? .none : .reconnect
    }

    /// Ob eine Relay-Adresse im Heimnetz liegt: private IPv4-Bereiche,
    /// link-local, localhost und typische Namen lokaler Netze.
    public static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" { return true }
        for suffix in [".local", ".lan", ".home", ".home.arpa", ".fritz.box", ".internal"] where host.hasSuffix(suffix) {
            return true
        }
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        if parts.count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (127, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            default: return false
            }
        }
        // IPv6: Unique Local (fc00::/7) und link-local (fe80::/10).
        if host.contains(":") {
            return host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe8")
                || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb") || host == "::1"
        }
        return false
    }
}

/// Meldet Netzwechsel des Geräts (NWPathMonitor) auf dem Main Actor.
@MainActor
public final class NetworkMonitor {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "pi-ios.network")

    public init() {}

    public func start(_ onChange: @escaping @MainActor @Sendable (NetPath) -> Void) {
        monitor.pathUpdateHandler = { path in
            let net = NetPath(
                satisfied: path.status == .satisfied,
                usesLAN: path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet),
                // VPN-Tunnel (utun, ipsec) meldet Network als `.other`.
                usesVPN: path.usesInterfaceType(.other)
            )
            Task { @MainActor in onChange(net) }
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        monitor.cancel()
    }
}
