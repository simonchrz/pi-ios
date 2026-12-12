import Foundation

// MARK: - Push-Gateway (docs/gateway.md im PiRC-Repo)

/// Ein Handle beim Gateway: die Antwort auf eine gelungene Registrierung.
/// Für uns und das Relay opaque; das Relay schickt ihn dem Gateway, wenn es
/// ein gewecktes Telefon benachrichtigen will.
public struct PushHandle: Hashable, Sendable {
    public let value: String
    public init(_ value: String) { self.value = value }
}

/// Was beim Registrieren am Gateway schiefgehen kann (docs/gateway.md).
public enum PushGatewayError: Error, Equatable, LocalizedError {
    /// 400: die App ist am Gateway nicht erlaubt (`--apps`) oder das Token
    /// ist ungültig.
    case notAllowed(String)
    /// 429: zu viele Versuche.
    case rateLimited
    /// 503 oder Netzwerk: das Gateway ist gerade nicht zu halten.
    case unavailable(String)
    /// 404/410: ein Handle gilt nicht mehr (beim Wecken).
    case gone
    /// Jede andere Antwort.
    case unexpected(Int)

    public var errorDescription: String? {
        switch self {
        case .notAllowed(let why): "Push-Gateway hat die Registrierung abgelehnt: \(why)"
        case .rateLimited: "Push-Gateway bremst (zu viele Versuche), später erneut versuchen."
        case .unavailable(let why): "Push-Gateway nicht erreichbar: \(why)"
        case .gone: "Die Push-Registrierung gilt nicht mehr."
        case .unexpected(let status): "Push-Gateway antwortete mit Status \(status)."
        }
    }
}

/// Testbare Abstraktion über den HTTP-Post ans Gateway — wie das
/// `WebSocketConnector`-Muster für die Relay-Verbindung.
public protocol PushGatewayTransport: Sendable {
    /// Postet `json` als HTTP-Post und liefert Status und Antwortkörper.
    func post(_ url: URL, json: [String: String]) async throws -> (status: Int, body: Data)
    /// Fragt eine URL per HTTP-Get ab (fuer `/healthz`); liefert Status und
    /// Antwortkörper.
    func get(_ url: URL) async throws -> (status: Int, body: Data)
}

/// Der Post über `URLSession`.
public struct URLSessionPushTransport: PushGatewayTransport {
    public init() {}

    public func post(_ url: URL, json: [String: String]) async throws -> (status: Int, body: Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (status, data)
    }

    public func get(_ url: URL) async throws -> (status: Int, body: Data) {
        let (data, response) = try await URLSession.shared.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (status, data)
    }
}

/// Was für ein Token beim Gateway registriert wird: ein normaler
/// Geräte-Push (`device`, der Standard des Gateways) oder das Token einer
/// Live Activity (`activity`; docs/gateway.md im PiRC-Repo).
public enum PushTokenKind: String, Sendable {
    case device
    case activity
}

/// Registriert das APNs-Token am Gateway und holt das Handle, mit dem das
/// Relay später wecken kann (docs/gateway.md, Abschnitt „Registrieren“).
///
/// Der Gateway läuft beim Herausgeber (push.pirc.dev) oder — für
/// Selbstgehostetes wie diese App — auf eigener Domain. Die Bundle-ID muss
/// am Gateway per `--apps` erlaubt sein, sonst kommt 400.
public struct PushGateway: Sendable {
    public let baseURL: URL
    /// Die Bundle-ID, wie das Gateway sie erwartet (`app` im Register-Body).
    public let app: String
    /// App-Version (`version` im Register-Body), zur Diagnose am Gateway.
    public let version: String
    public let transport: PushGatewayTransport

    public init(baseURL: URL, app: String, version: String,
                transport: PushGatewayTransport = URLSessionPushTransport()) {
        self.baseURL = baseURL
        self.app = app
        self.version = version
        self.transport = transport
    }

    /// Meldet das APNs-Token am Gateway an und liefert das Handle.
    ///
    /// - Parameter token: das APNs-Gerätetoken (Rohe Daten, wie
    ///   `didRegisterForRemoteNotificationsWithDeviceToken` es liefert).
    /// - Parameter environment: `"development"` (Sandbox, ein Development-
    ///   Build) oder `"production"` (App Store). Das Gateway leitet daran
    ///   die APNs-Umgebung weiter.
    /// - Parameter kind: `.device` (normaler Geräte-Push, Gateway-Standard)
    ///   oder `.activity` (das Token einer Live Activity).
    public func register(token: Data, environment: String,
                         kind: PushTokenKind = .device) async throws -> PushHandle {
        let url = baseURL.appending(path: "v1/register")
        var body: [String: String] = [
            "platform": "apns",
            "token": token.hexEncodedString,
            "environment": environment,
            "app": app,
            "version": version,
        ]
        // Kein `kind` ist für das Gateway dasselbe wie "device"; nur der
        // Aktivitäts-Token bekommt den Marker, damit die normale
        // Registrierung unverändert bleibt.
        if kind == .activity { body["kind"] = kind.rawValue }
        let (status, data) = try await transport.post(url, json: body)
        switch status {
        case 200:
            struct Reply: Decodable { let handle: String }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
                  !reply.handle.isEmpty else {
                throw PushGatewayError.unavailable("Handle fehlt in der Antwort")
            }
            return PushHandle(reply.handle)
        case 400:
            let why = (try? JSONDecoder().decode(GatewayReply.self, from: data))?.error ?? "abgelehnt"
            throw PushGatewayError.notAllowed(why)
        case 429:
            throw PushGatewayError.rateLimited
        case 404, 410:
            throw PushGatewayError.gone
        case 503:
            throw PushGatewayError.unavailable("Gateway nicht verfügbar")
        default:
            throw PushGatewayError.unexpected(status)
        }
    }

    /// Prueft das Gateway ueber `/healthz`. Wirft nicht: Ein Netzwerkfehler
    /// wird zu `.unreachable`, damit die Ansicht das Ergebnis immer anzeigen
    /// kann.
    public func health() async -> GatewayStatus {
        let url = baseURL.appending(path: "healthz")
        do {
            let (status, _) = try await transport.get(url)
            return status == 200 ? .healthy : .unhealthy(status: status)
        } catch {
            return .unreachable
        }
    }

    private struct GatewayReply: Decodable { let error: String }
}

extension Data {
    /// APNs-Token als Kleinschreib-Hex, wie es Push-Dienste erwarten.
    /// (Falls das pirc-gateway base64 erwartet, ist das die eine Stelle zum
    /// Umstellen — bei der ersten echten Registrierung gegen das eigene
    /// Gateway gegenprüfen.)
    var hexEncodedString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Gateway-Adresse aus der Relay-Adresse ableiten

/// Leitet die Gateway-Adresse von der Relay-Adresse ab.
///
/// Regel: gleicher Host, der Pfad fällt weg.
/// - `wss`→`https` ohne Port: Gateway und Relay hinter demselben
///   Reverse-Proxy auf dem Standard-Port (`wss://domain` fürs Relay,
///   `https://domain` fürs Gateway, der Proxy teilt nach Pfad).
/// - `ws`→`http` auf Port 8444, dem Standard-Port von pirc-gateway: ein
///   Relay im Klartext im Heimnetz hat das Gateway direkt neben sich
///   (so auf dem Mac: `~/pirc/gateway/run.sh`).
///
/// Liegt das Gateway auf einem anderen Host, einer anderen Subdomain oder
/// einem anderen Port, ist `from(relay:)` die eine Stelle zum Anpassen — oder
/// die App setzt die Gateway-URL von Hand.
public enum PushGatewayURL {
    /// Wo pirc-gateway ohne `--listen` lauscht.
    public static let gatewayPort = 8444

    public static func from(relay: URL) -> URL? {
        guard let comps = URLComponents(url: relay, resolvingAgainstBaseURL: false) else { return nil }
        let scheme: String
        var port: Int?
        switch comps.scheme?.lowercased() {
        case "wss": scheme = "https"
        case "ws": scheme = "http"; port = gatewayPort
        default: return nil
        }
        guard let host = comps.host, !host.isEmpty else { return nil }
        var out = URLComponents()
        out.scheme = scheme
        out.host = host
        out.port = port
        return out.url
    }
}