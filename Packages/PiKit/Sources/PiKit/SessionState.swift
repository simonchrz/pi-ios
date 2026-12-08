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
}
