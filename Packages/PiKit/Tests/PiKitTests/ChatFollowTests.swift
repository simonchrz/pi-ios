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
        #expect(f.appeared(loading: false) == nil)
        #expect(!f.initialLoad)
        #expect(f.following)
        // Neue Einträge reißen weiter mit, solange man folgt.
        #expect(f.itemCountChanged(to: 7) == .toEnd)
        // Erscheint der Chat, während der Verlauf lädt, holt das Ende
        // der Ladeschluss.
        var g = ChatFollow()
        #expect(g.appeared(loading: true) == nil)
        #expect(g.initialLoad)
        #expect(g.loadingChanged(loading: false) == .toEnd)
    }

    /// Mitten im Verlauf verlassen: Beim Zurückkehren dort, und weder neue
    /// Einträge noch der Ladeschluss ziehen ans Ende.
    @Test func lesestelleBleibt() {
        let spot = ReadingSpot(rowID: "e7", offset: 12)
        var f = ChatFollow()
        #expect(f.appeared(loading: true, resume: spot) == spot)
        #expect(!f.following)
        #expect(f.itemCountChanged(to: 40) == .stay)
        #expect(f.loadingChanged(loading: false) == .stay)
        #expect(f.lastItemChanged(isUser: false) == .stay)
        // Der eigene Prompt holt weiter ans Ende.
        #expect(f.lastItemChanged(isUser: true) == .toEndAnimated)
    }

    /// Gemerkt wird nur, wer nicht am Ende folgte.
    @Test func verlassenMerktNurAbseitsVomEnde() {
        let spot = ReadingSpot(rowID: "e3", offset: 0)
        var f = ChatFollow()
        #expect(f.leaving(at: spot) == nil)
        f.bottomChanged(false)
        #expect(f.leaving(at: spot) == spot)
        f.bottomChanged(true)
        f.jumped()
        #expect(f.leaving(at: spot) == spot)
    }

    @Test func lesestelleSchrittweise() {
        let order = ["a", "b", "c", "d", "e", "f"]
        func step(_ row: String, _ offset: Double = 0, top: Double, topRow: String?,
                  span: ReadingSpot.Span? = nil, height: Double = 500) -> ReadingSpot.Step {
            ReadingSpot(rowID: row, offset: offset).nextStep(visibleTop: top, viewHeight: height,
                                                              topRow: topRow, span: span, order: order)
        }
        let d = ReadingSpot.Span(minY: 1000, maxY: 1088)
        // Steht oben: genau hin; schon da: angekommen.
        #expect(step("d", 5, top: 1050, topRow: "d", span: d) == .scroll(to: 1005))
        #expect(step("d", 5, top: 1005.5, topRow: "d", span: d) == .arrived)
        // Im Bild, aber nicht oben: genau hin, höchstens einen Schritt.
        #expect(step("d", top: 700, topRow: "b", span: d) == .scroll(to: 1000))
        #expect(step("d", top: 300, topRow: "a", span: d, height: 800) == .scroll(to: 940))
        // Nicht im Bild: einen Schritt in ihre Richtung, nie über den Anfang.
        #expect(step("b", top: 1000, topRow: "d") == .scroll(to: 600))
        #expect(step("b", top: 300, topRow: "d") == .scroll(to: 0))
        #expect(step("a", top: 0, topRow: "b") == .arrived)
        #expect(step("f", top: 1000, topRow: "d") == .scroll(to: 1400))
        // Eine alte Lage außerhalb des Bilds zählt nicht.
        #expect(step("f", top: 1000, topRow: "d", span: .init(minY: 3000, maxY: 3100)) == .scroll(to: 1400))
        // Noch keine Zeile gemeldet (Push-Übergang): vom Ende aus.
        #expect(step("b", top: 1000, topRow: nil) == .scroll(to: 600))
        // Unbekannte oberste Zeile oder keine Höhe: warten; Zeile weg: aufgeben.
        #expect(step("a", top: 0, topRow: "y") == .wait)
        #expect(step("a", top: 0, topRow: "b", height: 0) == .wait)
        #expect(step("x", top: 0, topRow: "b") == .gone)
    }

    @Test func weiteSchritte() {
        let order = ["a", "b", "c", "d", "e", "f"]
        var stride = ReadingSpot.Stride()
        #expect(stride.length == nil)
        stride.stepped(from: 5000, to: 4600, viewHeight: 500)
        #expect(stride.length == 2000)
        // Weit weg: der lange Schritt.
        #expect(ReadingSpot(rowID: "a", offset: 0).nextStep(visibleTop: 4600, viewHeight: 500, topRow: "e", span: nil,
                                                             order: order, stride: stride.length) == .scroll(to: 2600))
        stride.stepped(from: 4600, to: 2600, viewHeight: 500)
        #expect(stride.length == 2000)
        // Übersprungen, Richtung kehrt um: halb so weit, nie unter 400.
        stride.stepped(from: 2600, to: 3600, viewHeight: 500)
        #expect(stride.length == 1000)
        stride.stepped(from: 3600, to: 3000, viewHeight: 500)
        stride.stepped(from: 3000, to: 3500, viewHeight: 500)
        stride.stepped(from: 3500, to: 3100, viewHeight: 500)
        #expect(stride.length == 400)
        // Im Bild: höchstens 80 % der Höhe, egal wie lang der Schritt war.
        #expect(ReadingSpot(rowID: "d", offset: 50).nextStep(visibleTop: 700, viewHeight: 500, topRow: "a",
                                                              span: .init(minY: 1000, maxY: 1088), order: order,
                                                              stride: 2000) == .scroll(to: 1050))
    }

    @Test func obersteZeile() {
        let spans: [String: ReadingSpot.Span] = [
            "a": .init(minY: 12, maxY: 100), "b": .init(minY: 112, maxY: 400), "c": .init(minY: 412, maxY: 500),
        ]
        #expect(ReadingSpot.at(visibleTop: 150, spans: spans) == ReadingSpot(rowID: "b", offset: 38))
        #expect(ReadingSpot.at(visibleTop: 112, spans: spans) == ReadingSpot(rowID: "b", offset: 0))
        // Im Abstand zwischen zwei Zeilen: die obere, knapp ausgeblendet.
        #expect(ReadingSpot.at(visibleTop: 405, spans: spans) == ReadingSpot(rowID: "b", offset: 293))
        #expect(ReadingSpot.at(visibleTop: 0, spans: spans) == ReadingSpot(rowID: "a", offset: -12))
        #expect(ReadingSpot.at(visibleTop: 0, spans: [:]) == nil)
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
        // Zählung 0, aber Zeilen im Bild gemessen (Wiederöffnen): nicht weiß.
        #expect(!ChatFollow.isBlank(builtRows: 0, itemCount: 289, rowInView: true))
        #expect(ChatFollow.isBlank(builtRows: 0, itemCount: 289, rowInView: false))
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
