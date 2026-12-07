import Foundation

/// Eine Datei, die mit einem Prompt als AttachmentChunks gesendet wird.
/// `id` benennt die Chunks; die Session nimmt sie über Prompt.attachments an.
public struct PreparedFile: Equatable, Sendable {
    public var id: String
    /// Der Dateiname ohne Ordner.
    public var name: String
    /// Zum Beispiel "application/pdf"; leer heißt application/octet-stream.
    public var mimeType: String
    public var data: Data

    public var size: UInt64 { UInt64(data.count) }
    public var effectiveMimeType: String { mimeType.isEmpty ? "application/octet-stream" : mimeType }

    public var chatAttachment: ChatAttachment {
        ChatAttachment(name: name, mimeType: effectiveMimeType, size: size)
    }

    public init(id: String = UUID().uuidString, name: String, mimeType: String = "", data: Data) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.data = data
    }
}