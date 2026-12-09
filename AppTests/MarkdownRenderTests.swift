import PiKit
import SwiftUI
import Testing
import UIKit
@testable import pi

/// Render-Tests für Markdown und Tabellen: Die Views laufen wirklich durch
/// SwiftUI (body, Layout samt ScrollView-Inhalt, einmal zeichnen). Das
/// fängt Abstürze wie den fehlenden Index in `TableView` vom 08.12. ab,
/// den die Parser-Tests in PiKit nicht sehen konnten.
@MainActor
@Suite struct MarkdownRenderTests {
    /// Breite eines iPhone im Hochformat.
    static let width: CGFloat = 393

    /// Legt `view` in einem Hosting-Controller in Telefonbreite aus,
    /// zeichnet es einmal und gibt die Größe zurück.
    @discardableResult
    static func render(_ view: some View, dynamicType: DynamicTypeSize = .large) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(dynamicType))
        let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: max(1, size.height))
        host.view.layoutIfNeeded()
        _ = UIGraphicsImageRenderer(size: host.view.bounds.size).image { context in
            host.view.layer.render(in: context.cgContext)
        }
        return size
    }

    /// nonisolated: `@Test(arguments:)` liest die Liste außerhalb des MainActor.
    nonisolated static let samples: [String] = [
        "",
        "Nur ein Absatz mit **fett**, *kursiv*, `code` und [Link](https://example.com).",
        "# Titel\n## Unter\n### Klein\n\nText",
        "```swift\nlet x = 1 // Kommentar\nprint(\"hi\")\n```",
        "```\nnoch offener Codeblock ohne Ende",
        "| a | b |\n|---|---|\n| 1 | 2 |",
        "Einleitung direkt davor\n| a | b |\n|---|---|\n| 1 | 2 |\nund danach",
        "| a | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 | 3 | 4 | 5 |",
        "| `a|b` | x \\| y |\n|---|---|\n| `offen | zu |",
        "| nur | Kopf |\n|---|---|",
        "|---|---|\n| ohne | Kopf |",
        "| x |\n|---|\n" + String(repeating: "| sehr lange Zelle ohne Umbruch, die breiter als das Telefon ist |\n", count: 3),
        "| ä | 🧪 | 日本 |\n|:--|:-:|--:|\n| ü | 👩‍💻 | 語 |",
    ]

    @Test(arguments: samples)
    func markdownRendert(_ text: String) {
        let size = Self.render(MarkdownText(text: text))
        #expect(size.width <= Self.width + 0.5)
        if !text.isEmpty { #expect(size.height > 0) }
    }

    /// Der Absturz vom 08.12.: Zeilen mit mehr oder weniger Zellen als die
    /// Kopfzeile, direkt an die Tabelle gegeben (am Parser vorbei).
    @Test func tabelleMitUngleichenZeilen() {
        let size = Self.render(TableView(header: ["a", "b"], rows: [["1"], [], ["1", "2", "3"]]))
        #expect(size.height > 0)
    }

    @Test func tabelleOhneZellen() {
        Self.render(TableView(header: [], rows: []))
        Self.render(TableView(header: [], rows: [[], []]))
    }

    @Test func mehrZeilenSindHoeher() {
        let two = Self.render(TableView(header: ["a"], rows: [["1"], ["2"]]))
        let six = Self.render(TableView(header: ["a"], rows: (1...6).map { ["\($0)"] }))
        #expect(six.height > two.height)
    }

    @Test func grosseSchriftRendertUndIstHoeher() {
        let text = "# Titel\n\nAbsatz\n\n| a | b |\n|---|---|\n| 1 | 2 |"
        let normal = Self.render(MarkdownText(text: text))
        let large = Self.render(MarkdownText(text: text), dynamicType: .accessibility5)
        #expect(large.height > normal.height)
    }

    /// Beim Streaming wächst der Text Zeichen für Zeichen; jeder Zwischenstand
    /// (halbe Tabellenzeile, offener Codeblock, Trenner ohne Kopf) muss
    /// zeichnen, auch mit eingeblendetem neuesten Stück.
    @Test func jederStreamingZwischenstandRendert() {
        let text = """
        ## Ergebnis
        Vorher ein Satz.
        | Datei | Zeilen | Hinweis |
        |---|--:|---|
        | `a.swift` | 12 | neu |
        | b.swift | 3 | `x \\| y` |
        ```swift
        let a = 1
        ```
        Fertig.
        """
        var previous = ""
        for end in text.indices.dropFirst() + [text.endIndex] {
            let prefix = String(text[..<end])
            Self.render(MarkdownText(RevealedText(text: prefix, freshUTF8: previous.utf8.count, opacity: 0.5)))
            previous = prefix
        }
    }

    /// Laufende Tool-Aufrufe: Warte-Label, Laufzeit und letzte Ausgabezeile.
    @Test func laufenderToolAufrufRendert() {
        let wait = #"{"command":"for i in $(seq 1 40); do gh pr checks 890; sleep 30; done"}"#
        Self.render(ToolView(name: "bash", arguments: wait, progress: "\u{1B}[33mpending\u{1B}[0m\r\nci  pending",
                             outcome: nil, start: .now.addingTimeInterval(-75)))
        Self.render(ToolView(name: "bash", arguments: #"{"command":"make test"}"#, progress: nil, outcome: nil))
        Self.render(ToolView(name: "bash", arguments: wait, progress: nil,
                             outcome: ToolOutcome(text: "ok", isError: false, durationMs: 1200, exitCode: 0)))
    }

    /// Zufällige Texte aus den heiklen Bausteinen (wie `MarkdownFuzzTests`
    /// in PiKit, dort 10 000 Fälle nur im Parser) wirklich durch SwiftUI:
    /// kein Absturz, nie breiter als das Telefon. Fester Seed, damit ein
    /// Fehler reproduzierbar ist.
    @Test func zufälligeTexteRendern() {
        let pieces = ["wort", " ", "\n", "\n\n", "\r\n", "|", " | ", "|---|---|", "-", "\\|", "`", "```",
                      "```swift", "````", "## ", "**", "*", "[a](https://x.y)", "ä", "🧪", "👩‍💻", "日本",
                      String(repeating: "lang", count: 60)]
        var state: UInt64 = 2026
        func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(n))
        }
        for index in 0..<200 {
            let text = (0..<next(50)).map { _ in pieces[next(pieces.count)] }.joined()
            let size = Self.render(MarkdownText(text: text))
            #expect(size.width <= Self.width + 0.5, "Fall \(index): \(text.debugDescription)")
        }
    }

    /// `ImageRenderer` erzeugt ein Bild in voller Breite.
    @Test func imageRendererZeichnetMarkdown() throws {
        let renderer = ImageRenderer(content: MarkdownText(text: "# Titel\n\nAbsatz mit **fett**.")
            .frame(width: Self.width))
        renderer.scale = 1
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == Self.width)
        #expect(image.size.height > 0)
    }
}
