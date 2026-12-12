import Foundation

/// Sammelt schnell aufeinanderfolgende Assistant-Deltas und wendet sie in
/// Intervallen gebündelt an.
///
/// Warum: Jedes Delta ist eine Änderung an einem beobachteten Wert und löst
/// sonst ein Redraw der ganzen Transcript-Schleife aus (im Profiling schlug
/// das als Attribut-Graph-Arbeit von SwiftUI nieder). Beim Streaming treffen
/// aber weit mehr Frames ein, als für flüssigen Text nötig sind –
/// `RevealingText` blendet die Textstücke ohnehin selbst satzweise ein. Ein
/// Raster von gut zwölf Änderungen in der Sekunde reicht für die Anzeige
/// völlig aus.
///
/// Die Reihenfolge bleibt erhalten: Wer auf dem ChatStand aufbaut (Turn-Ende,
/// fertige Einträge, Geschichtsabruf) ruft vorher `flush()` auf.
@MainActor
final class DeltaCoalescer<Delta> {
    private var pending: [(delta: Delta, at: Date)] = []
    private var task: Task<Void, Never>?
    private let interval: TimeInterval
    private let drain: @MainActor ([(delta: Delta, at: Date)]) -> Void

    init(interval: TimeInterval = 0.08,
         drain: @escaping @MainActor ([(delta: Delta, at: Date)]) -> Void) {
        self.interval = interval
        self.drain = drain
    }

    /// Ob noch Deltas warten, die nicht angewendet sind.
    var hasPending: Bool { !pending.isEmpty }

    /// Reiht ein Delta ein und plant das Anwenden, solange nichts geplant ist.
    func append(_ delta: Delta, at: Date) {
        pending.append((delta, at))
        schedule()
    }

    /// Wendet alles sofort an – für Events, die auf dem ChatStand aufbauen.
    func flush() {
        task?.cancel()
        task = nil
        applyPending()
    }

    private func schedule() {
        guard task == nil else { return }
        let delay = UInt64(interval * 1_000_000_000)
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            // Ein flush() hat den Task abgebrochen: dann hat es schon angewendet.
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.applyPending()
            // Inzwischen sind neue Deltas dazugekommen: weitersenden.
            if !self.pending.isEmpty { self.schedule() }
        }
    }

    private func applyPending() {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending = []
        drain(batch)
    }
}
