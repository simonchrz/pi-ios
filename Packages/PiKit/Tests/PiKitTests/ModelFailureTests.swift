import Testing
@testable import PiKit

/// Ein Kontextüberlauf erscheint ruhig mit Zahlen statt als rotes Roh-JSON
/// (Splash-400 vom 10.12.); andere Fehler bleiben, wie sie sind.
@Suite struct ModelFailureTests {
    static let splash = #"400: {"message":"prompt exceeds the context window: 168558 tokens > 163839 maximum input tokens","type":"invalid_request_error","code":"context_length_exceeded"}"#

    @Test func splashUeberlaufMitZahlen() {
        let failure = ModelFailure(Self.splash)
        #expect(failure == .contextOverflow(tokens: 168_558, limit: 163_839, raw: Self.splash))
        #expect(failure.title.hasPrefix("Kontext übergelaufen ("))
        #expect(!failure.title.contains("{"))
    }

    @Test(arguments: [
        "prompt is too long: 213462 tokens > 200000 maximum",
        "Requested token count exceeds the model's maximum context length of 131072 tokens",
        "This endpoint's maximum context length is 131072 tokens. However, you requested about 140000 tokens",
        "the request exceeds the available context size, try increasing it",
        "tokens to keep from the initial prompt is greater than the context length",
        "Error: context length exceeded",
    ])
    func andereAnbieterGeltenAlsUeberlauf(_ message: String) {
        guard case .contextOverflow = ModelFailure(message) else {
            Issue.record("kein Überlauf erkannt: \(message)"); return
        }
    }

    @Test func zahlenNurWennSieDastehen() {
        let failure = ModelFailure("Your input exceeds the context window of this model")
        #expect(failure == .contextOverflow(tokens: nil, limit: nil, raw: "Your input exceeds the context window of this model"))
        #expect(failure.title == "Kontext übergelaufen")
        #expect(ModelFailure("prompt is too long: 213,462 tokens > 200,000 maximum")
            == .contextOverflow(tokens: 213_462, limit: 200_000, raw: "prompt is too long: 213,462 tokens > 200,000 maximum"))
    }

    @Test(arguments: [
        "429 rate limit: too many tokens per minute",
        "ThrottlingException: Too many requests, prompt too long to queue",
        "500 internal server error",
        "connection refused",
    ])
    func andereFehlerBleibenUnveraendert(_ message: String) {
        #expect(ModelFailure(message) == .other(message))
        #expect(ModelFailure(message).title == message)
    }

    @Test func ohneTextDerAlteHinweis() {
        #expect(ModelFailure(nil).title == "Das Modell ist fehlgeschlagen.")
        #expect(ModelFailure(" \n").title == "Das Modell ist fehlgeschlagen.")
    }

    @Test func ueberlangeZahlSprengtNichts() {
        // Int(...) liefert nil statt abzustürzen; dann eben ohne Zahlen.
        let text = "context_length_exceeded: 99999999999999999999999 tokens > 1 maximum"
        #expect(ModelFailure(text) == .contextOverflow(tokens: nil, limit: nil, raw: text))
    }
}
