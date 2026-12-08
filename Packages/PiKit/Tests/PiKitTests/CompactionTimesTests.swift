import Foundation
import Testing
@testable import PiKit

@Suite struct CompactionEstimateTests {
    @Test func ohneKontextgrößeKeineSchätzung() {
        let e = CompactionEstimate()
        #expect(e.expectedDuration(tokens: nil, model: "a/b") == nil)
        #expect(e.expectedDuration(tokens: 0, model: "a/b") == nil)
    }

    @Test func startwertVorDerErstenMessung() {
        let e = CompactionEstimate()
        let expected = CompactionEstimate.baseSeconds + CompactionEstimate.defaultSecondsPerKTokens * 100
        #expect(e.expectedDuration(tokens: 100_000, model: "a/b") == expected)
    }

    @Test func ersteMessungÜbernimmtDieRateDannGleitenderMittelwert() {
        var e = CompactionEstimate()
        // 100k Tokens in 8 s + 100 s: 1 s pro 1000 Tokens.
        e.learn(tokens: 100_000, model: "a/b", duration: CompactionEstimate.baseSeconds + 100)
        #expect(e.rates["a/b"] == 1)
        #expect(e.expectedDuration(tokens: 50_000, model: "a/b") == CompactionEstimate.baseSeconds + 50)
        // Zweiter Lauf mit 2 s pro 1000: 1 + 0.3 · (2 − 1).
        e.learn(tokens: 100_000, model: "a/b", duration: CompactionEstimate.baseSeconds + 200)
        #expect(abs((e.rates["a/b"] ?? 0) - 1.3) < 1e-9)
    }

    @Test func fremdesModellNimmtDenGesamtwert() {
        var e = CompactionEstimate()
        e.learn(tokens: 100_000, model: "a/b", duration: CompactionEstimate.baseSeconds + 100)
        #expect(e.expectedDuration(tokens: 100_000, model: "x/y") == CompactionEstimate.baseSeconds + 100)
    }

    @Test func unbrauchbareLäufeZählenNicht() {
        var e = CompactionEstimate()
        e.learn(tokens: 500, model: "a/b", duration: 30)
        e.learn(tokens: 100_000, model: "a/b", duration: 0)
        e.learn(tokens: 100_000, model: "a/b", duration: 31 * 60)
        e.learn(tokens: nil, model: "a/b", duration: 30)
        #expect(e == CompactionEstimate())
    }
}

@Suite struct CompactionProgressTests {
    @Test func countdownUndBalken() {
        let p = CompactionProgress(elapsed: 30, expected: 100)
        #expect(p.fraction == 0.3)
        #expect(p.remaining == 70)
        #expect(!p.overdue)
        #expect(p.label == "0:30 · noch ca. 1:10")
    }

    @Test func balkenBleibtVorDemEndeStehen() {
        let p = CompactionProgress(elapsed: 99, expected: 100)
        #expect(p.fraction == CompactionProgress.maxFraction)
    }

    @Test func überschrittenHeißtLängerAlsÜblich() {
        let p = CompactionProgress(elapsed: 125, expected: 100)
        #expect(p.overdue)
        #expect(p.remaining == nil)
        #expect(p.fraction == CompactionProgress.maxFraction)
        #expect(p.label == "2:05 · länger als üblich")
    }

    @Test func ohneSchätzungNurDieVergangeneZeit() {
        let p = CompactionProgress(elapsed: 42, expected: nil)
        #expect(p.fraction == nil)
        #expect(p.label == "0:42")
    }

    @Test func uhrRundetAuf() {
        #expect(CompactionProgress.clock(0) == "0:00")
        #expect(CompactionProgress.clock(0.2) == "0:01")
        #expect(CompactionProgress.clock(59.5) == "1:00")
        #expect(CompactionProgress.clock(3_661) == "61:01")
        #expect(CompactionProgress.clock(-5) == "0:00")
    }
}

@MainActor
@Suite struct CompactionTimesTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func obs(_ compacting: Bool, tokens: UInt64? = 100_000, id: String = "s") -> CompactionTimes.Sample {
        .init(id: id, compacting: compacting, tokens: tokens, model: "a/b")
    }

    @Test func lerntAusEinemGanzBeobachtetenLauf() {
        let times = CompactionTimes()
        times.update(samples: [obs(false)], now: t0)
        times.update(samples: [obs(true)], now: t0.addingTimeInterval(1))
        let p = times.progress("s", now: t0.addingTimeInterval(31))
        #expect(p?.elapsed == 30)
        #expect(p?.expected == CompactionEstimate.baseSeconds + 50)
        times.update(samples: [obs(false, tokens: nil)], now: t0.addingTimeInterval(1 + 108))
        #expect(times.progress("s") == nil)
        #expect(times.estimate.rates["a/b"] == 1)
    }

    @Test func mittenDrinVerbundenLerntNichts() {
        let times = CompactionTimes()
        times.update(samples: [obs(true)], now: t0)
        #expect(times.progress("s", now: t0.addingTimeInterval(5))?.elapsed == 5)
        times.update(samples: [obs(false)], now: t0.addingTimeInterval(20))
        #expect(times.estimate == CompactionEstimate())
    }

    @Test func nachVerbindungsabbruchLerntNichts() {
        let times = CompactionTimes()
        times.update(samples: [obs(false)], now: t0)
        times.update(samples: [obs(true)], now: t0)
        times.interrupted()
        times.update(samples: [obs(false)], now: t0.addingTimeInterval(600))
        #expect(times.estimate == CompactionEstimate())
    }

    @Test func kontextgrößeVomAnfangZählt() {
        let times = CompactionTimes()
        times.update(samples: [obs(false)], now: t0)
        times.update(samples: [obs(true)], now: t0)
        // Während des Laufs meldet pi die Größe nicht mehr.
        times.update(samples: [obs(true, tokens: nil)], now: t0.addingTimeInterval(10))
        #expect(times.progress("s", now: t0.addingTimeInterval(10))?.expected != nil)
    }

    @Test func verschwundeneSessionVergessen() {
        let times = CompactionTimes()
        times.update(samples: [obs(false), obs(false, id: "t")], now: t0)
        times.update(samples: [obs(true), obs(true, id: "t")], now: t0)
        times.update(samples: [obs(true)], now: t0.addingTimeInterval(1))
        #expect(times.progress("t") == nil)
        #expect(times.progress("s") != nil)
    }

    @Test func gelernteRateÜberlebtNeustart() throws {
        let suite = "compaction-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let times = CompactionTimes(defaults: defaults)
        times.update(samples: [obs(false)], now: t0)
        times.update(samples: [obs(true)], now: t0)
        times.update(samples: [obs(false)], now: t0.addingTimeInterval(CompactionEstimate.baseSeconds + 100))
        let again = CompactionTimes(defaults: defaults)
        #expect(again.estimate.rates["a/b"] == 1)
    }
}
