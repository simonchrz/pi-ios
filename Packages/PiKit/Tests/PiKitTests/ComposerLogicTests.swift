import Foundation
import Testing

@testable import PiKit

@MainActor
struct ComposerLogicTests {
    @Test func classifiesClipboardText() {
        #expect(ComposerLogic.classify(clipboard: "   \n ") == .nothing)
        #expect(ComposerLogic.classify(clipboard: "kurz") == .append("kurz"))
        let lang = String(repeating: "x", count: ComposerLogic.pasteCollapseLength)
        #expect(ComposerLogic.classify(clipboard: lang) == .chip(lang))
    }

    @Test func detectsPastedInField() {
        #expect(ComposerLogic.pastedInField(old: "hallo", new: "hallo " + String(repeating: "x", count: 80)))
        #expect(!ComposerLogic.pastedInField(old: "hallo", new: "hallo Welt"))
        // Löschen zählt nie als Einfügen.
        #expect(!ComposerLogic.pastedInField(old: "langer Text hier", new: "langer"))
    }

    @Test func mergesChipsAndAppends() {
        #expect(ComposerLogic.mergeChips(nil, "zwei") == "zwei")
        #expect(ComposerLogic.mergeChips("eins", "zwei") == "eins\n\nzwei")
        #expect(ComposerLogic.appended(into: "", from: "a") == "a")
        #expect(ComposerLogic.appended(into: "b", from: "a") == "b\na")
    }

    @Test func outgoingPutsChipFirst() {
        #expect(ComposerLogic.outgoing(prompt: "frage", chip: nil) == "frage")
        #expect(ComposerLogic.outgoing(prompt: "", chip: "chip") == "chip\n\n")
        #expect(ComposerLogic.outgoing(prompt: "frage", chip: "chip") == "chip\n\nfrage")
    }

    @Test func canSendDecides() {
        #expect(ComposerLogic.canSend(text: "  ", attachments: 0, files: 0, chip: nil, sending: false, ready: true) == false)
        #expect(ComposerLogic.canSend(text: "", attachments: 1, files: 0, chip: nil, sending: false, ready: true))
        #expect(ComposerLogic.canSend(text: "", attachments: 0, files: 1, chip: nil, sending: false, ready: true))
        #expect(ComposerLogic.canSend(text: "", attachments: 0, files: 0, chip: "x", sending: false, ready: true))
        #expect(ComposerLogic.canSend(text: "", attachments: 0, files: 0, chip: "", sending: false, ready: true) == false)
        #expect(ComposerLogic.canSend(text: "hi", attachments: 0, files: 0, chip: nil, sending: true, ready: true) == false)
        #expect(ComposerLogic.canSend(text: "hi", attachments: 0, files: 0, chip: nil, sending: false, ready: false) == false)
        #expect(ComposerLogic.canSend(text: "hi", attachments: 0, files: 0, chip: nil, sending: false, ready: true))
    }

    @Test func textFromTheAppStaysInTheField() {
        let long = String(repeating: "x", count: 200)
        // Abzweigen oder Rückgabe nach einem Fehler: kein Einfügen.
        #expect(!ComposerLogic.collapsesIntoChip(old: "", new: long, programmatic: long))
        // Eingefügt: in den Chip.
        #expect(ComposerLogic.collapsesIntoChip(old: "", new: long, programmatic: nil))
        // Ein anderer Text als der von der App geschriebene zählt weiter.
        #expect(ComposerLogic.collapsesIntoChip(old: "", new: long, programmatic: "kurz"))
    }

    @Test func restoreAfterFailedSendKeepsWhatIsNew() {
        // Nichts Neues: alles zurück.
        let all = ComposerLogic.restore(typed: "frage", chip: "chip", field: "", currentChip: nil)
        #expect(all.text == "frage")
        #expect(all.chip == "chip")
        // Inzwischen getippt: Feld bleibt, Chip kommt zurück.
        let typed = ComposerLogic.restore(typed: "frage", chip: "chip", field: "neu", currentChip: nil)
        #expect(typed.text == nil)
        #expect(typed.chip == "chip")
        // Inzwischen neuer Chip: alter davor, nichts geht verloren.
        let merged = ComposerLogic.restore(typed: "", chip: "alt", field: "", currentChip: "neu")
        #expect(merged.text == nil)
        #expect(merged.chip == "alt\n\nneu")
        // Ohne Chip bleibt der aktuelle.
        #expect(ComposerLogic.restore(typed: "a", chip: nil, field: "", currentChip: "c").chip == "c")
    }

    @Test func filesHaveATotalLimit() {
        let max = ComposerLogic.maxFileBytes
        #expect(ComposerLogic.fileFits(size: max, existing: []))
        #expect(!ComposerLogic.fileFits(size: max + 1, existing: []))
        #expect(ComposerLogic.fileFits(size: max / 2, existing: [max / 2]))
        #expect(!ComposerLogic.fileFits(size: max / 2, existing: [max / 2, 1]))
    }
}
