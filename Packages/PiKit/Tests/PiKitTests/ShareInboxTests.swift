import Foundation
import Testing
@testable import PiKit

@Suite struct ShareInboxTests {
    private func inbox() -> ShareInbox {
        ShareInbox(directory: FileManager.default.temporaryDirectory.appending(path: "ShareInboxTests-\(UUID().uuidString)"))
    }

    @Test func ablegenUndAbholenLeertDenEingang() throws {
        let box = inbox()
        let first = SharedItem(session: "a", text: "eins")
        let second = SharedItem(session: "b", images: [Data([1, 2])],
                                files: [.init(name: "x.pdf", mimeType: "application/pdf", data: Data([3]))])
        try box.add(first)
        try box.add(second)
        let got = box.drain()
        #expect(Set(got.map(\.id)) == [first.id, second.id])
        #expect(got.first { $0.id == second.id } == second)
        #expect(box.drain().isEmpty)
    }

    @Test func ohneOrdnerLeer() {
        #expect(inbox().drain().isEmpty)
        #expect(inbox().readSessions().isEmpty)
    }

    @Test func sessionsliste() throws {
        let box = inbox()
        let sessions = [SharedSession(id: "a", title: "App", subtitle: "macbook · ~/src/app")]
        try box.writeSessions(sessions)
        #expect(box.readSessions() == sessions)
    }

    @Test func geteiltesLandetImEntwurf() {
        var draft = ComposerDraft(text: "Schau mal:")
        let item = SharedItem(session: "a", text: "https://example.com",
                              images: Array(repeating: Data([1]), count: ComposerDraft.maxImages + 2))
        let dropped = draft.merge(item)
        #expect(draft.text == "Schau mal:\nhttps://example.com")
        #expect(draft.images.count == ComposerDraft.maxImages)
        #expect(dropped == 2)
    }

    @Test func langerGeteilterTextWirdChip() {
        var draft = ComposerDraft()
        let long = String(repeating: "x", count: ComposerLogic.pasteCollapseLength)
        draft.merge(SharedItem(session: "a", text: long))
        #expect(draft.chip == long)
        #expect(draft.text.isEmpty)
    }
}
