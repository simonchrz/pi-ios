import Foundation

/// Ein Prompt passt nicht in einen Frame des Relays.
public enum PromptSizeError: Error, LocalizedError, Equatable {
    /// Schon der Text allein ist größer als ein Frame.
    case textTooLarge(bytes: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .textTooLarge(let bytes, let limit):
            "Der Text ist zu groß für eine Nachricht (\(ByteFormat.string(bytes)) statt höchstens \(ByteFormat.string(limit))). "
                + "Große Texte bitte als Datei anhängen."
        }
    }
}
