import PiKit
import SwiftUI
import Testing
@testable import pi

/// Der Fragebogen im Verlauf läuft wirklich durch SwiftUI: wartend,
/// beantwortet, abgebrochen, fehlgeschlagen und als normaler Eintrag.
@MainActor
@Suite struct QuestionnaireRenderTests {
    static let args = """
    {"questions":[{"id":"variante","label":"Variante","prompt":"Welche Variante?","options":[
      {"label":"oQ6e-mtp (45,4 GB)","value":"oq6e"},{"label":"oQ5e-mtp","value":"oq5e","description":"kleiner"}]},
      {"id":"wann","prompt":"Wann?","options":[]}]}
    """

    nonisolated static let outcomes: [String?] = [
        nil,
        "Variante: user selected: 2. oQ5e-mtp\nQ2: user wrote: morgen",
        "User cancelled the questionnaire",
        "unbekanntes Format",
    ]

    @Test(arguments: outcomes)
    func rendert(_ text: String?) throws {
        let call = try #require(QuestionnaireCall(tool: "questionnaire", arguments: Self.args))
        let outcome = text.map { ToolOutcome(text: $0, isError: false, durationMs: 1200) }
        let size = MarkdownRenderTests.render(QuestionnaireToolView(call: call, outcome: outcome, start: .now))
        // Offen nur Kopf und Hinweis (die Fragen stehen in der QuestionCard).
        #expect(size.height > (text == nil ? 30 : 60))
        #expect(size.width <= MarkdownRenderTests.width + 0.5)
    }

    @Test func dauer() {
        #expect(ToolView.took(1234) == "1.2s")
        #expect(ToolView.took(42_000) == "42s")
        #expect(ToolView.took(3_242_000) == "54m 2s")
        #expect(ToolView.took(3_780_000) == "1h 3m")
    }

    @Test func fehlerRendert() throws {
        let call = try #require(QuestionnaireCall(tool: "questionnaire", arguments: Self.args))
        let size = MarkdownRenderTests.render(QuestionnaireToolView(
            call: call, outcome: ToolOutcome(text: "Error: UI not available", isError: true), start: .now))
        #expect(size.height > 60)
    }

    @Test func alsChatEintrag() {
        let item = ChatItem(id: "q", content: .tool(name: "questionnaire", arguments: Self.args, progress: nil, outcome: nil))
        #expect(MarkdownRenderTests.render(ChatItemView(item: item)).height > 30)
    }
}
