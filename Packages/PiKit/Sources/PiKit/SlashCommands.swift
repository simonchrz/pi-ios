import Foundation

/// Woher ein Slash-Befehl kommt.
public enum CommandOrigin: Equatable, Sendable {
    /// pis eigener Befehl, den die App auf einen Request abbildet.
    case pi
    case `extension`
    case prompt
    case skill

    public var label: String {
        switch self {
        case .pi: "pi"
        case .extension: "Extension"
        case .prompt: "Prompt"
        case .skill: "Skill"
        }
    }
}

/// Ein Befehl, den die Vorschlagsliste anbietet.
public struct SlashCommand: Identifiable, Equatable, Sendable {
    /// Ohne den führenden Schrägstrich.
    public var name: String
    public var description: String
    public var origin: CommandOrigin
    /// Was nach dem Namen stehen kann, z.B. "[Anweisungen]"; leer, wenn nichts.
    public var argumentHint: String

    public var id: String { name }

    public init(name: String, description: String, origin: CommandOrigin, argumentHint: String = "") {
        self.name = name
        self.description = description
        self.origin = origin
        self.argumentHint = argumentHint
    }
}

/// Was ein eingegebener Befehl auslöst.
public enum SlashAction: Equatable, Sendable {
    case compact(instructions: String)
    case newSession
    /// /model ohne Argument: das Modell-Sheet.
    case showModels
    /// /model mit Argument: das Modell, das passt, wird gesetzt.
    case setModel(query: String)
    case thinking(ThinkingLevel)
    /// /name ohne Argument: der Umbenennen-Dialog.
    case showRename
    case rename(String)
    case reload
    case clone
    case showResume
    case showTree
    /// /fork geht über eine eigene Nachricht: nur ein Hinweis.
    case forkHint
    case showStats
    /// Beendet pi, nach Bestätigung.
    case quit
    /// Ein Befehl einer Extension, ein Prompt-Template oder ein Skill: geht
    /// als Prompt-Text an pi.
    case prompt(String)
}

/// Das Ergebnis, eine Eingabe als Befehl zu lesen.
public enum SlashParse: Equatable, Sendable {
    /// Kein Befehl: ein normaler Prompt.
    case text
    case action(SlashAction)
    /// Ein Befehl, der so nicht geht: nicht senden, sondern das zeigen.
    case refused(String)
}

/// Slash-Befehle: pis eingebaute nimmt die Session nicht als Prompt-Text an,
/// die App bildet sie auf Requests ab. Befehle von Extensions, Prompt-Templates
/// und Skills (ListCommands) gehen als Prompt-Text "/name args".
public enum SlashCommands {
    struct Builtin: Sendable {
        var command: SlashCommand
        /// Die Requests, die die Session dafür annehmen muss.
        var requests: [String]
    }

    static let builtins: [Builtin] = [
        .init(command: .init(name: "compact", description: "Kontext zusammenfassen", origin: .pi, argumentHint: "[Anweisungen]"),
              requests: ["compact"]),
        .init(command: .init(name: "new", description: "Neue Session im selben Ordner", origin: .pi),
              requests: ["new_session"]),
        .init(command: .init(name: "model", description: "Modell wählen", origin: .pi, argumentHint: "[provider/id]"),
              requests: ["list_models", "set_model"]),
        .init(command: .init(name: "thinking", description: "Thinking-Stufe setzen", origin: .pi,
                             argumentHint: "off|minimal|low|medium|high|xhigh|max"),
              requests: ["set_thinking_level"]),
        .init(command: .init(name: "name", description: "Session umbenennen", origin: .pi, argumentHint: "<Name>"),
              requests: ["rename"]),
        .init(command: .init(name: "reload", description: "Extensions, Skills und Prompts neu laden", origin: .pi),
              requests: ["reload"]),
        .init(command: .init(name: "clone", description: "Session kopieren und dort weitermachen", origin: .pi),
              requests: ["clone"]),
        .init(command: .init(name: "resume", description: "Gespeicherte Session fortsetzen", origin: .pi),
              requests: ["list_past_sessions", "resume"]),
        .init(command: .init(name: "tree", description: "Zu einem anderen Zweig wechseln", origin: .pi),
              requests: ["list_tree", "navigate_tree"]),
        .init(command: .init(name: "fork", description: "Ab einer eigenen Nachricht abzweigen", origin: .pi),
              requests: ["fork"]),
        .init(command: .init(name: "stats", description: "Tokens, Kosten und Kontext", origin: .pi),
              requests: ["stats_request"]),
        .init(command: .init(name: "quit", description: "pi beenden", origin: .pi),
              requests: ["stop"]),
    ]

    /// Alle Befehle, die die Session gerade annimmt: pis eigene, soweit sie
    /// die Requests nimmt, dann die aus ListCommands (nil: unbekannt).
    public static func available(remote: [SlashCommand]?, takes: (String) -> Bool) -> [SlashCommand] {
        let own = builtins.filter { $0.requests.allSatisfy(takes) }.map(\.command)
        let ownNames = Set(own.map { $0.name.lowercased() })
        return own + (remote ?? []).filter { !ownNames.contains($0.name.lowercased()) }
    }

    /// Der Befehlsname am Anfang der Eingabe, solange noch kein Leerzeichen
    /// folgt: dann zeigt die Liste Vorschläge. nil, wenn keiner getippt wird.
    public static func typedName(_ input: String) -> String? {
        guard input.hasPrefix("/") else { return nil }
        let rest = input.dropFirst()
        guard !rest.contains(where: \.isWhitespace) else { return nil }
        guard rest.allSatisfy(isNameCharacter) else { return nil }
        return String(rest)
    }

    /// Vorschläge für die Eingabe: Namen, die mit dem Getippten beginnen,
    /// zuerst, dann solche, die die Buchstaben in Reihenfolge enthalten.
    public static func suggestions(for input: String, in commands: [SlashCommand]) -> [SlashCommand] {
        guard let typed = typedName(input)?.lowercased() else { return [] }
        if typed.isEmpty { return commands }
        var prefix: [SlashCommand] = [], word: [SlashCommand] = [], fuzzy: [SlashCommand] = []
        for c in commands {
            let name = c.name.lowercased()
            if name.hasPrefix(typed) {
                prefix.append(c)
            } else if name.split(whereSeparator: { ":-_".contains($0) }).contains(where: { $0.hasPrefix(typed) }) {
                word.append(c)
            } else if isSubsequence(typed, of: name) {
                fuzzy.append(c)
            }
        }
        // Ein vollständig getippter Name braucht keinen Vorschlag mehr.
        if prefix.count == 1, word.isEmpty, fuzzy.isEmpty, prefix[0].name.lowercased() == typed,
           prefix[0].argumentHint.isEmpty {
            return []
        }
        return prefix + word + fuzzy
    }

    /// Liest eine Eingabe. Was nicht mit "/name" beginnt, ist Text; ebenso
    /// ein Pfad wie "/Users/…". Unbekannte Befehle werden abgelehnt, sobald
    /// die Befehle der Session bekannt sind (`remote` nicht nil).
    public static func parse(_ input: String, remote: [SlashCommand]?, takes: (String) -> Bool) -> SlashParse {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return .text }
        let body = trimmed.dropFirst()
        let nameEnd = body.firstIndex(where: \.isWhitespace) ?? body.endIndex
        let name = body[..<nameEnd]
        guard !name.isEmpty, name.allSatisfy(isNameCharacter) else { return .text }
        let args = body[nameEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = name.lowercased()

        if let builtin = builtins.first(where: { $0.command.name == lower }) {
            // Ohne Argument genügt fürs Modell-Sheet die Liste der Modelle.
            let needed = lower == "model" && args.isEmpty ? ["list_models"] : builtin.requests
            guard needed.allSatisfy(takes) else {
                return .refused("Diese Session kann /\(lower) nicht. Ist ihre pi-Extension aktuell?")
            }
            return builtinAction(lower, args)
        }
        if let remote {
            if let match = remote.first(where: { $0.name.lowercased() == lower }) {
                return .action(.prompt(args.isEmpty ? "/\(match.name)" : "/\(match.name) \(args)"))
            }
            return .refused("Unbekannter Befehl /\(name). Tippe / für die Liste.")
        }
        // Befehle der Session unbekannt (alte Extension): pi soll entscheiden.
        return .action(.prompt(trimmed))
    }

    private static func builtinAction(_ name: String, _ args: String) -> SlashParse {
        switch name {
        case "compact": return .action(.compact(instructions: args))
        case "new": return noArgs(name, args, .newSession)
        case "model": return .action(args.isEmpty ? .showModels : .setModel(query: args))
        case "thinking":
            guard let level = thinkingLevel(args) else {
                let names = ThinkingLevel.allCases.map(\.name).joined(separator: ", ")
                return .refused(args.isEmpty ? "Welche Stufe? \(names)" : "Unbekannte Stufe „\(args)“. Möglich: \(names)")
            }
            return .action(.thinking(level))
        case "name": return .action(args.isEmpty ? .showRename : .rename(args))
        case "reload": return noArgs(name, args, .reload)
        case "clone": return noArgs(name, args, .clone)
        case "resume": return noArgs(name, args, .showResume)
        case "tree": return noArgs(name, args, .showTree)
        case "fork": return .action(.forkHint)
        case "stats": return noArgs(name, args, .showStats)
        case "quit": return noArgs(name, args, .quit)
        default: return .text
        }
    }

    private static func noArgs(_ name: String, _ args: String, _ action: SlashAction) -> SlashParse {
        args.isEmpty ? .action(action) : .refused("/\(name) nimmt keine Argumente.")
    }

    /// Eine Thinking-Stufe aus ihrem pi-Namen oder der deutschen Bezeichnung.
    public static func thinkingLevel(_ raw: String) -> ThinkingLevel? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        return ThinkingLevel.allCases.first { $0.name == s || $0.label.lowercased() == s }
    }

    public enum ModelMatch: Equatable, Sendable {
        case unique(ModelChoice)
        case none
        case ambiguous([ModelChoice])
    }

    /// Das Modell zu "/model <query>": genau "provider/id", genau die ID
    /// oder der Anzeigename, sonst ein Teil davon, ohne Groß/Klein.
    public static func matchModel(_ query: String, in models: [ModelChoice]) -> ModelMatch {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return .none }
        func pick(_ hits: [ModelChoice]) -> ModelMatch? {
            switch hits.count {
            case 0: nil
            case 1: .unique(hits[0])
            default: .ambiguous(hits)
            }
        }
        let exact = models.filter { $0.id.lowercased() == q }
        if let m = pick(exact) { return m }
        let byID = models.filter { $0.model.id.lowercased() == q || $0.model.displayName.lowercased() == q }
        if let m = pick(byID) { return m }
        let partial = models.filter {
            $0.id.lowercased().contains(q) || $0.model.displayName.lowercased().contains(q)
        }
        return pick(partial) ?? .none
    }

    private static func isNameCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "-" || c == "_" || c == ":" || c == "."
    }

    private static func isSubsequence(_ needle: String, of hay: String) -> Bool {
        var it = hay.makeIterator()
        for c in needle {
            var found = false
            while let h = it.next() {
                if h == c { found = true; break }
            }
            if !found { return false }
        }
        return true
    }
}

extension ThinkingLevel {
    /// pis Name der Stufe ("off", "xhigh").
    public var name: String {
        switch self {
        case .off: "off"
        case .minimal: "minimal"
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        case .max: "max"
        }
    }
}
