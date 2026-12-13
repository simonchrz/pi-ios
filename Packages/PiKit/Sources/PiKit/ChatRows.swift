import Foundation

/// Eine Zeile im Chatverlauf: ein einzelner Eintrag oder mehrere Tool-Aufrufe
/// einer Arbeit, eingeklappt zu einer Gruppe („12 Befehle ausgeführt“).
public enum ChatRow: Identifiable, Equatable, Sendable {
    case item(ChatItem)
    case toolGroup([ChatItem])

    /// Eine Gruppe heißt nach ihrem ersten Eintrag; so bleibt sie dieselbe
    /// Zeile, während hinten Aufrufe dazukommen.
    public var id: String {
        switch self {
        case .item(let item): item.id
        case .toolGroup(let items): "group-\(items.first?.id ?? "")"
        }
    }

    /// Die Einträge als Zeilen. Aufeinanderfolgende Tool-Aufrufe ab zwei
    /// werden eine Gruppe; Gedanken dazwischen und Erzähltext, auf den
    /// weitere Aufrufe folgen, gehören dazu. Fragebögen
    /// (`QuestionnaireCall`) stehen immer allein und trennen Gruppen. Läuft die Arbeit (`working`),
    /// steht der gerade laufende Aufruf als eigene Zeile hinter der Gruppe.
    public static func rows(of items: [ChatItem], working: Bool) -> [ChatRow] {
        var out: [ChatRow] = []
        var group: [ChatItem] = []

        /// `atEnd`: die letzte Gruppe des Verlaufs. Nur dort kann ein Aufruf
        /// noch laufen; ein offener Aufruf weiter oben (abgebrochen, ohne
        /// Ergebnis) bleibt in seiner Gruppe.
        func flush(atEnd: Bool = false) {
            defer { group = [] }
            var tools = group
            let calls = tools.reduce(0) { n, item in
                if case .tool = item.content { n + 1 } else { n }
            }
            var running: ChatItem?
            if working, atEnd, let last = tools.last,
               case .tool(_, _, _, let outcome) = last.content, outcome == nil {
                running = tools.removeLast()
            }
            // Mit laufendem Aufruf braucht die Gruppe zwei fertige davor.
            if calls >= (running == nil ? 2 : 3) {
                out.append(.toolGroup(tools))
            } else {
                for item in tools { out.append(.item(item)) }
            }
            if let running { out.append(.item(running)) }
        }

        for (index, item) in items.enumerated() {
            switch item.content {
            case .tool(let name, _, _, _) where QuestionnaireCall.isQuestionnaire(tool: name):
                // Ein Fragebogen ist Gespräch mit Simon, keine Arbeit: eigene
                // Zeile, nie eingeklappt in eine Gruppe.
                flush()
                out.append(.item(item))
            case .tool:
                group.append(item)
            case .assistant(let blocks, _, _, _, _, _) where isThinkingOnly(blocks):
                // Zwischen zwei Tools stört der Gedanke nichts.
                group.append(item)
            case .assistant(_, _, _, let error, _, _):
                // Erzähltext („Ich schaue mir das an…“) gehört in die
                // laufende Gruppe, sobald weiter Tool-Aufrufe folgen.
                // Sonst steht er allein und beendet die Arbeit. Ein Fehler
                // bleibt immer sichtbar.
                if error == nil, !group.isEmpty, hasToolAhead(items, after: index) {
                    group.append(item)
                } else {
                    flush()
                    out.append(.item(item))
                }
            default:
                flush()
                out.append(.item(item))
            }
        }
        flush(atEnd: true)
        return out
    }

    /// Was die Arbeitszeile unter dem Verlauf zeigt; nil, wenn keine
    /// nötig ist. Entscheidend ist die letzte sichtbare Zeile, nicht der
    /// letzte Eintrag: Ein Gedanke, der gerade entsteht, steckt zugeklappt
    /// in der Tool-Gruppe. Ohne Arbeitszeile stünde dann unten nichts, was
    /// sich bewegt, und der Verlauf schrumpft um die Zeile, die eben noch
    /// dort stand.
    public static func activity(of rows: [ChatRow], working: Bool, compacting: Bool) -> Activity? {
        guard working else { return nil }
        switch rows.last {
        case .item(let item) where item.isStreaming:
            // Antwort oder laufender Aufruf zeigen selbst, dass es weitergeht.
            return nil
        case _ where compacting:
            return .compacting
        case .toolGroup(let items) where items.last?.isStreaming == true:
            return .thinking
        default:
            return .working
        }
    }

    /// Die Arbeitszeile unter dem Verlauf.
    public enum Activity: Equatable, Sendable {
        case working, thinking, compacting
    }

    /// Die ID der Zeile, in der der Eintrag steckt; Gruppen zählen als
    /// eine Zeile.
    public static func rowID(for itemID: String, in items: [ChatItem], working: Bool) -> String? {
        rows(of: items, working: working).first { row in
            switch row {
            case .item(let item): item.id == itemID
            case .toolGroup(let group): group.contains { $0.id == itemID }
            }
        }?.id
    }

    /// Was das Sheet einer Tool-Gruppe zeigt: die Einträge der Gruppe mit
    /// dieser Zeilen-ID, und solange gearbeitet wird auch den laufenden
    /// Aufruf, der als eigene Zeile direkt dahinter steht (`rows`). Das
    /// Sheet bleibt so offen und wächst mit, während hinten Aufrufe
    /// dazukommen; die ID ändert sich dabei nicht. nil, wenn es die Gruppe
    /// nicht (mehr) gibt, etwa nach dem Kompaktieren.
    public static func sheetItems(groupID: String, in items: [ChatItem], working: Bool) -> [ChatItem]? {
        let all = rows(of: items, working: working)
        guard let index = all.firstIndex(where: { $0.id == groupID }),
              case .toolGroup(var group) = all[index] else { return nil }
        if working, index + 1 == all.count - 1, case .item(let next) = all[index + 1],
           case .tool(let name, _, _, nil) = next.content, !QuestionnaireCall.isQuestionnaire(tool: name) {
            group.append(next)
        }
        return group
    }

    /// Ob hinter `index` noch ein Tool-Aufruf folgt (Gedanken zählen nicht,
    /// Fragebögen beenden die Suche).
    private static func hasToolAhead(_ items: [ChatItem], after index: Int) -> Bool {
        for item in items.dropFirst(index + 1) {
            switch item.content {
            case .tool(let name, _, _, _):
                // Ein Fragebogen ist keine weitere Arbeit.
                return !QuestionnaireCall.isQuestionnaire(tool: name)
            case .assistant(let blocks, _, _, _, _, _) where isThinkingOnly(blocks):
                continue
            default:
                return false
            }
        }
        return false
    }

    /// Ob ein Assistenz-Eintrag nur Gedankenblöcke (kein Antworttext) trägt.
    private static func isThinkingOnly(_ blocks: [ContentBlock]) -> Bool {
        !blocks.isEmpty && blocks.allSatisfy { $0.kind == .thinking }
    }
}
