import Foundation

/// Wie die App ein Relay erreicht und sich dort einmalig registriert.
///
/// `pirc-relay add-client --url ws://<host>:8443 --label iphone` gibt einen
/// Link `pirc://join?relay=<url>&token=<token>` aus (relay/cmd/pirc-relay/join.go).
public struct JoinLink: Equatable, Sendable {
    public var relay: URL
    public var token: String

    public init(relay: URL, token: String) {
        self.relay = relay
        self.token = token
    }

    /// Liest einen `pirc://join`-Link, wie ihn add-client ausgibt oder der QR-Code enthält.
    public init?(link: String) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "pirc",
              comps.host?.lowercased() == "join" || comps.path.lowercased() == "join" || comps.path.lowercased() == "/join"
        else { return nil }
        let items = comps.queryItems ?? []
        guard let relayText = items.first(where: { $0.name == "relay" })?.value,
              let token = items.first(where: { $0.name == "token" })?.value,
              !token.isEmpty,
              let relay = RelayAddress.normalize(relayText)
        else { return nil }
        self.init(relay: relay, token: token)
    }
}

public enum RelayAddress {
    /// Der Pfad, unter dem ein self-hosted Relay v1alpha1 spricht.
    public static let path = "/v1alpha1"

    /// Macht aus einer Eingabe wie `192.168.178.69:8443`, `ws://host:8443` oder
    /// `wss://host/v1alpha1` die WebSocket-URL des Relays. Wie die pi-Extension
    /// hängt sie `/v1alpha1` an, wenn kein Pfad angegeben ist.
    public static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "ws://" + text }
        guard var comps = URLComponents(string: text),
              let scheme = comps.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let host = comps.host, !host.isEmpty
        else { return nil }
        comps.scheme = scheme
        if comps.path.isEmpty || comps.path == "/" { comps.path = path }
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }
}
