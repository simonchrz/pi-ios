import Foundation
import PiProto

/// Ein Bild in einer Nachricht oder einem Tool-Ergebnis. `data` ist leer, wenn
/// pi es weggelassen hat, um im Frame-Limit zu bleiben.
public struct ChatImage: Equatable, Sendable, Hashable {
    public var mimeType: String
    public var data: Data
}

public struct ChatAttachment: Equatable, Sendable, Hashable {
    public var name: String
    public var mimeType: String
    public var size: UInt64
}

public struct ChatUsage: Equatable, Sendable {
    public var input: UInt64
    public var output: UInt64
    public var cacheRead: UInt64
    public var cacheWrite: UInt64
    /// US-Dollar, wie pi es meldet.
    public var cost: Double
}

public enum StopReason: String, Equatable, Sendable {
    case stop, length, toolUse, aborted, error, deferred
}

public struct ContentBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case text, thinking }
    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

extension [ContentBlock] {
    /// Der Antworttext ohne Gedanken, wie er beim Kopieren mitgeht:
    /// Markdown-Quelltext, Blöcke durch eine Leerzeile getrennt.
    public var answerText: String {
        filter { $0.kind == .text }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

public struct ToolOutcome: Equatable, Sendable {
    public var text: String
    public var isError: Bool
    public var durationMs: UInt32?
    public var exitCode: Int32?
    /// Unified Diff bei pis edit-Tool.
    public var diff: String
    public var images: [ChatImage]

    public init(text: String, isError: Bool, durationMs: UInt32? = nil, exitCode: Int32? = nil,
                diff: String = "", images: [ChatImage] = []) {
        self.text = text
        self.isError = isError
        self.durationMs = durationMs
        self.exitCode = exitCode
        self.diff = diff
        self.images = images
    }
}

public enum NotificationLevel: Equatable, Sendable { case info, warning, error }

/// Ein Eintrag im Chat, wie die App ihn zeigt. Ein Tool-Aufruf und sein
/// Ergebnis sind ein Eintrag.
public struct ChatItem: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case user(text: String, images: [ChatImage], attachments: [ChatAttachment], requestID: String?)
        case assistant(blocks: [ContentBlock], streaming: Bool, stop: StopReason?, error: String?, model: ModelRef?, usage: ChatUsage?)
        case tool(name: String, arguments: String, progress: String?, outcome: ToolOutcome?)
        case compaction(summary: String, tokensBefore: UInt64)
        case branchSummary(summary: String)
        case notification(level: NotificationLevel, text: String)
        case extensionMessage(type: String, text: String, images: [ChatImage])
    }

    /// Eindeutig im Chat; ein Eintrag, der sich ändert, behält sie.
    public let id: String
    /// pis Entry-ID, sobald pi den Eintrag gespeichert hat.
    public var entryID: String?
    /// Die Entry-ID der User-Nachricht, die den Turn begonnen hat.
    public var turnID: String
    public var at: Date
    public var content: Content

    /// Für Tests und die Suche: Einträge ohne Protokoll-Herkunft bauen.
    public init(id: String, entryID: String? = nil, turnID: String = "", at: Date = .now, content: Content) {
        self.id = id
        self.entryID = entryID
        self.turnID = turnID
        self.at = at
        self.content = content
    }

    public var isUser: Bool { if case .user = content { return true } else { return false } }

    /// Ob der Eintrag noch wächst: eine Antwort, die gerade kommt, oder ein
    /// Tool-Aufruf ohne Ergebnis.
    public var isStreaming: Bool {
        switch content {
        case .assistant(_, let streaming, _, _, _, _): streaming
        case .tool(_, _, _, let outcome): outcome == nil
        default: false
        }
    }

    /// Vergleich für die Ansicht: ForEach und `.equatable()` bewerten bei
    /// jedem Delta alle sichtbaren Zeilen neu — auch die fertigen. Fertige
    /// Einträge ändern sich nach dem Erzeugen nicht (pi trägt höchstens die
    /// entryID nach), daher genügen hier ID, entryID, turnID und Zeitpunkt.
    /// Der frühere tiefe Vergleich von Texten, Blöcken und Bildern kostete
    /// im Time Profiler Sekunden Main-Thread-Zeit (Zeichenscan und
    /// materialisierte Kopien je Zeile und Delta). Läuft noch etwas — eine
    /// Antwort, die kommt, oder ein Aufruf ohne Ergebnis — ändert sich der
    /// Eintrag bei jedem Schritt; dann wird der Inhalt verglichen. Das ist
    /// eine Zeile, nicht vierzig.
    public static func == (lhs: ChatItem, rhs: ChatItem) -> Bool {
        guard lhs.id == rhs.id, lhs.entryID == rhs.entryID,
              lhs.turnID == rhs.turnID, lhs.at == rhs.at else { return false }
        if lhs.isStreaming || rhs.isStreaming { return lhs.content == rhs.content }
        return true
    }
}

/// Was andere pi-Extensions rund um pis Eingabe zeigen (Widgets, Status-Texte).
public struct ExtensionUI: Equatable, Sendable {
    public struct Widget: Equatable, Sendable, Identifiable {
        public var key: String
        public var lines: [String]
        public var belowEditor: Bool
        public var id: String { key }
    }

    public struct Status: Equatable, Sendable, Identifiable {
        public var key: String
        public var text: String
        public var id: String { key }
    }

    public var widgets: [Widget]
    public var statuses: [Status]

    init?(_ ui: Pirc_V1alpha1_ExtensionUi) {
        guard !ui.widgets.isEmpty || !ui.statuses.isEmpty else { return nil }
        widgets = ui.widgets.map { Widget(key: $0.key, lines: $0.lines, belowEditor: $0.belowEditor) }
        statuses = ui.statuses.map { Status(key: $0.key, text: $0.text) }
    }
}

/// Der Chat einer Session: Einträge aus der History und den Live-Events.
/// Reine Werte-Logik, damit sie ohne Relay testbar ist.
public struct Chat: Equatable, Sendable {
    /// So viele Einträge hält ein Chat höchstens; ältere fallen weg.
    public static let limit = 1000

    public private(set) var items: [ChatItem] = []
    /// Ältere Einträge fehlen (History gekürzt oder Limit erreicht).
    public internal(set) var truncated = false
    /// Ob sich ältere Einträge nachladen lassen: Es fehlen welche, und der
    /// Chat ist noch unter seinem Limit.
    public var canLoadOlder: Bool { truncated && items.count < Self.limit }
    /// Die History wird gerade geholt.
    public internal(set) var loading = true
    public internal(set) var extensionUI: ExtensionUI?

    /// Nummeriert Einträge ohne eigene ID.
    private var unsaved = 0

    public init() {}

    /// Die letzte gespeicherte Entry-ID, für HistoryRequest.after_entry_id.
    var lastEntryID: String? { items.last(where: { $0.entryID != nil })?.entryID }

    // MARK: - History

    /// Übernimmt eine History. `after`: die Entry-ID, nach der gefragt wurde;
    /// bei `from_entry` bleibt der Chat bis dahin und die Einträge werden angehängt.
    mutating func apply(history h: History, after: String?) {
        if h.fromEntry, let after, let at = items.lastIndex(where: { $0.entryID == after }) {
            items.removeSubrange((at + 1)...)
        } else {
            items = []
            truncated = h.truncated
        }
        for item in h.items { apply(item) }
        extensionUI = h.hasExtensionUi ? ExtensionUI(h.extensionUi) : nil
        loading = false
    }

    /// Lokale Platzhalter werden erst nach dem History-Aufbau vom aktuellen
    /// Chat übernommen; eine alte Momentaufnahme darf sie nicht wiederbeleben.
    mutating func removeLocalPendingForHistory() {
        items.removeAll { $0.entryID == nil && $0.id.hasPrefix("r-") }
    }

    /// Übernimmt einen abseits des MainActors aufgebauten Verlauf.
    /// Lokale, noch nicht bestätigte Prompts können sich inzwischen geändert
    /// haben. Nur diejenigen aus dem JETZIGEN Chat behalten, die der Verlauf
    /// nicht schon mit derselben request_id bestätigt.
    mutating func installHistory(_ history: Chat) {
        let pending = items.filter { $0.entryID == nil && $0.id.hasPrefix("r-") }
        self = history
        let confirmed = Set(items.compactMap { item -> String? in
            guard case .user(_, _, _, let requestID) = item.content else { return nil }
            return requestID
        })
        for item in pending {
            let requestID = String(item.id.dropFirst(2))
            if !confirmed.contains(requestID) { upsert(item) }
        }
    }

    // MARK: - Live

    mutating func apply(_ it: ConversationItem) {
        let at = it.at.dateOrNil ?? Date()
        let entry = it.entryID.isEmpty ? nil : it.entryID
        func make(_ id: String, _ content: ChatItem.Content) -> ChatItem {
            ChatItem(id: id, entryID: entry, turnID: it.turnID, at: at, content: content)
        }
        func fallbackID(_ prefix: String) -> String {
            if let entry { return "e-\(entry)" }
            unsaved += 1
            return "\(prefix)-\(unsaved)"
        }

        let item: ChatItem
        switch it.body {
        case .userMessage(let m):
            let id = entry.map { "e-\($0)" } ?? (m.requestID.isEmpty ? fallbackID("u") : "r-\(m.requestID)")
            item = make(id, .user(
                text: m.text,
                images: m.images.map(ChatImage.init),
                attachments: m.attachments.map(ChatAttachment.init),
                requestID: m.requestID.isEmpty ? nil : m.requestID
            ))
            // pis eigene Kopie einer von hier gesendeten Nachricht ersetzt
            // den Platzhalter mit der request_id.
            if !m.requestID.isEmpty, entry != nil, let i = items.lastIndex(where: { $0.id == "r-\(m.requestID)" }) {
                items[i] = item
                return
            }
        case .assistantMessage(let m):
            let id = m.messageID.isEmpty ? fallbackID("a") : m.messageID
            item = make(id, .assistant(
                blocks: m.content.compactMap(ContentBlock.init),
                streaming: false,
                stop: StopReason(m.stopReason),
                error: m.errorMessage.isEmpty ? nil : m.errorMessage,
                model: m.hasModel ? ModelRef(m.model) : nil,
                usage: m.hasUsage ? ChatUsage(m.usage) : nil
            ))
        case .toolCall(let c):
            var name = c.toolName, args = c.argumentsJson, outcome: ToolOutcome?
            // Ein Ergebnis, das vor seinem Aufruf kam, bleibt erhalten.
            if let i = items.lastIndex(where: { $0.id == c.toolCallID }),
               case .tool(let n, let a, _, let o) = items[i].content {
                if name.isEmpty { name = n }
                if args.isEmpty { args = a }
                outcome = o
            }
            item = make(c.toolCallID, .tool(name: name, arguments: args, progress: nil, outcome: outcome))
        case .toolResult(let r):
            let outcome = ToolOutcome(r)
            if let i = items.lastIndex(where: { $0.id == r.toolCallID }),
               case .tool(let name, let args, _, _) = items[i].content {
                var updated = items[i]
                updated.content = .tool(name: name, arguments: args, progress: nil, outcome: outcome)
                if updated.entryID == nil { updated.entryID = entry }
                items[i] = updated
                return
            }
            item = make(r.toolCallID, .tool(name: "", arguments: "", progress: nil, outcome: outcome))
        case .compaction(let c):
            item = make(fallbackID("c"), .compaction(summary: c.summary, tokensBefore: c.tokensBefore))
        case .branchSummary(let b):
            item = make(fallbackID("b"), .branchSummary(summary: b.summary))
        case .notification(let n):
            item = make("n-\(n.id)", .notification(level: NotificationLevel(n.level), text: n.text))
        case .extensionMessage(let x):
            item = make(fallbackID("x"), .extensionMessage(type: x.type, text: x.text, images: x.images.map(ChatImage.init)))
        case nil:
            return
        }
        upsert(item)
    }

    /// Ein Stück einer Antwort, die pi noch schreibt.
    mutating func apply(delta d: Pirc_V1alpha1_AssistantDelta, at: Date) {
        let kind: ContentBlock.Kind
        let text: String
        switch d.body {
        case .text(let t): kind = .text; text = t
        case .thinking(let t): kind = .thinking; text = t
        case nil: return
        }
        let index = Int(d.blockIndex)
        var blocks: [ContentBlock] = []
        var base = ChatItem(id: d.messageID, entryID: nil, turnID: d.turnID, at: at,
                            content: .assistant(blocks: [], streaming: true, stop: nil, error: nil, model: nil, usage: nil))
        if let i = items.lastIndex(where: { $0.id == d.messageID }) {
            base = items[i]
            if case .assistant(let b, let streaming, _, _, _, _) = base.content {
                // Kommt ein Delta nach der fertigen Nachricht, gilt die fertige.
                guard streaming else { return }
                blocks = b
            }
        }
        while blocks.count <= index { blocks.append(ContentBlock(kind: kind, text: "")) }
        blocks[index] = ContentBlock(kind: kind, text: blocks[index].text + text)
        base.content = .assistant(blocks: blocks, streaming: true, stop: nil, error: nil, model: nil, usage: nil)
        upsert(base)
    }

    /// Die bisherige Ausgabe eines laufenden Tools.
    mutating func apply(progress p: Pirc_V1alpha1_ToolProgress) {
        guard let i = items.lastIndex(where: { $0.id == p.toolCallID }),
              case .tool(let name, let args, _, let outcome) = items[i].content,
              outcome == nil
        else { return }
        items[i].content = .tool(name: name, arguments: args, progress: p.text, outcome: nil)
    }

    mutating func apply(extensionUI ui: Pirc_V1alpha1_ExtensionUi) {
        extensionUI = ExtensionUI(ui)
    }

    /// Ein lokaler Platzhalter für einen gerade gesendeten Prompt, bis pi ihn bestätigt.
    mutating func addPending(text: String, images: [ChatImage] = [], attachments: [ChatAttachment] = [], requestID: String) {
        upsert(ChatItem(id: "r-\(requestID)", entryID: nil, turnID: "", at: Date(),
                        content: .user(text: text, images: images, attachments: attachments, requestID: requestID)))
    }

    mutating func removePending(requestID: String) {
        items.removeAll { $0.id == "r-\(requestID)" && $0.entryID == nil }
    }

    /// Hängt an oder ersetzt den Eintrag mit derselben ID.
    private mutating func upsert(_ item: ChatItem) {
        if let i = items.lastIndex(where: { $0.id == item.id }) {
            items[i] = item
        } else {
            items.append(item)
            if items.count > Self.limit {
                items.removeFirst(items.count - Self.limit)
                truncated = true
            }
        }
    }
}

// MARK: - Umwandlungen aus dem Protokoll

public struct ModelRef: Equatable, Sendable, Hashable {
    public var provider: String
    public var id: String
    /// pis Anzeigename; leer, wenn pi keinen hat.
    public var name: String

    public var displayName: String { name.isEmpty ? id : name }

    /// Dasselbe Modell, unabhängig vom Anzeigenamen.
    public func sameModel(as other: ModelRef) -> Bool { provider == other.provider && id == other.id }

    public init(provider: String, id: String, name: String = "") {
        self.provider = provider
        self.id = id
        self.name = name
    }

    init(_ m: Pirc_V1alpha1_Model) {
        provider = m.provider
        id = m.id
        name = m.name
    }

    var proto: Pirc_V1alpha1_Model {
        var m = Pirc_V1alpha1_Model()
        m.provider = provider
        m.id = id
        return m
    }
}

extension ChatImage {
    init(_ i: Pirc_V1alpha1_Image) { self.init(mimeType: i.mimeType, data: i.data) }
}

extension ChatAttachment {
    init(_ a: Pirc_V1alpha1_Attachment) { self.init(name: a.name, mimeType: a.mimeType, size: a.size) }
}

extension ChatUsage {
    init(_ u: Pirc_V1alpha1_Usage) {
        self.init(input: u.inputTokens, output: u.outputTokens, cacheRead: u.cacheReadTokens,
                  cacheWrite: u.cacheWriteTokens, cost: u.cost)
    }
}

extension ContentBlock {
    init?(_ c: Pirc_V1alpha1_ContentBlock) {
        switch c.body {
        case .text(let t): self.init(kind: .text, text: t)
        case .thinking(let t): self.init(kind: .thinking, text: t)
        case nil: return nil
        }
    }
}

extension StopReason {
    init?(_ r: Pirc_V1alpha1_StopReason) {
        switch r.rawValue {
        case 1: self = .stop
        case 2: self = .length
        case 3: self = .toolUse
        case 4: self = .aborted
        case 5: self = .error
        case 6: self = .deferred
        default: return nil
        }
    }
}

extension NotificationLevel {
    init(_ l: Pirc_V1alpha1_NotificationLevel) {
        switch l.rawValue {
        case 2: self = .warning
        case 3: self = .error
        default: self = .info
        }
    }
}

extension ToolOutcome {
    init(_ r: Pirc_V1alpha1_ToolResult) {
        self.init(
            text: r.text,
            isError: r.isError,
            durationMs: r.hasDurationMs ? r.durationMs : nil,
            exitCode: r.hasExitCode ? r.exitCode : nil,
            diff: r.diff,
            images: r.images.map(ChatImage.init)
        )
    }
}
