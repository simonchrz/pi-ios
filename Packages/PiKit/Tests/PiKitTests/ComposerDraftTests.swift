import Foundation
import Testing
@testable import PiKit

@Suite struct ComposerDraftTests {
    private let long = String(repeating: "x", count: ComposerLogic.pasteCollapseLength)

    @Test func langerTextAusDerZwischenablageWirdChip() {
        var d = ComposerDraft(text: "Hallo")
        let first = d.paste(long)
        #expect(first)
        #expect(d.chip == long)
        #expect(d.text == "Hallo")
        let second = d.paste(long)
        #expect(second)
        #expect(d.chip == long + "\n\n" + long)
    }

    @Test func kurzerTextWirdAngehängt() {
        var d = ComposerDraft(text: "Hallo")
        let short = d.paste("Welt")
        #expect(short)
        #expect(d.text == "Hallo\nWelt")
        let blank = d.paste("  \n")
        #expect(!blank)
    }

    @Test func insFeldGeklebtesWandertInDenChip() {
        var d = ComposerDraft(text: long, chip: "alt")
        d.collapseIntoChip(long)
        #expect(d.text.isEmpty)
        #expect(d.chip == "alt\n\n" + long)
    }

    @Test func höchstensZehnBilder() {
        var d = ComposerDraft()
        for _ in 0..<ComposerDraft.maxImages {
            let added = d.addImage(.init(data: Data([1])))
            #expect(added)
        }
        let eleventh = d.addImage(.init(data: Data([1])))
        #expect(!eleventh)
        #expect(d.roomForImages == 0)
    }

    @Test func dateienZusammenHöchstensLimit() {
        var d = ComposerDraft()
        let big = Data(count: ComposerLogic.maxFileBytes - 1)
        let first = d.addFile(.init(name: "a", mimeType: "", data: big))
        #expect(first)
        let second = d.addFile(.init(name: "b", mimeType: "", data: Data(count: 2)))
        #expect(!second)
        #expect(d.files.count == 1)
    }

    @Test func takeLeertUndRestoreBringtAllesZurück() {
        let image = ComposerDraft.Image(data: Data([1]))
        let file = ComposerDraft.File(name: "f", mimeType: "", data: Data([2]))
        var d = ComposerDraft(text: "Frage", chip: "Log", images: [image], files: [file])
        let sent = d.take()
        #expect(d.isEmpty)
        let restored = d.restore(sent, typed: "Frage")
        #expect(restored == "Frage")
        #expect(d == ComposerDraft(text: "Frage", chip: "Log", images: [image], files: [file]))
    }

    @Test func restoreLässtNeuGetipptesStehen() {
        var d = ComposerDraft(text: "Frage", chip: "Log")
        let sent = d.take()
        d.text = "Neu"
        d.chip = "Neuer Chip"
        let newImage = ComposerDraft.Image(data: Data([3]))
        d.addImage(newImage)
        let restored = d.restore(sent, typed: "Frage")
        #expect(restored == nil)
        #expect(d.text == "Neu")
        #expect(d.chip == "Log\n\nNeuer Chip")
        #expect(d.images == [newImage])
    }
}

@MainActor
@Suite struct DraftStoreTests {
    private func defaults() -> UserDefaults {
        let name = "DraftStoreTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func entwürfeJeSessionGetrennt() {
        let store = DraftStore()
        store["a"].text = "eins"
        store["b"].text = "zwei"
        #expect(store["a"].text == "eins")
        #expect(store["b"].text == "zwei")
        #expect(store["c"].isEmpty)
    }

    @Test func textUndChipÜberlebenNeustartBilderNicht() {
        let defaults = defaults()
        let store = DraftStore(defaults: defaults)
        store["a"] = ComposerDraft(text: "halb getippt", chip: "Log", images: [.init(data: Data([1]))])
        store.save()
        let again = DraftStore(defaults: defaults)
        #expect(again["a"] == ComposerDraft(text: "halb getippt", chip: "Log"))
    }

    @Test func leererEntwurfWirdGelöscht() {
        let defaults = defaults()
        let store = DraftStore(defaults: defaults)
        store["a"].text = "x"
        store.save()
        store["a"].text = ""
        store.save()
        #expect(DraftStore(defaults: defaults)["a"].isEmpty)
    }

    @Test func zuVieleEntwürfeVerdrängenDieÄltesten() {
        let defaults = defaults()
        let store = DraftStore(defaults: defaults)
        for i in 0...DraftStore.maxStored { store["s\(i)"].text = "t\(i)" }
        store.save()
        let again = DraftStore(defaults: defaults)
        #expect(again["s0"].isEmpty)
        #expect(again["s\(DraftStore.maxStored)"].text == "t\(DraftStore.maxStored)")
    }
}
