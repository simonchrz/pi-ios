import Foundation
import Testing
@testable import PiKit

/// Das Delta-Bündeln darf die Reihenfolge nicht ändern und muss vor
/// wichtigen Events sofort anwendbar sein.
@Suite struct DeltaCoalescerTests {
    @MainActor
    @Test func deltasWerdenImIntervallGebündelt() async {
        var batches: [[String]] = []
        var total = 0
        let coalescer = DeltaCoalescer<String>(interval: 0.05) { batch in
            batches.append(batch.map(\.delta))
            total += batch.count
        }
        // Alle auf einmal eingereiht: das darf ein Raster werden.
        for i in 0..<10 { coalescer.append("d\(i)", at: Date()) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(total == 10)
        #expect(batches.count <= 3)
        #expect(coalescer.hasPending == false)
    }

    @MainActor
    @Test func reihenfolgeBleibtErhalten() {
        var applied: [String] = []
        let coalescer = DeltaCoalescer<String>(interval: 0.05) { batch in
            applied.append(contentsOf: batch.map(\.delta))
        }
        for text in ["a", "b", "c"] { coalescer.append(text, at: Date()) }
        coalescer.flush()
        #expect(applied == ["a", "b", "c"])
    }

    @MainActor
    @Test func flushWendetSofortAn() {
        var applied: [String] = []
        let coalescer = DeltaCoalescer<String>(interval: 1_000) { batch in
            applied.append(contentsOf: batch.map(\.delta))
        }
        coalescer.append("x", at: Date())
        #expect(coalescer.hasPending)
        coalescer.flush()
        #expect(applied == ["x"])
        #expect(!coalescer.hasPending)
    }

    @MainActor
    @Test func nachDemFlushWirdNeuGeplant() async {
        var applied: [String] = []
        let coalescer = DeltaCoalescer<String>(interval: 0.05) { batch in
            applied.append(contentsOf: batch.map(\.delta))
        }
        coalescer.append("erste", at: Date())
        coalescer.flush()
        #expect(applied == ["erste"])
        // Das erneute Anhängen muss einen neuen Timer starten.
        coalescer.append("zweite", at: Date())
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(applied == ["erste", "zweite"])
    }
}
