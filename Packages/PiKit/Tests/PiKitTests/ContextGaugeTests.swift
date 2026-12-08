import Testing
@testable import PiKit

@Suite struct ContextGaugeTests {
    @Test func stufenAnDenSchwellen() {
        #expect(ContextLevel(use: 0) == .normal)
        #expect(ContextLevel(use: 0.79) == .normal)
        #expect(ContextLevel(use: 0.8) == .high)
        #expect(ContextLevel(use: 0.949) == .high)
        #expect(ContextLevel(use: 0.95) == .critical)
        #expect(ContextLevel(use: 1) == .critical)
    }

    @Test func hinweisErstAbHoherStufe() {
        let hint = ContextHint()
        #expect(!hint.shows(use: nil, compacting: false, canCompact: true))
        #expect(!hint.shows(use: 0.5, compacting: false, canCompact: true))
        #expect(hint.shows(use: 0.8, compacting: false, canCompact: true))
    }

    @Test func keinHinweisBeimKompaktierenOderOhneKompaktieren() {
        let hint = ContextHint()
        #expect(!hint.shows(use: 0.9, compacting: true, canCompact: true))
        #expect(!hint.shows(use: 0.9, compacting: false, canCompact: false))
    }

    @Test func spaeterBlendetAusBisDerKontextWeiterWaechst() {
        var hint = ContextHint()
        hint.dismiss(at: 0.82)
        #expect(!hint.shows(use: 0.82, compacting: false, canCompact: true))
        #expect(!hint.shows(use: 0.86, compacting: false, canCompact: true))
        #expect(hint.shows(use: 0.88, compacting: false, canCompact: true))
    }

    @Test func naechsteStufeZeigtDenHinweisWieder() {
        var hint = ContextHint()
        hint.dismiss(at: 0.93)
        #expect(!hint.shows(use: 0.94, compacting: false, canCompact: true))
        #expect(hint.shows(use: 0.95, compacting: false, canCompact: true))
    }

    @Test func unterDerSchwelleZaehltDasNaechsteErreichenNeu() {
        var hint = ContextHint()
        hint.dismiss(at: 0.9)
        hint.update(use: 0.92)
        #expect(hint.dismissedAt == 0.9)
        hint.update(use: 0.3)
        #expect(hint.dismissedAt == nil)
        #expect(hint.shows(use: 0.81, compacting: false, canCompact: true))
    }

    @Test func unbekannterFuellstandLaesstSpaeterStehen() {
        var hint = ContextHint()
        hint.dismiss(at: 0.9)
        hint.update(use: nil)
        #expect(hint.dismissedAt == 0.9)
    }
}
