import Foundation

/// Wie ein Modellfehler im Verlauf erscheint. Ein Kontextüberlauf ist kein
/// echter Fehler: pi verwirft den Versuch, kompaktiert und schickt ihn
/// erneut. Er wird deshalb ruhig gezeigt statt als rotes Roh-JSON.
public enum ModelFailure: Equatable, Sendable {
    /// Die Anfrage war größer als das Kontextfenster des Modells. Die Zahlen
    /// fehlen, wenn der Anbieter sie nicht nennt.
    case contextOverflow(tokens: Int?, limit: Int?, raw: String)
    case other(String)

    public init(_ message: String?) {
        let text = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { self = .other("Das Modell ist fehlgeschlagen."); return }
        guard Self.isOverflow(text) else { self = .other(text); return }
        let (tokens, limit) = Self.counts(in: text)
        self = .contextOverflow(tokens: tokens, limit: limit, raw: text)
    }

    /// Kurzer Titel für den Verlauf.
    public var title: String {
        switch self {
        case .contextOverflow(let tokens?, let limit?, _):
            "Kontext übergelaufen (\(tokens.formatted()) von max. \(limit.formatted()) Tokens)"
        case .contextOverflow:
            "Kontext übergelaufen"
        case .other(let text):
            text
        }
    }

    // MARK: Erkennung

    /// Auszug der Muster, mit denen pi selbst einen Überlauf erkennt
    /// (pi-ai utils/overflow.js, Stand 1.9.0): nur die, die zu Splash, MLX,
    /// llama.cpp, Ollama und OpenAI-kompatiblen Servern passen.
    private static let overflowPatterns = [
        #"context[_ ]length[_ ]exceeded"#,
        #"exceeds the context window"#,
        #"prompt (?:is )?too long"#,
        #"exceeds (?:the )?(?:model'?s )?maximum context length"#,
        #"maximum context length is \d+"#,
        #"exceeds the available context size"#,
        #"greater than the context length"#,
        #"context window exceeded"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    /// Wie bei pi: Drosselung ist kein Überlauf, auch wenn „too long“ o. ä. vorkommt.
    private static let notOverflow = try! NSRegularExpression(
        pattern: #"rate limit|too many requests"#, options: .caseInsensitive)

    static func isOverflow(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        if notOverflow.firstMatch(in: text, range: range) != nil { return false }
        return overflowPatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    /// „168558 tokens > 163839 maximum“ (Splash, Anthropic-Form).
    private static let countsPattern = try! NSRegularExpression(
        pattern: #"(\d[\d,.]*)\s*tokens?\s*>\s*(\d[\d,.]*)"#, options: .caseInsensitive)

    static func counts(in text: String) -> (Int?, Int?) {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = countsPattern.firstMatch(in: text, range: range),
              let a = Range(m.range(at: 1), in: text), let b = Range(m.range(at: 2), in: text),
              let tokens = Int(text[a].filter(\.isNumber)), let limit = Int(text[b].filter(\.isNumber))
        else { return (nil, nil) }
        return (tokens, limit)
    }
}
