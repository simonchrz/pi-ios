/// Merkt sich die letzten paar Ergebnisse einer teuren Umwandlung. Für
/// Ansichten, die beim Streaming pro Frame neu zeichnen, aber nur alle paar
/// hundert Millisekunden anderen Text bekommen.
public final class SmallCache<Key: Equatable, Value> {
    private var entries: [(key: Key, value: Value)] = []
    public let capacity: Int

    public init(capacity: Int = 2) {
        self.capacity = max(1, capacity)
    }

    /// Der gemerkte Wert für `key`, sonst `make(key)`, dann gemerkt; der
    /// zuletzt benutzte Eintrag steht vorn, der älteste fällt raus.
    public func value(for key: Key, _ make: (Key) -> Value) -> Value {
        if let i = entries.firstIndex(where: { $0.key == key }) {
            let hit = entries.remove(at: i)
            entries.insert(hit, at: 0)
            return hit.value
        }
        let value = make(key)
        entries.insert((key, value), at: 0)
        if entries.count > capacity { entries.removeLast() }
        return value
    }
}
