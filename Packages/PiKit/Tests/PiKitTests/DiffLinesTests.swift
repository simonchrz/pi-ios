import Testing
@testable import PiKit

/// Unified-Diff im Verlauf: Köpfe fliegen raus, jede Zeile sortiert sich.
@Suite struct DiffLinesTests {
    static let diff = """
    diff --git a/x.txt b/x.txt
    Index: main
    --- a/x.txt
    +++ b/x.txt
    @@ -1,3 +1,4 @@
     Kontext
    -weg
    +neu
    +nochNeu
    """

    @Test func koepfeFliegenRaus() {
        let lines = DiffLines.lines(of: Self.diff)
        #expect(lines.allSatisfy { line in
            !line.text.hasPrefix("diff ") && !line.text.hasPrefix("Index:")
                && !line.text.hasPrefix("---") && !line.text.hasPrefix("+++")
        })
        #expect(lines.count == 5)
    }

    @Test func artenDerZeilen() {
        let kinden = DiffLines.lines(of: Self.diff).map(\.kind)
        #expect(kinden == [.hunk, .context, .removed, .added, .added])
    }

    @Test func leererDiffIstEineLeereKontextzeile() {
        #expect(DiffLines.lines(of: "") == [DiffLines.Line(text: "", kind: .context)])
    }

    @Test func geloeschteZeileMitGedankenstrichenIstEntfernt() {
        #expect(DiffLines.lines(of: "-- ende")[0].kind == .removed)
    }
}
