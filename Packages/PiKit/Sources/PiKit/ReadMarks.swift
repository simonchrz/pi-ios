import Foundation
import Observation

/// Welche Sessions etwas Neues haben, seit Simon sie zuletzt angesehen hat:
/// eine Notice (fertig, Fehler, Frage), deren Nummer über der gesehenen
/// liegt. Die Nummern sind Zeitstempel in Millisekunden und steigen über
/// Neustarts von pi hinweg; gespeichert wird je Session die zuletzt gesehene.
@MainActor
@Observable
public final class ReadMarks {
    static let defaultsKey = "read-marks"
    /// So viele Sessions merkt sich die App höchstens; die ältesten fallen weg.
    static let maxStored = 200

    private var seen: [String: UInt64] = [:]
    /// Alles bis hierhin gilt als gelesen: der erste Start der Funktion.
    /// Sonst wäre beim ersten Mal jede Session mit einer Notice ungelesen.
    private var floor: UInt64 = 0
    @ObservationIgnored private let defaults: UserDefaults?

    struct Stored: Codable {
        var seen: [String: UInt64]
        var floor: UInt64
    }

    /// `defaults` nil: nichts speichern (Tests). `now`: der erste Start.
    public init(defaults: UserDefaults? = nil, now: Date = .now) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            seen = stored.seen
            floor = stored.floor
        } else {
            floor = UInt64(max(0, now.timeIntervalSince1970 * 1000))
            persist()
        }
    }

    public func isUnread(_ session: String, notice: UInt64?) -> Bool {
        guard let notice else { return false }
        return notice > max(floor, seen[session] ?? 0)
    }

    public func isUnread(_ info: SessionInfo) -> Bool {
        isUnread(info.id, notice: info.notice?.number)
    }

    public func unreadCount(_ infos: [SessionInfo]) -> Int {
        infos.filter { isUnread($0) }.count
    }

    /// Die Session wurde angesehen: ihre aktuelle Notice ist gelesen.
    public func markRead(_ session: String, notice: UInt64?) {
        guard let notice, isUnread(session, notice: notice) else { return }
        seen[session] = notice
        if seen.count > Self.maxStored {
            let oldest = seen.sorted { $0.value < $1.value }.prefix(seen.count - Self.maxStored).map(\.key)
            for key in oldest { seen[key] = nil }
        }
        persist()
    }

    public func markRead(_ info: SessionInfo) {
        markRead(info.id, notice: info.notice?.number)
    }

    private func persist() {
        guard let defaults, let data = try? JSONEncoder().encode(Stored(seen: seen, floor: floor)) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
