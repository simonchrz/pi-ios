import Foundation
import PiProto
import Testing
@testable import PiKit

@Suite struct ActivityPolicyTests {
    func info(_ instance: String, working: Bool) -> SessionInfo {
        var r = Pirc_V1alpha1_SessionRef()
        r.hostKey = Data(repeating: 1, count: 32)
        r.instanceID = instance
        var e = Pirc_V1alpha1_SessionEntry()
        e.session = r
        var a = Pirc_V1alpha1_SessionAnnouncement()
        a.working = working
        return SessionInfo(entry: e, announcement: a)
    }

    @Test("Wer arbeitet und noch keine Activity hat, bekommt eine")
    func startsWorking() {
        let a = info("a", working: true)
        let b = info("b", working: false)
        let plan = ActivityPolicy.plan(infos: [a, b], active: [])
        #expect(plan.start == [a.id])
        #expect(plan.end.isEmpty)
    }

    @Test("Eine laufende Activity bleibt, solange die Session da ist")
    func keepsActive() {
        let a = info("a", working: false)
        // pi hört auf zu arbeiten: die Activity zeigt weiter den letzten
        // Stand — finished/failed/question kommt per Push vom Host.
        let idle = ActivityPolicy.plan(infos: [a], active: [a.id])
        #expect(idle == ActivityPlan())
        // Sie arbeitet weiter: einfach laufen lassen.
        let working = info("a", working: true)
        #expect(ActivityPolicy.plan(infos: [working], active: [a.id]) == ActivityPlan())
    }

    @Test("Ist die Session nicht mehr da, endet die Activity")
    func endsGone() {
        let gone = info("a", working: true)
        let b = info("b", working: true)
        let plan = ActivityPolicy.plan(infos: [b], active: [gone.id, b.id])
        #expect(plan.end == [gone.id])
        #expect(plan.start.isEmpty)
    }

    @Test("Gemischt: eine startet, eine endet, Ruhe bleibt Ruhe")
    func mixed() {
        let a = info("a", working: true)
        let b = info("b", working: true)
        let c = info("c", working: true)
        let z = info("z", working: false)
        let plan = ActivityPolicy.plan(infos: [b, c, z], active: [a.id, b.id, z.id])
        #expect(plan.start == [c.id])
        #expect(plan.end == [a.id])
    }

    @Test("Ohne Sessions und ohne Activity ist Ruhe")
    func empty() {
        #expect(ActivityPolicy.plan(infos: [], active: []) == ActivityPlan())
    }

    @Test("Weggewischt: im selben Turn keine neue, im nächsten wieder")
    func dismissedWaitsForNextTurn() {
        let working = info("a", working: true)
        let plan = ActivityPolicy.plan(infos: [working], active: [], dismissed: [working.id])
        #expect(plan.start.isEmpty)
        // Solange sie arbeitet, bleibt sie weggewischt.
        #expect(ActivityPolicy.stillDismissed([working.id], infos: [working]) == [working.id])
        // Turn vorbei: frei für den nächsten.
        let idle = info("a", working: false)
        #expect(ActivityPolicy.stillDismissed([working.id], infos: [idle]).isEmpty)
        // Session weg: ebenso.
        #expect(ActivityPolicy.stillDismissed([working.id], infos: []).isEmpty)
    }

    @Test("Live Activity aus: keine neue, alle laufenden endet")
    func disabledEndsAll() {
        let a = info("a", working: true)
        let b = info("b", working: true)
        // `a` hat eine Activity, `b` arbeitet. Aus → `a` endet, `b` startet nicht.
        let plan = ActivityPolicy.plan(infos: [a, b], active: [a.id], enabled: false)
        #expect(plan.start.isEmpty)
        #expect(plan.end == [a.id])
        // Selbst eine frische arbeitende Session startet nicht.
        #expect(ActivityPolicy.plan(infos: [b], active: [], enabled: false).start.isEmpty)
    }
}
