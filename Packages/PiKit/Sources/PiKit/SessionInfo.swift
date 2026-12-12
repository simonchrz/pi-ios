import Foundation
import PiProto

public enum ThinkingLevel: Int, CaseIterable, Identifiable, Sendable {
    case off = 1, minimal, low, medium, high, xhigh, max

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .off: "Aus"
        case .minimal: "Minimal"
        case .low: "Niedrig"
        case .medium: "Mittel"
        case .high: "Hoch"
        case .xhigh: "Sehr hoch"
        case .max: "Maximum"
        }
    }

    var proto: Pirc_V1alpha1_ThinkingLevel { .init(rawValue: rawValue) ?? .init() }
}

/// Eine Antwortoption eines Fragebogens (QuestionnaireItem.options).
public struct QuestionnaireOptionInfo: Equatable, Sendable {
    public var label: String
    public var detail: String
}

/// Eine Frage eines Fragebogens (Question.items).
public struct QuestionnaireItemInfo: Equatable, Sendable, Identifiable {
    public var id: Int
    /// Kurzes Label für die Frage.
    public var header: String
    public var question: String
    public var options: [QuestionnaireOptionInfo]
    /// Mehrere Antworten erlaubt.
    public var multiSelect: Bool
}

/// Eine Frage, die eine Extension in pis Terminal zeigt und auf die Person wartet.
public struct SessionQuestion: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case select, confirm, input, editor, custom, questionnaire, unknown }

    public var id: String
    public var kind: Kind
    public var title: String
    public var message: String
    public var options: [String]
    public var placeholder: String
    /// Die Fragen eines Fragebogens, in ihrer Reihenfolge; sonst leer.
    public var items: [QuestionnaireItemInfo]
    /// Ob die App sie beantworten kann (sonst nur im Terminal).
    public var answerable: Bool

    init(_ q: Pirc_V1alpha1_Question) {
        id = q.id
        kind = switch q.kind.rawValue {
        case 1: .select
        case 2: .confirm
        case 3: .input
        case 4: .editor
        case 5: .custom
        case 6: .questionnaire
        default: .unknown
        }
        title = q.title
        message = q.message
        options = q.options
        placeholder = q.placeholder
        items = q.items.enumerated().map { i, item in
            QuestionnaireItemInfo(
                id: i,
                header: item.header,
                question: item.question,
                options: item.options.map { QuestionnaireOptionInfo(label: $0.label, detail: $0.description_p) },
                multiSelect: item.multiSelect
            )
        }
        answerable = q.answerable
    }
}

public enum NoticeKind: Equatable, Sendable { case finished, failed, question }

/// Eine neue Notice einer Session, wie der Client sie meldet.
public struct NoticeEvent: Equatable, Sendable {
    public var sessionID: String
    public var number: UInt64
    public var kind: NoticeKind
}

public struct SessionNotice: Equatable, Sendable {
    public var number: UInt64
    public var kind: NoticeKind
    public var text: String
}

/// Die letzte Nachricht einer Session, wie die Extension sie für Listen
/// kürzt (LatestMessage, ab Extension 0.5.2): erste Zeile mit Text, ohne
/// gängige Markdown-Zeichen, höchstens 160 Zeichen.
public struct SessionLatestMessage: Equatable, Sendable {
    /// Von Simon geschrieben; sonst pis Antwort.
    public var fromUser: Bool
    public var text: String
    public var at: Date?

    /// Eine fehlgeschlagene Antwort beginnt mit "⚠ " und dem Fehler.
    public var failed: Bool { !fromUser && text.hasPrefix("⚠") }
}

/// Die zweite Zeile einer Session in der Liste.
public struct SessionPreview: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        case normal
        case failed
        /// pi wartet auf eine Antwort.
        case question
    }

    public var text: String
    public var fromUser: Bool
    public var style: Style
    public var at: Date?
}

/// Was die App über eine laufende pi-Session weiß: aus ihrer Ankündigung
/// (SessionAnnouncement) und dem Eintrag des Relays.
public struct SessionInfo: Identifiable, Equatable, Sendable {
    /// Der pi-Prozess: Host und Instanz. Bleibt gleich, wenn der Prozess die
    /// Session wechselt (/new, /resume, /fork); dann beginnt der Chat neu.
    public let id: String
    /// pis Session-ID.
    public var sessionID: String
    public var hostLabel: String
    public var hostname: String
    public var name: String
    public var firstPrompt: String
    public var cwd: String
    public var model: ModelRef?
    public var thinking: ThinkingLevel?
    public var working: Bool
    public var compacting: Bool
    public var startedAt: Date?
    public var announcedAt: Date?
    public var piVersion: String
    public var extensionVersion: String
    /// Die Requests, die die Session annimmt; leer bei alten Extensions.
    public var requests: [String]
    public var questions: [SessionQuestion]
    public var notice: SessionNotice?
    /// Nil vor der ersten Nachricht und bei Extensions vor 0.5.2.
    public var latestMessage: SessionLatestMessage?
    public var cost: Double?
    public var contextTokens: UInt64?
    public var contextWindow: UInt64
    /// Ein Prozess, der nur Agents startet: keine Session.
    public var startsAgents: Bool
    /// Der Rechner, auf dem pi läuft (Präfix seines Host-Schlüssels).
    public var hostID: String
    /// Wie dieser Prozess einen neuen pi neben sich öffnet ("tmux", "herdr");
    /// leer, wenn er es nicht kann.
    public var launcher: String
    public var launcherLabel: String
    public var launcherDescription: String
    /// Warum hier kein Agent starten kann, wenn die Person das beheben kann.
    public var launcherUnavailable: String
    /// Der Launch, der diesen Prozess gestartet hat (dessen request_id).
    public var launchID: String
    /// Auf allen Geräten stummgeschaltet (SetMuted): keine Mitteilung für
    /// ihre Notices, auch nicht nach einem Push.
    public var notificationsMuted: Bool = false

    /// Was die Liste als Titel zeigt.
    public var title: String {
        if !name.isEmpty { return name }
        if !firstPrompt.isEmpty { return firstPrompt }
        let folder = (cwd as NSString).lastPathComponent
        return folder.isEmpty ? "Neue Session" : folder
    }

    /// Was die Liste unter dem Titel zeigt: eine offene Frage vor allem,
    /// sonst die letzte Nachricht; von älteren Extensions ohne sie die
    /// letzte Notice.
    public var preview: SessionPreview? {
        if !questions.isEmpty, let notice, notice.kind == .question, !notice.text.isEmpty {
            return SessionPreview(text: notice.text, fromUser: false, style: .question, at: nil)
        }
        if let latest = latestMessage {
            return SessionPreview(text: latest.text, fromUser: latest.fromUser,
                                  style: latest.failed ? .failed : .normal, at: latest.at)
        }
        if let notice, !notice.text.isEmpty {
            return SessionPreview(text: notice.text, fromUser: false,
                                  style: notice.kind == .failed ? .failed : .normal, at: nil)
        }
        return nil
    }

    /// Ordnername ohne Home-Präfix, z.B. `~/src/app`.
    public var shortCwd: String {
        let parts = cwd.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Users" || parts[0] == "home" {
            return "~/" + parts.dropFirst(2).joined(separator: "/")
        }
        return cwd
    }

    /// Anteil des Kontextfensters in Benutzung, 0...1.
    public var contextUse: Double? {
        guard let contextTokens, contextWindow > 0 else { return nil }
        return min(1, Double(contextTokens) / Double(contextWindow))
    }

    /// Ob die Session den Request annimmt; alte Extensions sagen es nicht.
    public func takes(_ request: String) -> Bool {
        requests.isEmpty || requests.contains(request)
    }

    static func viewID(_ ref: SessionRef) -> String {
        hostID(ref) + "-" + ref.instanceID
    }

    static func hostID(_ ref: SessionRef) -> String {
        ref.hostKey.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    init(entry e: SessionEntry, announcement a: SessionAnnouncement) {
        id = Self.viewID(e.session)
        sessionID = e.session.sessionID
        hostLabel = e.hostLabel
        hostname = a.hostname
        name = a.name
        firstPrompt = a.firstPrompt
        cwd = a.cwd
        model = a.hasModel && !(a.model.provider.isEmpty && a.model.id.isEmpty) ? ModelRef(a.model) : nil
        thinking = ThinkingLevel(rawValue: a.thinkingLevel.rawValue)
        working = a.working
        compacting = a.compacting
        startedAt = a.hasStartedAt ? a.startedAt.dateOrNil : nil
        announcedAt = e.hasAnnouncedAt ? e.announcedAt.dateOrNil : nil
        piVersion = a.piVersion
        extensionVersion = a.extensionVersion
        requests = a.requests
        questions = a.questions.map(SessionQuestion.init)
        if a.hasNotice, let kind = Self.noticeKind(a.notice.kind.rawValue) {
            notice = SessionNotice(number: a.notice.number, kind: kind, text: a.notice.text)
        } else {
            notice = nil
        }
        if a.hasLatestMessage, !a.latestMessage.text.isEmpty {
            let m = a.latestMessage
            latestMessage = SessionLatestMessage(fromUser: m.fromUser, text: m.text,
                                                 at: m.hasAt ? m.at.dateOrNil : nil)
        } else {
            latestMessage = nil
        }
        cost = a.hasCost ? a.cost : nil
        contextTokens = a.hasContextTokens ? a.contextTokens : nil
        contextWindow = a.contextWindow
        startsAgents = a.startsAgents
        hostID = Self.hostID(e.session)
        launcher = a.launcher
        launcherLabel = a.launcherLabel
        launcherDescription = a.launcherDescription
        launcherUnavailable = a.launcherUnavailable
        launchID = a.launchID
        notificationsMuted = a.notificationsMuted
    }

    private static func noticeKind(_ raw: Int) -> NoticeKind? {
        switch raw {
        case 1: .finished
        case 2: .failed
        case 3: .question
        default: nil
        }
    }
}

/// Ein Modell, das pi gerade nutzen kann (Antwort auf ListModels).
public struct ModelChoice: Identifiable, Equatable, Sendable {
    public var model: ModelRef
    public var reasoning: Bool
    public var contextWindow: UInt64
    public var images: Bool

    public var id: String { model.provider + "/" + model.id }

    init(model: ModelRef, reasoning: Bool, contextWindow: UInt64, images: Bool) {
        self.model = model
        self.reasoning = reasoning
        self.contextWindow = contextWindow
        self.images = images
    }

    init(_ m: Pirc_V1alpha1_ModelInfo) {
        model = ModelRef(m.model)
        reasoning = m.reasoning
        contextWindow = m.contextWindow
        images = m.images
    }
}
