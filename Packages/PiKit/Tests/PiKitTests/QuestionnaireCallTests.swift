import Foundation
import Testing
@testable import PiKit

@Suite struct QuestionnaireCallTests {
    /// Argumente wie im Screenshot vom 09.12. (pis questionnaire).
    static let piArgs = """
    {"questions":[{"id":"variante","label":"Variante","prompt":"Welche Variante?","options":[
      {"label":"oQ6e-mtp (45,4 GB)","value":"oq6e"},{"label":"oQ5e-mtp (39,0 GB)","value":"oq5e","description":"kleiner"}]},
      {"id":"wann","prompt":"Wann?","options":[{"label":"Jetzt","value":"now"}]}]}
    """

    @Test func liestPisQuestionnaire() throws {
        let call = try #require(QuestionnaireCall(tool: "questionnaire", arguments: Self.piArgs))
        #expect(call.questions.count == 2)
        #expect(call.questions[0].title == "Variante")
        #expect(call.questions[0].prompt == "Welche Variante?")
        #expect(call.questions[0].options.map(\.label) == ["oQ6e-mtp (45,4 GB)", "oQ5e-mtp (39,0 GB)"])
        #expect(call.questions[0].options[1].detail == "kleiner")
        #expect(call.questions[1].title == "F2")
        #expect(!call.questions[0].multiSelect)
    }

    @Test func liestAskUserQuestion() throws {
        let args = #"{"questions":[{"header":"Scope","question":"Was?","multiSelect":true,"options":[{"label":"A","description":"a"},{"label":"B","description":""}]}]}"#
        let call = try #require(QuestionnaireCall(tool: "ask_user_question", arguments: args))
        #expect(call.questions[0].title == "Scope")
        #expect(call.questions[0].prompt == "Was?")
        #expect(call.questions[0].multiSelect)
        #expect(call.questions[0].options.map(\.detail) == ["a", ""])
    }

    @Test func andereToolsUndKaputteArgumenteNicht() {
        #expect(QuestionnaireCall(tool: "bash", arguments: Self.piArgs) == nil)
        #expect(QuestionnaireCall(tool: "questionnaire", arguments: "{") == nil)
        #expect(QuestionnaireCall(tool: "questionnaire", arguments: #"{"questions":[]}"#) == nil)
        // Noch unvollständig gestreamte Argumente: gewöhnliche Tool-Zeile.
        #expect(QuestionnaireCall(tool: "questionnaire", arguments: "") == nil)
    }

    @Test func antwortenAusDemErgebnis() throws {
        let call = try #require(QuestionnaireCall(tool: "questionnaire", arguments: Self.piArgs))
        let result = "Variante: user selected: 2. oQ5e-mtp (39,0 GB)\nQ2: user wrote: morgen früh"
        #expect(call.answers(in: result) == [.options([1]), .text("morgen früh")])
        #expect(call.answers(in: "Variante: user selected: 9. gibt es nicht") == [nil, nil])
        #expect(call.answers(in: "irgendwas") == [nil, nil])
    }

    @Test func abbruch() {
        #expect(QuestionnaireCall.isCancelled("User cancelled the questionnaire"))
        #expect(!QuestionnaireCall.isCancelled("Variante: user wrote: User cancelled the questionnaire"))
    }
}
