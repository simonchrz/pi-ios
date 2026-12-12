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

    @Test func tooLargeChipGoesAsTextFile() {
        let chip = String(repeating: "z", count: 100)
        // Passt: der Chip steht vor dem Prompt.
        let inline = ComposerLogic.outgoing(prompt: "frage", chip: chip, limit: 1000, acceptsFiles: true)
        #expect(inline.text == chip + "\n\nfrage")
        #expect(inline.chipFile == nil)
        // Passt nicht: der Chip als Datei, der Prompt allein.
        let file = ComposerLogic.outgoing(prompt: "frage", chip: chip, limit: 50, acceptsFiles: true)
        #expect(file.text == "frage")
        #expect(file.chipFile?.name == ComposerLogic.chipFileName)
        #expect(file.chipFile?.mimeType == "text/plain")
        #expect(file.chipFile?.data == Data(chip.utf8))
        // Ohne Dateien bleibt er im Text; das Limit meldet dann der Client.
        let noFiles = ComposerLogic.outgoing(prompt: "frage", chip: chip, limit: 50, acceptsFiles: false)
        #expect(noFiles.chipFile == nil)
        #expect(noFiles.text.hasPrefix(chip))
        // Ohne Chip nie eine Datei, auch wenn der Text zu lang ist.
        #expect(ComposerLogic.outgoing(prompt: chip, chip: nil, limit: 10, acceptsFiles: true).chipFile == nil)
    }

    private static let all: (String) -> Bool = { _ in true }

    @Test func decidesWhatSendDoes() {
        func decide(_ input: String, attachments: Bool = false, chip: String? = nil,
                    remote: [SlashCommand]? = []) -> ComposerLogic.SendDecision {
            ComposerLogic.decide(input: input, hasAttachments: attachments, chip: chip, remote: remote, takes: Self.all)
        }
        #expect(decide("  ") == .nothing)
        #expect(decide("", chip: "c") == .prompt(""))
        #expect(decide("", attachments: true) == .prompt(""))
        #expect(decide(" hallo ") == .prompt("hallo"))
        #expect(decide("/compact kurz") == .command(.compact(instructions: "kurz")))
        // Befehl mit Anhängen: ablehnen, "Als Text senden" schickt die Eingabe.
        #expect(decide("/compact", attachments: true)
                == .refuse(message: "Bilder und Dateien lassen sich nicht mit einem Befehl senden.", text: "/compact"))
        // Unbekannter Befehl: ablehnen; mit Anhängen ist es Text.
        if case .refuse(_, let text) = decide("/gibtsnicht") { #expect(text == "/gibtsnicht") } else { Issue.record("nicht abgelehnt") }
        #expect(decide("/gibtsnicht", attachments: true) == .prompt("/gibtsnicht"))
        // Befehl einer Extension geht als Prompt.
        let ext = SlashCommand(name: "review", description: "", origin: .extension)
        #expect(decide("/review jetzt", remote: [ext]) == .prompt("/review jetzt"))
    }

    @Test func tooLargeMessageNenntDateiUndLimit() {
        let message = ComposerLogic.tooLargeMessage(name: "film.mov")
        #expect(message.contains("film.mov"))
        #expect(message.contains("zu groß"))
    }
}
