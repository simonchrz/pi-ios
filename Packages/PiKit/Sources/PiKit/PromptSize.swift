import Foundation

/// Ein Prompt passt nicht in einen Frame des Relays.
public enum PromptSizeError: Error, LocalizedError, Equatable {
    /// Schon der Text allein ist größer als ein Frame.
    case textTooLarge(bytes: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .textTooLarge(let bytes, let limit):
            "Der Text ist zu groß für eine Nachricht (\(Self.mb(bytes)) statt höchstens \(Self.mb(limit))). "
                + "Große Texte bitte als Datei anhängen."
        }
    }

    static func mb(_ bytes: Int) -> String {
        (Double(bytes) / 1_048_576).formatted(.number.precision(.fractionLength(1))) + " MB"
    }
}
