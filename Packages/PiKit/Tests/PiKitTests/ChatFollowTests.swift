import Testing
@testable import PiKit

@Suite struct ChatFollowTests {
    @Test func untenMitSpielraumOhneInsets() {
        #expect(ChatFollow.isAtBottom(visibleMaxY: 952, contentHeight: 1000))
        #expect(!ChatFollow.isAtBottom(visibleMaxY: 951, contentHeight: 1000))
    }

    /// Solange man folgt, hält der Anker das Ende; eine Größenänderung
    /// allein scrollt nie (das schaukelte sich mit der LazyVStack auf).
    @Test func folgenHältDasEndeÜberDenAnker() {
        var f = ChatFollow()
        #expect(f.anchorsEnd)
        #expect(f.contentResized(pastEnd: false) == .stay)
    }

    @Test func eigenesHochscrollenBeendetDasFolgen() {
        var f = ChatFollow()
        f.phaseChanged(to: .user)
        f.bottomChanged(false)
        f.phaseChanged(to: .idle)
        #expect(!f.following)
        #expect(!f.anchorsEnd)
        #expect(f.contentResized(pastEnd: false) == .stay)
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
        #expect(f.anchorsEnd)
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
        #expect(f.contentResized(pastEnd: true) == .stay)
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

    /// Wiederöffnen mit schon geladenem Verlauf: Das ScrollView steht von
    /// selbst am Ende, ein `scrollTo` im ersten Frame ließ es davor stehen.
    @Test func wiederOeffnenOhneScrollTo() {
        var f = ChatFollow()
        f.appeared(loading: false)
        #expect(!f.initialLoad)
        #expect(f.following)
        // Neue Einträge reißen weiter mit, solange man folgt.
        #expect(f.itemCountChanged(to: 7) == .toEnd)
        // Erscheint der Chat, während der Verlauf lädt, holt das Ende
        // der Ladeschluss.
        var g = ChatFollow()
        g.appeared(loading: true)
        #expect(g.initialLoad)
        #expect(g.loadingChanged(loading: false) == .toEnd)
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
        #expect(!f.anchorsEnd)
        let s9 = f.jumpToEnd()
        #expect(s9 == .toEndAnimated)
        #expect(f.anchorsEnd)
    }

    /// Schrumpft der Verlauf unter die Ansicht, während man oben liest
    /// (etwa ein aufgeklappter Gedanke rutscht in die Gruppe), stünde nur
    /// leere Fläche da: zurück ans Ende, auch ohne Folgen.
    @Test func hinterDemEndeImmerZurück() {
        var f = ChatFollow()
        f.jumped()
        #expect(f.contentResized(pastEnd: true) == .toEnd)
        #expect(!f.following)
        f.phaseChanged(to: .user)
        #expect(f.contentResized(pastEnd: true) == .stay)
    }

    /// Gemessen im Simulator: 874 hoch, Insets 62 oben (Navigationsleiste)
    /// und 144 unten (Eingabefeld). Das normale Ende liegt bei
    /// 85607 + 144 − 874 = 84877.
    @Test func hinterDemEnde() {
        func past(_ y: Double, content: Double = 85607) -> Bool {
            ChatFollow.isPastEnd(offsetY: y, contentHeight: content, visibleHeight: 874, insetTop: 62, insetBottom: 144)
        }
        #expect(!past(84877))
        #expect(!past(84878))
        #expect(past(84879))
        #expect(past(102328, content: 102596 - 2000))
        // Kurzer Verlauf füllt den Bildschirm nicht: oben ist auch das Ende.
        #expect(!past(-62, content: 300))
        #expect(past(200, content: 300))
    }

    /// Simons Ablauf: Er liest weiter oben, der Verlauf schrumpft, während
    /// er noch zieht oder der Schwung ausläuft. Dann darf nichts springen;
    /// kommt das Scrollen zur Ruhe und die Ansicht steht noch hinter dem
    /// Ende, geht es zurück. Bisher prüfte das nur die nächste
    /// Höhenänderung, und die kam nicht mehr: Der Verlauf blieb weiß.
    @Test func schrumpftWährendManScrolltZurückBeiRuhe() {
        var f = ChatFollow()
        f.phaseChanged(to: .user)
        f.bottomChanged(false)
        #expect(f.contentResized(pastEnd: true) == .stay)
        #expect(f.phaseChanged(to: .idle) == .toEnd)
    }

    /// Steht die Ansicht erst nach der Höhenänderung hinter dem Ende (nur
    /// der Versatz ändert sich, etwa am Ende einer Animation), holt der
    /// Wechsel von `pastEnd` den Rücksprung nach.
    @Test func hinterDemEndeOhneHöhenänderung() {
        var f = ChatFollow()
        f.jumped()
        #expect(f.contentResized(pastEnd: false) == .stay)
        #expect(f.pastEndChanged(true) == .toEnd)
        #expect(f.pastEndChanged(false) == .stay)
        f.phaseChanged(to: .user)
        #expect(f.pastEndChanged(true) == .stay)
    }

    /// Vor dem Ende scrollt keine dieser Meldungen: sonst käme die
    /// Rückkopplung mit der LazyVStack zurück.
    @Test func vorDemEndeScrolltNichts() {
        var f = ChatFollow()
        #expect(f.contentResized(pastEnd: false) == .stay)
        #expect(f.pastEndChanged(false) == .stay)
        #expect(f.phaseChanged(to: .animating) == .stay)
        #expect(f.phaseChanged(to: .idle) == .stay)
        f.jumped()
        #expect(f.phaseChanged(to: .idle) == .stay)
    }

    /// Auf dem iPhone gemessen (10.12. 17:15): 289 Einträge, keine Zeile
    /// gebaut, 14 s weiß. Nur dann greift der Wächter, und er fasst lange
    /// genug nach, bis die Schätzung sich beruhigt.
    @Test func weißNurOhneGebauteZeile() {
        #expect(ChatFollow.isBlank(builtRows: 0, itemCount: 289))
        #expect(!ChatFollow.isBlank(builtRows: 1, itemCount: 289))
        #expect(!ChatFollow.isBlank(builtRows: 0, itemCount: 0))
        #expect(ChatFollow.isBlank(builtRows: -1, itemCount: 3))
        #expect(ChatFollow.blankRetries * ChatFollow.blankRetryMs >= 2000)
    }

    /// Weiß um 18:19 (Einträge im Hintergrund): 20 Sprünge, keine Zeile.
    /// Ab dem dritten Versuch baut jeder dritte die LazyVStack neu.
    @Test func neubauBeiWeiß() {
        let rebuilds = (1...ChatFollow.blankRetries).filter(ChatFollow.rebuildsOnBlank(attempt:))
        #expect(rebuilds.first == 3)
        #expect(!ChatFollow.rebuildsOnBlank(attempt: 1))
        #expect(!ChatFollow.rebuildsOnBlank(attempt: 2))
        #expect(rebuilds.count >= 5)
        #expect(zip(rebuilds, rebuilds.dropFirst()).allSatisfy { $1 - $0 == 3 })
    }
}
