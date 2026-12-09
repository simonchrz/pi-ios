import Testing
@testable import PiKit

@Suite struct ChatFollowTests {
    @Test func untenMitSpielraumOhneInsets() {
        #expect(ChatFollow.isAtBottom(visibleMaxY: 952, contentHeight: 1000))
        #expect(!ChatFollow.isAtBottom(visibleMaxY: 951, contentHeight: 1000))
    }

    @Test func wachsenderInhaltZiehtNachSolangeManFolgt() {
        let f = ChatFollow()
        #expect(f.contentResized() == .toEndAnimated)
    }

    @Test func eigenesHochscrollenBeendetDasFolgen() {
        var f = ChatFollow()
        f.phaseChanged(to: .user)
        f.bottomChanged(false)
        f.phaseChanged(to: .idle)
        #expect(!f.following)
        #expect(f.contentResized() == .stay)
    }

    @Test func zurückNachUntenFolgtWieder() {
        var f = ChatFollow()
        f.phaseChanged(to: .user)
        f.bottomChanged(false)
        f.bottomChanged(true)
        f.phaseChanged(to: .idle)
        #expect(f.following)
    }

    @Test func wachsenderInhaltAlleinBeendetDasFolgenNicht() {
        var f = ChatFollow()
        f.bottomChanged(false)
        #expect(f.following)
        #expect(f.contentResized() == .toEndAnimated)
    }

    @Test func programmatischesScrollenKurzVorDemEndeBeendetDasFolgenNicht() {
        var f = ChatFollow()
        f.phaseChanged(to: .animating)
        f.bottomChanged(false)
        f.phaseChanged(to: .idle)
        #expect(f.following)
    }

    @Test func währendSimonScrolltZiehtNichtsNach() {
        var f = ChatFollow()
        f.phaseChanged(to: .user)
        #expect(f.contentResized() == .stay)
    }

    @Test func beimÖffnenImmerAnsEnde() {
        var f = ChatFollow()
        f.phaseChanged(to: .user)
        f.bottomChanged(false)
        f.phaseChanged(to: .idle)
        let s1 = f.itemCountChanged(to: 5)
        #expect(s1 == .toEnd)
        #expect(f.following)
        let s2 = f.loadingChanged(loading: true)
        #expect(s2 == .stay)
        let s3 = f.loadingChanged(loading: false)
        #expect(s3 == .toEnd)
        #expect(!f.initialLoad)
    }

    @Test func nachDemLadenNurMitFolgen() {
        var f = ChatFollow()
        _ = f.loadingChanged(loading: false)
        f.phaseChanged(to: .user)
        f.bottomChanged(false)
        f.phaseChanged(to: .idle)
        let s4 = f.itemCountChanged(to: 6)
        #expect(s4 == .stay)
        let s5 = f.loadingChanged(loading: false)
        #expect(s5 == .stay)
        let s6 = f.itemCountChanged(to: 0)
        #expect(s6 == .stay)
    }

    @Test func eigenerPromptHoltAnsEnde() {
        var f = ChatFollow()
        _ = f.loadingChanged(loading: false)
        f.jumped()
        let s7 = f.lastItemChanged(isUser: false)
        #expect(s7 == .stay)
        #expect(!f.following)
        let s8 = f.lastItemChanged(isUser: true)
        #expect(s8 == .toEndAnimated)
        #expect(f.following)
    }

    @Test func sprungUndZumEndeKnopf() {
        var f = ChatFollow()
        f.jumped()
        #expect(f.contentResized() == .stay)
        let s9 = f.jumpToEnd()
        #expect(s9 == .toEndAnimated)
        #expect(f.contentResized() == .toEndAnimated)
    }

    /// Klappen Zeilen in eine Tool-Gruppe, schrumpft der Verlauf: sofort ans
    /// Ende, sonst steht unten kurz eine Lücke, die erst animiert zugeht.
    @Test func schrumpfenderInhaltSpringtSofortAnsEnde() {
        var f = ChatFollow()
        #expect(f.contentResized(shrank: true) == .toEnd)
        #expect(f.contentResized(shrank: false) == .toEndAnimated)
        f.jumped()
        #expect(f.contentResized(shrank: true) == .stay)
        _ = f.jumpToEnd()
        f.phaseChanged(to: .user)
        #expect(f.contentResized(shrank: true) == .stay)
    }

    /// Schrumpft der Verlauf unter die Ansicht, während man oben liest
    /// (etwa ein aufgeklappter Gedanke rutscht in die Gruppe), stünde nur
    /// leere Fläche da: zurück ans Ende, auch ohne Folgen.
    @Test func hinterDemEndeImmerZurück() {
        var f = ChatFollow()
        f.jumped()
        #expect(f.contentResized(shrank: true, pastEnd: true) == .toEnd)
        #expect(!f.following)
        f.phaseChanged(to: .user)
        #expect(f.contentResized(shrank: true, pastEnd: true) == .stay)
    }

    @Test func hinterDemEnde() {
        #expect(ChatFollow.isPastEnd(visibleMaxY: 1200, visibleHeight: 700, contentHeight: 1000))
        #expect(!ChatFollow.isPastEnd(visibleMaxY: 1001, visibleHeight: 700, contentHeight: 1000))
        // Kurzer Verlauf füllt den Bildschirm nicht: keine Lücke.
        #expect(!ChatFollow.isPastEnd(visibleMaxY: 700, visibleHeight: 700, contentHeight: 300))
    }
}
