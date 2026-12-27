import Foundation
import UniformTypeIdentifiers

/// Wie ein Inhalt der Zwischenablage eingefügt wird. Entscheidet allein nach
/// den angebotenen Typen; die Daten bleiben dafür ungelesen.
public enum ClipboardKind: Equatable, Sendable {
    case image
    case text
    case file
    /// Nichts, das man einfügen könnte.
    case unusable

    /// Mitschnitte von Charles und HAR: immer Dateien, auch wenn die App
    /// daneben Text oder ein Vorschaubild anbietet.
    static let captureExtensions: Set<String> = ["chlz", "chls", "chlsj", "chlsx", "har"]

    /// Was `UIPasteboard.string` und `.url` liefern können. Andere Texttypen
    /// (JSON, XML, Markdown) kommen nur von kopierten Dateien.
    private static let textTypes: Set<String> = [
        "public.utf8-plain-text", "public.utf16-plain-text", "public.utf16-external-plain-text",
        "public.plain-text", "public.text", "public.rtf", "com.apple.flat-rtfd", "public.html", "public.url",
    ]

    /// Das Dateisymbol, das der Finder zu jeder kopierten Datei mitgibt.
    private static let iconType = "com.apple.icns"

    /// `types` sind Kennungen statt `UTType`: Einen Typ, den keine
    /// installierte App anmeldet, kennt `UTType` nicht.
    public static func of(types: [String], suggestedName: String? = nil, acceptsImages: Bool = true) -> ClipboardKind {
        if isCapture(name: suggestedName) || types.contains(where: isCapture(type:)) { return .file }
        if acceptsImages, types.contains(where: isImage) { return .image }
        if types.contains(UTType.fileURL.identifier) { return .file }
        if types.contains(where: textTypes.contains) { return .text }
        return contentTypes(types).isEmpty ? .unusable : .file
    }

    /// Die Typen, hinter denen der Inhalt einer Datei stehen kann, in der
    /// Reihenfolge, in der man sie versuchen soll.
    static func contentTypes(_ types: [String]) -> [String] {
        let candidates = types.filter { type in
            type != UTType.fileURL.identifier && type != iconType && !textTypes.contains(type)
                && !isImage(type) && !type.hasPrefix("com.apple.finder.")
        }
        return candidates.filter(isCapture(type:)) + candidates.filter { !isCapture(type: $0) }
    }

    private static func isImage(_ type: String) -> Bool {
        type != iconType && UTType(type)?.conforms(to: .image) == true
    }

    private static func isCapture(type: String) -> Bool {
        let extensions = UTType(type)?.tags[.filenameExtension] ?? []
        return extensions.contains { captureExtensions.contains($0.lowercased()) }
    }

    private static func isCapture(name: String?) -> Bool {
        guard let name else { return false }
        return captureExtensions.contains((name as NSString).pathExtension.lowercased())
    }
}

/// Der MIME-Typ zu einer Dateiendung, für Anhänge.
public enum FileMime {
    public static func type(forExtension ext: String) -> String {
        switch ext.lowercased() {
        // Charles 5 speichert ein Zip; so sieht pi, dass es sich entpacken lässt.
        case "chlz": "application/zip"
        case "chlsj", "har": "application/json"
        default: UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}

/// Eine Datei aus einem Item-Provider (Zwischenablage, Teilen).
/// `@unchecked`: `NSItemProvider` darf man von jedem Thread aus laden.
public struct ItemFile: @unchecked Sendable {
    public enum Failure: Error, Equatable {
        case tooLarge(name: String)
        /// Mit den angebotenen Typen, damit die Meldung die Ursache zeigt.
        case unreadable(types: [String])
    }

    private let provider: NSItemProvider

    public init(_ provider: NSItemProvider) {
        self.provider = provider
    }

    /// Lädt die Datei. Ist sie größer als `maxBytes`, wird sie nicht gelesen.
    public func load(maxBytes: Int = .max) async throws -> SharedItem.File {
        let types = provider.registeredTypeIdentifiers
        // Zuerst der Verweis auf die Datei selbst: Er kennt ihren Namen.
        if types.contains(UTType.fileURL.identifier), let url = await fileURL() {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let file = try Self.read(url, name: url.lastPathComponent, maxBytes: maxBytes) { return file }
        }
        for type in ClipboardKind.contentTypes(types) {
            if let file = try await content(type, maxBytes: maxBytes) { return file }
        }
        throw Failure.unreadable(types: types)
    }

    private func fileURL() async -> URL? {
        await withCheckedContinuation { c in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                c.resume(returning: url?.isFileURL == true ? url : nil)
            }
        }
    }

    /// Lädt einen einzelnen Typ; nil, wenn er sich nicht lesen lässt.
    public func content(_ type: String, maxBytes: Int = .max) async throws -> SharedItem.File? {
        let suggested = provider.suggestedName
        return try await withCheckedThrowingContinuation { c in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                // Die Datei gibt es nur, bis dieser Block endet.
                guard let url else { return c.resume(returning: nil) }
                let name = Self.name(suggested: suggested, file: url, type: type)
                c.resume(with: Result { try Self.read(url, name: name, maxBytes: maxBytes) })
            }
        }
    }

    static func name(suggested: String?, file: URL, type: String) -> String {
        let base = suggested.flatMap { $0.isEmpty ? nil : $0 } ?? file.lastPathComponent
        let ext = file.pathExtension.isEmpty ? UTType(type)?.preferredFilenameExtension ?? "" : file.pathExtension
        // Eine bekannte Endung im Namen bleibt, etwa bei „a.chlz“ als public.data.
        let own = (base as NSString).pathExtension.lowercased()
        if ext.isEmpty || own == ext.lowercased() || ClipboardKind.captureExtensions.contains(own) { return base }
        return "\(base).\(ext)"
    }

    private static func read(_ url: URL, name: String, maxBytes: Int) throws -> SharedItem.File? {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
            throw Failure.tooLarge(name: name)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SharedItem.File(name: name, mimeType: FileMime.type(forExtension: (name as NSString).pathExtension),
                               data: data)
    }
}
