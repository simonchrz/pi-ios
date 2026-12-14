import Foundation
import Testing

@testable import PiKit

@Suite struct ByteFormatTests {
    /// Erwartung wie `ByteFormat`, aber mit festem Locale — prüft, dass
    /// `ByteFormat` überhaupt den `.binary`-Stil durchreicht und keine
    /// eigene Rundung erfindet.
    private func expected(_ bytes: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        return f.string(fromByteCount: Int64(bytes))
    }

    @Test func mbWirdAlsMBZeigt() {
        #expect(ByteFormat.string(1_572_864) == expected(1_572_864))
        #expect(ByteFormat.string(1_572_864).contains("MB"))
    }

    @Test func kleineAngabenBleibenBeiKBUndBytes() {
        #expect(ByteFormat.string(512).contains("bytes"))
        #expect(ByteFormat.string(262_144).contains("KB"))
    }

    @Test func grossereAngabenBisGB() {
        #expect(ByteFormat.string(1_073_741_824).contains("GB"))
    }

    @Test func nullIstErlaubt() {
        #expect(ByteFormat.string(0) == expected(0))
    }

    @Test func keineDezimalstelleMitKommaOderPunktErunden() {
        // Der frühere Handbau („x,x MB“) und der `.file`-Stil (26,2 MB für
        // 25 MiB) sind Geschichte: binäre Einheiten, eine Angabe.
        #expect(ByteFormat.string(25 << 20) == expected(25 << 20))
        #expect(!ByteFormat.string(25 << 20).contains(","))
        #expect(!ByteFormat.string(25 << 20).contains("."))
    }
}
