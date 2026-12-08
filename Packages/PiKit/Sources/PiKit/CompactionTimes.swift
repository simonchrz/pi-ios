import Foundation
import Observation

/// Wie lange das Kompaktieren voraussichtlich dauert. pi meldet dabei keinen
/// Fortschritt, nur Anfang und Ende (`SessionInfo.compacting`); die Dauer
/// wächst mit dem Kontext, der zusammengefasst wird. Gelernt wird je Modell
/// die Zeit pro 1000 Tokens, als gleitender Mittelwert über die eigenen Läufe.
public struct CompactionEstimate: Codable, Equatable, Sendable {
    /// Startwert, bis ein Lauf gemessen ist.
    public static let defaultSecondsPerKTokens = 0.5
    /// Fester Anteil jedes Laufs: Anfrage, Antwortbeginn, Speichern.
    public static let baseSeconds: TimeInterval = 8
    /// Gewicht eines neuen Laufs im Mittelwert.
    static let learnWeight = 0.3
    /// Kürzere Kontexte sagen über die Rate nichts Brauchbares.
    static let minTokensToLearn: UInt64 = 1000
    /// Längere Läufe gelten als Messfehler (etwa eine Pause im Hintergrund).
    static let maxDurationToLearn: TimeInterval = 30 * 60

    /// Sekunden pro 1000 Tokens je Modell ("provider/id").
    public private(set) var rates: [String: Double] = [:]
    /// Über alle Modelle, für ein Modell ohne eigene Messung.
    public private(set) var overall: Double?

    public init() {}

    /// Die erwartete Dauer; nil, wenn die Kontextgröße unbekannt ist.
    public func expectedDuration(tokens: UInt64?, model: String?) -> TimeInterval? {
        guard let tokens, tokens > 0 else { return nil }
        let rate = model.flatMap { rates[$0] } ?? overall ?? Self.defaultSecondsPerKTokens
        return Self.baseSeconds + rate * Double(tokens) / 1000
    }

    /// Einen beendeten Lauf einrechnen.
    public mutating func learn(tokens: UInt64?, model: String?, duration: TimeInterval) {
        guard let tokens, tokens >= Self.minTokensToLearn,
              duration > 0, duration <= Self.maxDurationToLearn else { return }
        let rate = max(0.01, (duration - Self.baseSeconds) / (Double(tokens) / 1000))
        func blend(_ old: Double?) -> Double {
            guard let old else { return rate }
            return old + Self.learnWeight * (rate - old)
        }
        if let model { rates[model] = blend(rates[model]) }
        overall = blend(overall)
    }
}

/// Stand eines laufenden Kompaktierens für die Anzeige.
public struct CompactionProgress: Equatable, Sendable {
    /// So weit füllt sich der Balken höchstens, bis pi fertig meldet.
    public static let maxFraction = 0.95

    public var elapsed: TimeInterval
    /// Erwartete Gesamtdauer; nil ohne Schätzung.
    public var expected: TimeInterval?

    public init(elapsed: TimeInterval, expected: TimeInterval?) {
        self.elapsed = max(0, elapsed)
        self.expected = expected
    }

    /// Anteil für den Balken; nil ohne Schätzung.
    public var fraction: Double? {
        guard let expected, expected > 0 else { return nil }
        return min(Self.maxFraction, elapsed / expected)
    }

    /// Restzeit laut Schätzung; nil ohne Schätzung oder wenn überschritten.
    public var remaining: TimeInterval? {
        guard let expected, !overdue else { return nil }
        return expected - elapsed
    }

    /// Dauert länger als geschätzt.
    public var overdue: Bool {
        guard let expected else { return false }
        return elapsed > expected
    }

    /// Die Zeile neben dem Spinner: vergangene Zeit, dazu die Restzeit oder
    /// dass es länger dauert als üblich.
    public var label: String {
        let spent = Self.clock(elapsed)
        if overdue { return "\(spent) · länger als üblich" }
        if let remaining { return "\(spent) · noch ca. \(Self.clock(remaining))" }
        return spent
    }

    /// Minuten und Sekunden, "1:05"; aufgerundet, damit ein Countdown nicht
    /// eine Sekunde zu früh 0:00 zeigt.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Merkt sich, seit wann jede Session kompaktiert, und lernt aus fertigen
/// Läufen (`CompactionEstimate`, in `UserDefaults`). Mit jedem neuen Stand
/// der Sessions `update` aufrufen; bricht die Verbindung ab, `interrupted`,
/// denn was danach kommt, ist nicht mehr am Stück beobachtet.
@MainActor
@Observable
public final class CompactionTimes {
    static let defaultsKey = "compaction-estimate"

    /// Was die Anzeige von einer Session braucht.
    public struct Sample: Equatable, Sendable {
        public var id: String
        public var compacting: Bool
        public var tokens: UInt64?
        public var model: String?

        public init(id: String, compacting: Bool, tokens: UInt64?, model: String?) {
            self.id = id
            self.compacting = compacting
            self.tokens = tokens
            self.model = model
        }

        public init(_ info: SessionInfo) {
            self.init(id: info.id, compacting: info.compacting, tokens: info.contextTokens,
                      model: info.model.map { "\($0.provider)/\($0.id)" })
        }
    }

    struct Running: Equatable {
        var start: Date
        var tokens: UInt64?
        var model: String?
        /// Nur ein von Anfang an beobachteter Lauf taugt zum Lernen.
        var learnable: Bool
    }

    public private(set) var estimate: CompactionEstimate
    private(set) var running: [String: Running] = [:]
    /// Sessions, die zuletzt nicht kompaktierten: Beginnt dort ein Lauf,
    /// ist sein Anfang gesehen.
    private var idle: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults?

    /// `defaults` nil: nichts speichern (Tests).
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(CompactionEstimate.self, from: data) {
            estimate = stored
        } else {
            estimate = CompactionEstimate()
        }
    }

    public func update(_ infos: [SessionInfo], now: Date = .now) {
        update(samples: infos.map(Sample.init), now: now)
    }

    public func update(samples: [Sample], now: Date = .now) {
        var learned = false
        for o in samples {
            if o.compacting {
                if running[o.id] == nil {
                    running[o.id] = Running(start: now, tokens: o.tokens, model: o.model,
                                            learnable: idle.contains(o.id))
                }
                idle.remove(o.id)
            } else {
                if let run = running.removeValue(forKey: o.id), run.learnable {
                    estimate.learn(tokens: run.tokens, model: run.model, duration: now.timeIntervalSince(run.start))
                    learned = true
                }
                idle.insert(o.id)
            }
        }
        let present = Set(samples.map(\.id))
        for id in running.keys where !present.contains(id) { running[id] = nil }
        idle.formIntersection(present)
        if learned { persist() }
    }

    /// Die Verbindung ist weg: Laufende Messungen taugen nicht mehr zum
    /// Lernen, und was danach als ruhend gemeldet wird, ist kein Anfang.
    public func interrupted() {
        for id in running.keys { running[id]?.learnable = false }
        idle = []
    }

    /// Stand des Kompaktierens dieser Session; nil, wenn sie nicht kompaktiert.
    public func progress(_ id: String, now: Date = .now) -> CompactionProgress? {
        guard let run = running[id] else { return nil }
        return CompactionProgress(elapsed: now.timeIntervalSince(run.start),
                                  expected: estimate.expectedDuration(tokens: run.tokens, model: run.model))
    }

    private func persist() {
        guard let defaults, let data = try? JSONEncoder().encode(estimate) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
