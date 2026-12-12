import Foundation
import Observation
import PiProto
import SwiftProtobuf

/// Eine pi-Session, wie die App sie hält: ihre Infos und ihr Chat.
@MainActor
@Observable
public final class SessionState: Identifiable {
    public let id: String
    public internal(set) var info: SessionInfo
    public internal(set) var chat = Chat()
    /// Ob das aktuelle Modell Bilder annimmt; nil, solange unbekannt.
    public internal(set) var acceptsImages: Bool?
    /// Die Befehle aus ListCommands; nil, solange unbekannt.
    public internal(set) var commands: [SlashCommand]?
    /// Ein vorgemerkter Prompt, den pi nach dem Wiederverbinden abgelehnt hat.
    public internal(set) var queueError: String?
    /// Worauf der laufende Tool-Aufruf wartet (etwa die CI eines PRs), für
    /// die Sessionliste. Eigene Eigenschaft statt aus `chat` berechnet: So
    /// zeichnet die Liste nicht bei jedem Stück einer Antwort neu.
    public private(set) var waiting: WaitActivity?

    /// Büchse für den Delta-Coalescer, lazy angelegt: Der Drain-Block fängt
    /// `self` schwach, was im init noch nicht erlaubt ist.
    @ObservationIgnored private var coalescerBox: DeltaCoalescer<Pirc_V1alpha1_AssistantDelta>?

    /// Assistant-Deltas werden hier gesammelt und gebündelt angewendet, damit
    /// beim Streaming nicht pro Frame neu gezeichnet wird.
    @ObservationIgnored var deltaCoalescer: DeltaCoalescer<Pirc_V1alpha1_AssistantDelta> {
        if let c = coalescerBox { return c }
        let c = DeltaCoalescer { [weak self] batch in self?.applyDeltaBatch(batch) }
        coalescerBox = c
        return c
    }

    @ObservationIgnored var ref: SessionRef
    /// Für welches Modell acceptsImages gilt oder gerade erfragt wird.
    @ObservationIgnored var imagesCheckedFor: ModelRef??
    /// Für welche pi-Session `commands` gilt oder gerade geholt wird.
    @ObservationIgnored var commandsFor: String?
    /// Ein Reload läuft: die nächste Ankündigung bringt neue Befehle.
    @ObservationIgnored var reloadPending = false
    /// Mit welcher Session dieser Verbindung zuletzt Attach gesendet wurde.
    @ObservationIgnored var attachedRef: SessionRef?
    /// Das letzte angewandte Event; nil, bis die History da ist.
    @ObservationIgnored var lastSeq: UInt64?
    /// Events, die kamen, während die History geholt wurde.
    @ObservationIgnored var buffered: [SessionEvent]?
    @ObservationIgnored var historyID: String?
    /// Der Verlauf, wie er gespeichert ist (HistoryCache); nil, solange
    /// keiner geladen oder geholt wurde.
    @ObservationIgnored var cachedHistory: History?
    @ObservationIgnored var endTask: Task<Void, Never>?

    init(info: SessionInfo, ref: SessionRef) {
        id = info.id
        self.info = info
        self.ref = ref
    }

    /// Wendet ein gebündeltes Delta-Block auf den Chat an.
    private func applyDeltaBatch(_ batch: [(delta: Pirc_V1alpha1_AssistantDelta, at: Date)]) {
        for entry in batch { chat.apply(delta: entry.delta, at: entry.at) }
        refreshWaiting()
    }

    /// Wendet alle noch offenen Deltas sofort an – für Events, die auf dem
    /// ChatStand aufbauen (Turn-Ende, fertige Einträge, Geschichtsabruf).
    func flushPendingDeltas() { deltaCoalescer.flush() }

    /// Nach jeder Änderung an `chat` oder `info.working` aufrufen.
    func refreshWaiting() {
        let now = info.working ? chat.runningWait : nil
        if now != waiting { waiting = now }
    }
}

