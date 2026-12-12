import Foundation

/// Worauf ein laufender bash-Aufruf wartet, wenn er nur wartet: auf die CI
/// eines PRs (`gh pr checks`, `gh run watch`, Schleifen um `gh pr view` mit
/// statusCheckRollup oder `gh api …/check-runs`), auf etwas anderes in einer
/// Schleife mit `sleep`, oder auf ein einzelnes `sleep`. Statt des
/// abgeschnittenen Befehls zeigt die App dann `label`.
///
/// Erkannt wird am Befehlstext, ohne ihn auszuführen oder vollständig zu
/// parsen: Trenner (`;`, `&&`, `|`, `$(` …) teilen ihn in Abschnitte, jeder
/// Abschnitt wird für sich angesehen.
public struct WaitActivity: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Auf GitHub-Checks oder einen Actions-Lauf.
        case ci
        /// Eine Schleife, die mit `sleep` immer wieder nachsieht.
        case poll
        /// Ein einzelnes `sleep`.
        case sleep
    }

    public var kind: Kind
    public var pr: Int?
    /// ID eines Actions-Laufs (`gh run watch 123`).
    public var run: String?
    /// Sekunden zwischen zwei Abfragen; bei `.sleep` die ganze Wartezeit.
    public var seconds: Int?

    public init(kind: Kind, pr: Int? = nil, run: String? = nil, seconds: Int? = nil) {
        self.kind = kind
        self.pr = pr
        self.run = run
        self.seconds = seconds
    }

    /// „Wartet auf CI · PR 890 · alle 30 s“.
    public var label: String {
        switch kind {
        case .ci:
            var parts = ["Wartet auf CI"]
            if let pr { parts.append("PR \(pr)") } else if let run { parts.append("Lauf \(run)") }
            if let seconds { parts.append("alle \(seconds) s") }
            return parts.joined(separator: " · ")
        case .poll:
            return seconds.map { "Wartet · alle \($0) s" } ?? "Wartet"
        case .sleep:
            return seconds.map { "Wartet \($0) s" } ?? "Wartet"
        }
    }

    /// Für einen Tool-Aufruf von pi: nur `bash`, Befehl aus `command`.
    public static func detect(tool name: String, arguments: String) -> WaitActivity? {
        guard name.lowercased() == "bash",
              let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = object["command"] as? String
        else { return nil }
        return detect(command: command)
    }

    public static func detect(command: String) -> WaitActivity? {
        let segments = Self.segments(command)
        var ci: WaitActivity?
        var loop = false
        var sleep: Int?
        for var tokens in segments {
            // Schlüsselwörter vor dem eigentlichen Befehl: `while gh …`, `do sleep 30`.
            while let first = tokens.first, Self.prefixWords.contains(first) {
                if Self.loopWords.contains(first) { loop = true }
                tokens.removeFirst()
            }
            guard let first = tokens.first else { continue }
            if first == "sleep", tokens.count > 1, let s = Self.seconds(tokens[1]) {
                sleep = sleep ?? s
            } else if first == "gh", ci == nil {
                ci = Self.github(Array(tokens.dropFirst()))
            }
        }
        if var ci {
            if ci.seconds == nil, loop { ci.seconds = sleep }
            return ci
        }
        if loop, let sleep { return WaitActivity(kind: .poll, seconds: sleep) }
        // Nur ein `sleep N`, sonst nichts.
        if let sleep, segments.count == 1 { return WaitActivity(kind: .sleep, seconds: sleep) }
        return nil
    }

    // MARK: Intern

    static let loopWords: Set<String> = ["while", "until", "for"]
    static let prefixWords: Set<String> = loopWords.union(["do", "then", "else", "if", "!", "time", "{", "}"])
    /// gh-Schalter, denen ein Wert folgt.
    static let valueFlags: Set<String> = ["--interval", "-i", "--repo", "-R", "--json", "-q", "--jq",
                                          "-t", "--template", "-b", "--branch", "-w", "--workflow"]

    /// Abschnitte zwischen Shell-Trennern, als Wörter ohne Anführungszeichen.
    static func segments(_ command: String) -> [[String]] {
        var text = command
        for separator in ["$(", "&&", "||", ";", "|", "&", "\n", "(", ")", "`"] {
            text = text.replacingOccurrences(of: separator, with: "\u{0}")
        }
        text = text.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
        return text.split(separator: "\u{0}").map { segment in
            segment.split(whereSeparator: \.isWhitespace).map(String.init)
                // Zuweisungen vor dem Befehl (`out=…`, `FOO=1 gh …`).
                .drop(while: { $0.contains("=") && !$0.hasPrefix("-") })
                .map { $0 }
        }.filter { !$0.isEmpty }
    }

    /// `gh …` ohne das `gh`.
    static func github(_ args: [String]) -> WaitActivity? {
        guard args.count >= 2 else { return nil }
        let rest = Array(args.dropFirst(2))
        switch (args[0], args[1]) {
        case ("pr", "checks"):
            return WaitActivity(kind: .ci, pr: positional(rest).flatMap(prNumber), seconds: interval(rest))
        case ("pr", "view") where rest.contains(where: { $0.contains("statusCheckRollup") }):
            return WaitActivity(kind: .ci, pr: positional(rest).flatMap(prNumber))
        case ("run", "watch"):
            return WaitActivity(kind: .ci, run: positional(rest).flatMap(runID), seconds: interval(rest))
        case ("run", "view"):
            return WaitActivity(kind: .ci, run: positional(rest).flatMap(runID))
        case ("run", "list"):
            return WaitActivity(kind: .ci)
        case ("api", _):
            let ciPaths = ["check-runs", "check-suites", "actions/runs", "/status"]
            guard args.contains(where: { arg in ciPaths.contains { arg.contains($0) } }) else { return nil }
            return WaitActivity(kind: .ci, pr: args.compactMap(prFromURL).first)
        default:
            return nil
        }
    }

    /// Das erste Argument, das kein Schalter, Wert eines Schalters oder
    /// eine Umleitung ist.
    static func positional(_ args: [String]) -> String? {
        var skip = false
        for arg in args {
            if skip { skip = false; continue }
            if arg.contains(">") || arg.contains("<") { continue }
            if arg.hasPrefix("-") {
                if valueFlags.contains(arg) { skip = true }
                continue
            }
            return arg
        }
        return nil
    }

    static func interval(_ args: [String]) -> Int? {
        for (i, arg) in args.enumerated() {
            if (arg == "--interval" || arg == "-i"), i + 1 < args.count { return seconds(args[i + 1]) }
            if arg.hasPrefix("--interval=") { return seconds(String(arg.dropFirst("--interval=".count))) }
        }
        return nil
    }

    /// `890`, `#890` oder eine PR-URL.
    static func prNumber(_ arg: String) -> Int? {
        if let n = Int(arg.hasPrefix("#") ? String(arg.dropFirst()) : arg), n > 0 { return n }
        return prFromURL(arg)
    }

    static func prFromURL(_ arg: String) -> Int? {
        for marker in ["/pull/", "/pulls/"] {
            guard let range = arg.range(of: marker) else { continue }
            let digits = arg[range.upperBound...].prefix(while: \.isNumber)
            if let n = Int(digits), n > 0 { return n }
        }
        return nil
    }

    static func runID(_ arg: String) -> String? {
        !arg.isEmpty && arg.allSatisfy(\.isNumber) ? arg : nil
    }

    /// `30`, `30s`, `2m`; Bruchteile werden abgerundet, 0 gilt nicht.
    static func seconds(_ text: String) -> Int? {
        var value = text, factor = 1.0
        if value.hasSuffix("s") { value.removeLast() } else if value.hasSuffix("m") { value.removeLast(); factor = 60 }
        guard let n = Double(value), n > 0 else { return nil }
        return max(1, Int(n * factor))
    }
}

/// Die letzte sichtbare Zeile einer Tool-Ausgabe für die zugeklappte Zeile:
/// ohne ANSI-Farben, nach dem letzten Wagenrücklauf (Fortschrittsbalken
/// überschreiben sich so), leere Zeilen übersprungen.
public enum ToolOutputLine {
    public static func last(in text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        // Rückwärts scannen und nur die Kandidaten-Zeile(n) sammeln: Ein
        // ganzer Split über gesprächige Ausgaben (Megabyte, zehntausende
        // Zeilen) ist für diese eine Zeile vergeudete Arbeit — aufgerufen
        // wird das bei jedem Fortschrittsschritt eines laufenden Aufrufs.
        // Trenner bleiben alle Zeilenenden (`isNewline`, also auch `\r`):
        // Was ein Fortschrittsbalken überschreibt, ist so eine eigene,
        // frühere Zeile.
        var candidate: [Character] = [] // verkehrt herum, von hinten gelesen
        var end = text.endIndex
        while end > text.startIndex {
            let previous = text.index(before: end)
            let character = text[previous]
            if character.isNewline {
                if let line = clean(candidate) { return line }
                candidate.removeAll(keepingCapacity: true)
            } else {
                candidate.append(character)
            }
            end = previous
        }
        return clean(candidate)
    }

    /// Eine Sammel-Zeile auswerten: ANSI und Leerraum raus; leer heißt
    /// „weiter zurückscannen“.
    private static func clean(_ reversedLine: [Character]) -> String? {
        guard !reversedLine.isEmpty else { return nil }
        let clean = stripANSI(String(reversedLine.reversed()))
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : clean
    }

    /// Entfernt CSI-Folgen wie `ESC[1;32m`.
    static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        var out = ""
        var iterator = text.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            guard scalar == "\u{1B}" else { out.unicodeScalars.append(scalar); continue }
            guard let next = iterator.next() else { break }
            guard next == "[" else { continue }
            // Parameter bis zum Schlussbuchstaben überspringen.
            while let c = iterator.next(), !(c.value >= 0x40 && c.value <= 0x7E) {}
        }
        return out
    }
}

extension Chat {
    /// Worauf der gerade laufende Tool-Aufruf wartet; nil, wenn der letzte
    /// Tool-Aufruf fertig ist oder nicht nur wartet.
    public var runningWait: WaitActivity? {
        for item in items.reversed() {
            guard case .tool(let name, let arguments, _, let outcome) = item.content else { continue }
            guard outcome == nil else { return nil }
            return WaitActivity.detect(tool: name, arguments: arguments)
        }
        return nil
    }
}
