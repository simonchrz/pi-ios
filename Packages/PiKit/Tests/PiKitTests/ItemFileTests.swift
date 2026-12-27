import Foundation
import Testing
import UniformTypeIdentifiers
@testable import PiKit

@Suite("Zwischenablage: Art und Dateien")
struct ItemFileTests {
    /// Der Typ, den das System einer unbekannten Endung gibt (dyn.…).
    static func type(_ ext: String) throws -> String {
        try #require(UTType(filenameExtension: ext)).identifier
    }

    static func provider(_ type: String, _ data: Data, name: String? = nil) -> NSItemProvider {
        let p = NSItemProvider()
        p.suggestedName = name
        p.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { done in
            done(data, nil)
            return nil
        }
        return p
    }

    // MARK: Art

    @Test(arguments: ["chlz", "chls", "chlsj", "har"])
    func captureIsFileEvenNextToText(ext: String) throws {
        #expect(ClipboardKind.of(types: ["public.utf8-plain-text", try Self.type(ext)]) == .file)
    }

    @Test func captureByName() {
        #expect(ClipboardKind.of(types: ["public.data"], suggestedName: "Session.CHLZ") == .file)
        #expect(ClipboardKind.of(types: ["public.utf8-plain-text"], suggestedName: "a.har") == .file)
    }

    @Test func undeclaredTypeIsFile() {
        #expect(ClipboardKind.of(types: ["com.example.unbekannt"]) == .file)
    }

    @Test func textStaysText() {
        #expect(ClipboardKind.of(types: ["public.utf8-plain-text"]) == .text)
        #expect(ClipboardKind.of(types: ["com.apple.webarchive", "public.html", "public.utf8-plain-text"]) == .text)
        #expect(ClipboardKind.of(types: ["public.url"]) == .text)
    }

    @Test func imageStaysImage() {
        #expect(ClipboardKind.of(types: ["public.png", "public.url"]) == .image)
        #expect(ClipboardKind.of(types: ["public.file-url", "public.jpeg"]) == .image)
        #expect(ClipboardKind.of(types: ["public.file-url", "public.jpeg"], acceptsImages: false) == .file)
        #expect(ClipboardKind.of(types: ["public.png"], acceptsImages: false) == .unusable)
    }

    /// Der Finder legt Dateinamen als Text und das Dateisymbol dazu.
    @Test func finderCopyIsFile() {
        let types = ["public.file-url", "public.utf8-plain-text", "com.apple.icns", "com.apple.finder.node"]
        #expect(ClipboardKind.of(types: types) == .file)
        #expect(ClipboardKind.contentTypes(types).isEmpty)
    }

    @Test func emptyIsUnusable() {
        #expect(ClipboardKind.of(types: []) == .unusable)
    }

    // MARK: Laden

    @Test func loadsCapture() async throws {
        let data = Data("PK\u{3}\u{4}".utf8)
        let file = try await ItemFile(Self.provider(try Self.type("chlz"), data, name: "Session 1")).load()
        #expect(file == .init(name: "Session 1.chlz", mimeType: "application/zip", data: data))
    }

    @Test func loadsUndeclaredType() async throws {
        let file = try await ItemFile(Self.provider("com.example.unbekannt", Data([1, 2]), name: "a.chlz")).load()
        #expect(file.name == "a.chlz")
        #expect(file.data == Data([1, 2]))
    }

    @Test func loadsFileURL() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "login.har")
        try Data("{}".utf8).write(to: url)
        let provider = NSItemProvider(object: url as NSURL)
        let file = try await ItemFile(provider).load()
        #expect(file == .init(name: "login.har", mimeType: "application/json", data: Data("{}".utf8)))
    }

    @Test func tooLargeNamesTheFile() async throws {
        let item = ItemFile(Self.provider(try Self.type("chlz"), Data(count: 11), name: "groß.chlz"))
        await #expect(throws: ItemFile.Failure.tooLarge(name: "groß.chlz")) { try await item.load(maxBytes: 10) }
    }

    @Test func unreadableNamesTheTypes() async {
        let item = ItemFile(Self.provider("public.utf8-plain-text", Data()))
        await #expect(throws: ItemFile.Failure.unreadable(types: ["public.utf8-plain-text"])) { try await item.load() }
    }

    @Test func nameGetsTheMissingExtensionOnly() {
        let har = URL(filePath: "/tmp/x.har")
        #expect(ItemFile.name(suggested: "a", file: har, type: "public.data") == "a.har")
        #expect(ItemFile.name(suggested: "a.har", file: har, type: "public.data") == "a.har")
        #expect(ItemFile.name(suggested: nil, file: har, type: "public.data") == "x.har")
        #expect(ItemFile.name(suggested: "a.chlz", file: URL(filePath: "/tmp/x.zip"), type: "public.data") == "a.chlz")
    }
}
