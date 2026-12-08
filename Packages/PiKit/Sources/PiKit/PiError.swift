import Foundation
import Observation
import PiProto
import SwiftProtobuf

/// Ein Fehler, den die Oberfläche zeigen kann: von der Session, vom Relay
/// oder hier entstanden (Timeout, keine Verbindung).
public struct PiError: Error, LocalizedError, Equatable, Sendable {
    public var code: ErrorCode
    public var message: String

    public init(code: ErrorCode, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        if !message.isEmpty { return message }
        switch code {
        case .busy: return "pi ist gerade beschäftigt."
        case .timeout: return "Keine Antwort von pi."
        case .sessionGone, .sessionNotFound: return "Die Session gibt es nicht mehr."
        default: return "Fehler \(code.rawValue)"
        }
    }

    static func notConnected() -> PiError { .init(code: .busy, message: "Keine Verbindung zum Relay.") }
}
