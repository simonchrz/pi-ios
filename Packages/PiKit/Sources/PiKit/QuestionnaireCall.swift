import Foundation

/// Ein Fragebogen-Tool-Aufruf im Verlauf, aus seinen Argumenten gelesen:
/// pis `questionnaire` (Beispiel-Extension) und `ask_user_question`
/// (rpiv-ask-user-question). Er steht im Verlauf als eigene Zeile, nie in
/// einer Tool-Gruppe, und zeigt Fragen und Antworten statt rohem JSON.
public struct QuestionnaireCall: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public var label: String
        public var detail: String
    }

    public struct Question: Equatable, Sendable {
        /// Kurzes Label (Tab-Titel in pi), sonst „F1“, „F2“ …
        public var title: String
        public var prompt: String
        public var options: [Option]
        public var multiSelect: Bool
    }

    /// Die Antwort auf eine Frage, wie das Ergebnis sie nennt.
    public enum Answer: Equatable, Sendable {
        /// Gewählte Optionen, Indizes ab 0.
        case options([Int])
        /// Eigene Antwort.
        case text(String)
    }

    /// Die Tools, die als Fragebogen gezeigt werden.
    public static let toolNames: Set<String> = ["questionnaire", "ask_user_question"]

    public var questions: [Question]

    public static func isQuestionnaire(tool name: String) -> Bool {
        toolNames.contains(name)
    }

    /// Liest die Argumente; nil, wenn es kein Fragebogen ist oder sie nicht
    /// passen (dann zeigt der Verlauf die gewöhnliche Tool-Zeile).
    public init?(tool name: String, arguments: String) {
        guard Self.isQuestionnaire(tool: name),
              let data = arguments.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["questions"] as? [[String: Any]], !list.isEmpty
        else { return nil }
        questions = list.enumerated().map { i, q in
            let title = (q["label"] as? String) ?? (q["header"] as? String) ?? ""
            let options = (q["options"] as? [[String: Any]] ?? []).map { o in
                Option(label: o["label"] as? String ?? (o["value"] as? String ?? ""),
                       detail: o["description"] as? String ?? "")
            }
            return Question(title: title.isEmpty ? "F\(i + 1)" : title,
                            prompt: (q["prompt"] as? String) ?? (q["question"] as? String) ?? "",
                            options: options,
                            multiSelect: q["multiSelect"] as? Bool ?? false)
        }
        self.keys = list.enumerated().map { i, q in
            let label = (q["label"] as? String) ?? ""
            return label.isEmpty ? "Q\(i + 1)" : label
        }
    }

    /// Wie pis `questionnaire` die Fragen im Ergebnis nennt (Label, sonst Q1, Q2 …).
    private var keys: [String]

    /// Ob das Ergebnis sagt, dass der Fragebogen abgebrochen wurde.
    public static func isCancelled(_ result: String) -> Bool {
        result.trimmingCharacters(in: .whitespacesAndNewlines) == "User cancelled the questionnaire"
    }

    /// Die Antworten aus dem Ergebnis von pis `questionnaire`
    /// („Label: user selected: 2. Text“ / „Label: user wrote: Text“), je
    /// Frage; nil für eine, zu der keine Zeile passt.
    public func answers(in result: String) -> [Answer?] {
        let lines = result.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return keys.enumerated().map { i, key in
            for line in lines {
                if let rest = line.dropPrefix("\(key): user selected: ") {
                    let number = rest.prefix { $0.isNumber }
                    if let n = Int(number), n >= 1, n <= questions[i].options.count { return .options([n - 1]) }
                } else if let rest = line.dropPrefix("\(key): user wrote: ") {
                    return .text(rest)
                }
            }
            return nil
        }
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
