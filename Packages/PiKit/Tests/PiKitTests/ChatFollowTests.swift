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
        #expect(f.itemCountChanged(to: 5) == .toEnd)
        #expect(f.following)
        #expect(f.loadingChanged(loading: true) == .stay)
        #expect(f.loadingChanged(loading: false) == .toEnd)
        #expect(!f.initialLoad)
    }

    @Test func nachDemLadenNurMitFolgen() {
        var f = ChatFollow()
        _ = f.loadingChanged(loading: false)
        f.phaseChanged(to: .user)
        f.bottomChanged(false)
        f.phaseChanged(to: .idle)
        #expect(f.itemCountChanged(to: 6) == .stay)
        #expect(f.loadingChanged(loading: false) == .stay)
        #expect(f.itemCountChanged(to: 0) == .stay)
    }

    @Test func eigenerPromptHoltAnsEnde() {
        var f = ChatFollow()
        _ = f.loadingChanged(loading: false)
        f.jumped()
        #expect(f.lastItemChanged(isUser: false) == .stay)
        #expect(!f.following)
        #expect(f.lastItemChanged(isUser: true) == .toEndAnimated)
        #expect(f.following)
    }

    @Test func sprungUndZumEndeKnopf() {
        var f = ChatFollow()
        f.jumped()
        #expect(f.contentResized() == .stay)
        #expect(f.jumpToEnd() == .toEndAnimated)
        #expect(f.contentResized() == .toEndAnimated)
    }
}
