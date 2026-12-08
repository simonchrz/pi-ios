import Foundation

/// Ein Prompt, der auf die Verbindung wartet. Die request_id bleibt dieselbe,
/// bis er raus ist: pi führt einen Prompt je request_id höchstens einmal aus.
struct QueuedPrompt: Sendable {
    let requestID: String
    let text: String
    let images: [PreparedImage]
    let files: [PreparedFile]
    let delivery: PiClient.Delivery
}

extension Chat {
    mutating func addPending(_ q: QueuedPrompt) {
        addPending(text: q.text, images: q.images.map(\.chatImage),
                   attachments: q.files.map(\.chatAttachment), requestID: q.requestID)
    }
}

extension PiClient {
    /// Wie viele Prompts der Session auf die Verbindung warten.
    public func queuedPrompts(for id: String) -> Int {
        outbox[id]?.count ?? 0
    }

    /// Verwirft, was für die Session vorgemerkt ist.
    public func discardQueued(for id: String) {
        dropOutbox(id, PiError(code: .invalid, message: "Verworfen."))
    }

    /// Die Meldung zu einem abgelehnten vorgemerkten Prompt ist gesehen.
    public func clearQueueError(for id: String) {
        sessions[id]?.queueError = nil
    }

    /// Wie `prompt`, wartet aber, bis der Prompt wirklich bei pi ist: auch
    /// über ein Wiederverbinden hinweg, höchstens `timeout`. Für Antworten
    /// aus einer Mitteilung, wenn die App gerade erst aufwacht.
    public func promptWhenConnected(_ text: String, to id: String, timeout: Duration) async throws {
        let sent = try await submit(text, images: [], files: [], to: id, delivery: .followUp, waitForSession: true)
        guard sent.queued else { return }
        let requestID = sent.requestID
        let result: Result<Void, PiError> = await withCheckedContinuation { c in
            sentWaiters[requestID] = c
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, let waiter = self.sentWaiters.removeValue(forKey: requestID) else { return }
                // Nicht später noch heimlich senden: wer wartete, hat schon
                // "nicht gesendet" gehört.
                self.removeQueued(requestID, from: id)
                self.sessions[id]?.chat.removePending(requestID: requestID)
                waiter.resume(returning: .failure(PiError(code: .timeout, message: "Keine Verbindung zu pi.")))
            }
        }
        try result.get()
    }

    func enqueue(_ q: QueuedPrompt, for id: String) {
        outbox[id, default: []].append(q)
        flushOutbox(id)
    }

    /// Schickt die vorgemerkten Prompts der Session der Reihe nach, sobald
    /// verbunden. Reißt die Verbindung ab, bleibt der Rest für das nächste Mal.
    func flushOutbox(_ id: String) {
        guard state.isReady, sessions[id] != nil, !flushing.contains(id),
              !(outbox[id]?.isEmpty ?? true) else { return }
        flushing.insert(id)
        Task {
            defer { flushing.remove(id) }
            while state.isReady, sessions[id] != nil, let q = outbox[id]?.first {
                do {
                    try await deliver(q, to: id)
                    removeQueued(q.requestID, from: id)
                    sentWaiters.removeValue(forKey: q.requestID)?.resume(returning: .success(()))
                } catch let error as PiError {
                    // Verbindung weg: beim nächsten Mal weiter.
                    guard state.isReady else { return }
                    removeQueued(q.requestID, from: id)
                    sessions[id]?.chat.removePending(requestID: q.requestID)
                    sessions[id]?.queueError = error.message
                    sentWaiters.removeValue(forKey: q.requestID)?.resume(returning: .failure(error))
                } catch {
                    guard state.isReady else { return }
                    removeQueued(q.requestID, from: id)
                    sessions[id]?.chat.removePending(requestID: q.requestID)
                    sessions[id]?.queueError = error.localizedDescription
                    sentWaiters.removeValue(forKey: q.requestID)?
                        .resume(returning: .failure(PiError(code: .internal, message: error.localizedDescription)))
                }
            }
        }
    }

    private func removeQueued(_ requestID: String, from id: String) {
        outbox[id]?.removeAll { $0.requestID == requestID }
        if outbox[id]?.isEmpty == true { outbox[id] = nil }
    }

    /// Verwirft Vorgemerktes einer Session (nil: aller) und weckt Wartende
    /// mit `error`.
    func dropOutbox(_ id: String?, _ error: PiError) {
        let ids = id.map { [$0] } ?? Array(outbox.keys)
        for id in ids {
            for q in outbox[id] ?? [] {
                sessions[id]?.chat.removePending(requestID: q.requestID)
                sentWaiters.removeValue(forKey: q.requestID)?.resume(returning: .failure(error))
            }
            outbox[id] = nil
        }
    }
}
