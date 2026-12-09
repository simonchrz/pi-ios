import Foundation
import PiProto
import SwiftProtobuf
import Testing
@testable import PiKit

// Die reinen Logikteile aus SessionActions.swift: Stats-Summen und
// Titelauswahl, ohne den Netzpfad.

private func stats(
    input: UInt64 = 10, output: UInt64 = 20, cacheRead: UInt64 = 30, cacheWrite: UInt64 = 40,
    cost: Double = 0.05, contextTokens: UInt64? = nil, contextWindow: UInt64 = 0
) -> Pirc_V1alpha1_Stats {
    var s = Pirc_V1alpha1_Stats()
    var usage = Pirc_V1alpha1_Usage()
    usage.inputTokens = input
    usage.outputTokens = output
    usage.cacheReadTokens = cacheRead
    usage.cacheWriteTokens = cacheWrite
    usage.cost = cost
    s.total = usage
    if let contextTokens { s.contextTokens = contextTokens }
    s.contextWindow = contextWindow
    return s
}

@Suite struct SessionStatsLogicTests {
    @Test func sumTokensOverAllKinds() {
        let s = SessionStats(stats())
        #expect(s.totalTokens == 100)
        #expect(s.inputTokens == 10)
        #expect(s.cost == 0.05)
    }

    @Test func contextUseIsNilWhenPiDoesNotKnowIt() {
        let s = SessionStats(stats(contextTokens: nil, contextWindow: 1000))
        #expect(s.contextUse == nil)
    }

    @Test func contextUseIsNilWithoutAWindow() {
        let s = SessionStats(stats(contextTokens: 100, contextWindow: 0))
        #expect(s.contextUse == nil)
    }

    @Test func contextUseReportsTheRatio() {
        let s = SessionStats(stats(contextTokens: 250, contextWindow: 1000))
        #expect(s.contextUse == 0.25)
    }

    @Test func contextUseNeverExceedsOne() {
        let s = SessionStats(stats(contextTokens: 5000, contextWindow: 1000))
        #expect(s.contextUse == 1)
    }
}

private func pastSession(
    path: String = "/s/a.json", name: String = "", firstPrompt: String = "",
    messageCount: UInt32 = 7, withDates: Bool = false
) -> Pirc_V1alpha1_PastSession {
    var p = Pirc_V1alpha1_PastSession()
    p.path = path
    p.sessionID = "sid"
    p.cwd = "/cwd"
    p.name = name
    p.firstPrompt = firstPrompt
    p.messageCount = messageCount
    if withDates {
        p.createdAt = Google_Protobuf_Timestamp(date: .now)
        p.modifiedAt = Google_Protobuf_Timestamp(date: .now)
    }
    return p
}

@Suite struct PastSessionInfoTests {
    @Test func idIsThePath() {
        #expect(PastSessionInfo(pastSession()).id == "/s/a.json")
    }

    @Test func titlePrefersNameOverPrompt() {
        #expect(PastSessionInfo(pastSession(name: "N", firstPrompt: "F")).title == "N")
    }

    @Test func titleFallsBackToTheFirstPrompt() {
        #expect(PastSessionInfo(pastSession(firstPrompt: "F")).title == "F")
    }

    @Test func titleWithoutAnything() {
        #expect(PastSessionInfo(pastSession()).title == "Ohne Nachrichten")
    }

    @Test func datesAreNilWhenAbsent() {
        let plain = PastSessionInfo(pastSession())
        #expect(plain.createdAt == nil)
        #expect(plain.modifiedAt == nil)
        #expect(plain.messageCount == 7)
        let dated = PastSessionInfo(pastSession(withDates: true))
        #expect(dated.createdAt != nil)
        #expect(dated.modifiedAt != nil)
    }
}

private func branch(leafID: String = "leaf", current: Bool = true) -> Pirc_V1alpha1_Branch {
    var b = Pirc_V1alpha1_Branch()
    b.leafID = leafID
    b.current = current
    b.prompt = "P"
    b.last = "L"
    b.messageCount = 3
    return b
}

@Suite struct BranchInfoTests {
    @Test func idIsTheLeafOrCurrent() {
        #expect(BranchInfo(branch(leafID: "leaf")).id == "leaf")
        #expect(BranchInfo(branch(leafID: "")).id == "current")
        #expect(BranchInfo(branch()).modifiedAt == nil)
    }
}

@Suite struct PiErrorTests {
    @Test func aMessageWinsOverTheCode() {
        let e = PiError(code: .busy, message: "Eigenes Detail.")
        #expect(e.errorDescription == "Eigenes Detail.")
    }

    @Test func emptyMessageFallsBackPerCode() {
        #expect(PiError(code: .busy, message: "").errorDescription == "pi ist gerade beschäftigt.")
        #expect(PiError(code: .timeout, message: "").errorDescription == "Keine Antwort von pi.")
        #expect(PiError(code: .sessionGone, message: "").errorDescription == "Die Session gibt es nicht mehr.")
        #expect(PiError(code: .sessionNotFound, message: "").errorDescription == "Die Session gibt es nicht mehr.")
    }

    @Test func unknownCodeFallsBackToTheRawValue() {
        let e = PiError(code: .internal, message: "")
        #expect(e.errorDescription == "Fehler \(e.code.rawValue)")
    }

    @Test func notConnectedSaysSo() {
        #expect(PiError.notConnected().message == "Keine Verbindung zum Relay.")
    }
}

@Suite struct PromptSizeTests {
    @Test func mbFormatsOneDecimal() {
        let text = PromptSizeError.mb(1_572_864)
        let expected = (1.5).formatted(.number.precision(.fractionLength(1))) + " MB"
        #expect(text == expected)
    }

    @Test func textTooLargeMentionsBothSizesAndTheFileHint() {
        let description = try! #require(
            PromptSizeError.textTooLarge(bytes: 2_097_152, limit: 1_048_576).errorDescription)
        #expect(description.contains("Datei anhängen"))
        #expect(description.contains(PromptSizeError.mb(2_097_152)))
        #expect(description.contains(PromptSizeError.mb(1_048_576)))
    }
}