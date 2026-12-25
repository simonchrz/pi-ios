import Foundation
import Observation
import PiProto
import SwiftProtobuf

// MARK: - Sessions öffnen und live halten

extension PiClient {

    /// Holt den Chat einer Session und hält ihn live. Höchstens `maxAttached`
    /// bleiben verbunden; die am längsten nicht geöffnete wird getrennt.
    public func open(_ id: String) {
        wanted.removeAll { $0 == id }
        wanted.append(id)
        while wanted.count > Self.maxAttached {
            let old = wanted.removeFirst()
            if let s = sessions[old], let ref = s.attachedRef {
                var d = Pirc_V1alpha1_Detach()
                d.session = ref
                send(.detach(d))
                s.attachedRef = nil
            }
        }
        guard let s = sessions[id], state.isReady else { return }
        checkImages(s)
        loadCommands(s)
        if s.attachedRef == nil || !(s.attachedRef!.sameSession(as: s.ref)) {
            attach(s)
        } else if s.lastSeq == nil, s.historyID == nil {
            fetchHistory(s)
        }
    }

    /// Fragt, ob das Modell der Session Bilder annimmt (ModelInfo.images),
    /// einmal je Modell.
    func checkImages(_ s: SessionState) {
        let model = s.info.model
        guard s.imagesCheckedFor != .some(model) else { return }
        guard s.info.takes("list_models") else { return }
        s.imagesCheckedFor = .some(model)
        s.acceptsImages = nil
        Task {
            guard let answer = try? await models(s.id), sessions[s.id] === s, s.info.model == model else {
                if s.imagesCheckedFor == .some(model) { s.imagesCheckedFor = nil }
                return
            }
            // current kann fehlen; dann das Modell der Ankündigung. Verglichen
            // nach Provider und ID, der Anzeigename kann abweichen.
            guard let current = answer.current ?? model else { return }
            s.acceptsImages = answer.models.first { $0.model.sameModel(as: current) }?.images
        }
    }

    /// Holt die Befehle der Session (ListCommands), einmal je pi-Session und
    /// nach jedem Reload.
    func loadCommands(_ s: SessionState) {
        let session = s.ref.sessionID
        guard s.commandsFor != session, s.info.takes("list_commands"), !s.info.requests.isEmpty else { return }
        s.commandsFor = session
        Task {
            let list = try? await commands(s.id)
            guard sessions[s.id] === s, s.ref.sessionID == session else { return }
            if let list {
                s.commands = list
            } else if s.commandsFor == session {
                s.commandsFor = nil
            }
        }
    }

    func attach(_ s: SessionState) {
        guard state.isReady else { return }
        var a = Pirc_V1alpha1_Attach()
        a.session = s.ref
        send(.attach(a))
        s.attachedRef = s.ref
        fetchHistory(s)
    }

    /// Lädt den Verlauf bis zum Chat-Limit statt der letzten
    /// `historyLimit` Einträge („Ältere Nachrichten laden“).
    public func loadOlder(_ id: String) {
        guard let s = sessions[id], state.isReady, s.chat.canLoadOlder else { return }
        fetchHistory(s, older: true)
    }

    /// `older`: den ganzen Verlauf bis `Chat.limit` holen, nicht nur, was
    /// nach dem letzten bekannten Eintrag kam.
    private func fetchHistory(_ s: SessionState, older: Bool = false) {
        guard s.historyID == nil else { return }
        s.flushPendingDeltas()
        if s.buffered == nil { s.buffered = [] }
        let key = s.ref.sessionID
        let requestID = UUID().uuidString
        s.historyID = requestID
        s.chat.loading = true
        let cache = historyCache
        let loadCached = s.chat.items.isEmpty && s.cachedHistory == nil && !key.isEmpty

        Task {
            // Lesen, Dekodieren und das Chat-Modell aufbauen: bei langen
            // Tool-Logs und Bildern keine Arbeit für den MainActor.
            if loadCached {
                let restored = await Task.detached(priority: .userInitiated) { () -> (History, Chat)? in
                    guard let data = cache.load(session: key),
                          let cached = try? History(serializedBytes: data) else { return nil }
                    var chat = Chat()
                    chat.apply(history: cached, after: nil)
                    chat.loading = true   // der Abruf beim Relay steht noch aus
                    return (cached, chat)
                }.value
                guard sessions[s.id] === s, s.historyID == requestID else { return }
                if let (cached, chat) = restored {
                    s.chat.installHistory(chat)
                    s.refreshWaiting()
                    s.cachedHistory = cached
                }
            }
            guard sessions[s.id] === s, s.historyID == requestID else { return }
            let after = older ? nil : s.chat.lastEntryID
            var h = Pirc_V1alpha1_HistoryRequest()
            h.requestID = requestID
            h.limit = older ? UInt32(Chat.limit) : Self.historyLimit
            if let after { h.afterEntryID = after }

            let reply = await request(s, .historyRequest(h), requestID: requestID)
            guard sessions[s.id] === s, s.historyID == requestID else { return }
            guard case .history(let history) = reply.body else {
                // Beim nächsten Reconnect oder Öffnen erneut; bis dahin bleibt, was da ist.
                s.historyID = nil
                s.chat.loading = false
                s.buffered = nil
                s.lastSeq = nil
                return
            }
            let base = s.chat
            let cached = s.cachedHistory
            let (chat, merged) = await Task.detached(priority: .userInitiated) {
                var chat = base
                chat.removeLocalPendingForHistory()
                chat.apply(history: history, after: after)
                return (chat, HistoryMerge.merge(cached: cached, reply: history, after: after))
            }.value
            // Während des Aufbaus puffern wir weiterhin live eingehende Events.
            // Reconnect, Sessionwechsel oder ein neuer Abruf entwertet das Ergebnis.
            guard sessions[s.id] === s, s.historyID == requestID else { return }
            s.historyID = nil
            s.chat.installHistory(chat)
            s.refreshWaiting()
            s.lastSeq = history.seq
            if !key.isEmpty, let merged {
                s.cachedHistory = merged
                saveHistory(merged, session: key)
            }
            let later = s.buffered ?? []
            s.buffered = nil
            for ev in later {
                // Eine Lücke oder ein Zweigwechsel kann beim Anwenden einen
                // weiteren Abruf auslösen; die restlichen Events nun dort puffern.
                if s.buffered != nil { s.buffered!.append(ev) }
                else { apply(ev, to: s) }
            }
        }
    }

    /// Die serielle Schreib-Queue kodiert UND schreibt abseits des MainActors.
    private func saveHistory(_ history: History, session key: String) {
        historyWrites.yield(.store(history, session: key))
    }

    func onRouted(_ ref: SessionRef, _ m: SessionMessage) {
        if case .event(let ev) = m.body {
            guard let s = sessions[SessionInfo.viewID(ref)], s.ref.sessionID == ref.sessionID else { return }
            if s.buffered != nil {
                s.buffered!.append(ev)
            } else {
                apply(ev, to: s)
            }
            return
        }
        let requestID = m.answeredRequestID
        guard !requestID.isEmpty, let p = pending[requestID], p.to.sameSession(as: ref) else { return }
        pending[requestID] = nil
        p.timeout.cancel()
        p.continuation.resume(returning: m)
    }

    private func apply(_ ev: SessionEvent, to s: SessionState) {
        if let last = s.lastSeq {
            if ev.seq <= last { return }
            if ev.seq != last + 1 {
                // Events verpasst: History neu holen, was inzwischen kommt, puffern.
                // Ausstehende Deltas vorher anwenden: sie gehören vor die Lücke.
                s.flushPendingDeltas()
                s.lastSeq = nil
                s.buffered = [ev]
                fetchHistory(s)
                return
            }
        }
        s.lastSeq = ev.seq
        let at = ev.at.dateOrNil ?? Date()
        if case .assistantDelta(let d) = ev.body {
            // Bündeln: jedes Delta würde sonst einen Redraw auslösen; der
            // Reveal-Treiber blendet die Texte selbst sauber ein.
            s.deltaCoalescer.append(d, at: at)
            return
        }
        // Alle anderen Events bauen auf dem ChatStand auf.
        s.flushPendingDeltas()
        switch ev.body {
        case .item(let item):
            s.chat.apply(item)
            // Der gespeicherte Verlauf wächst mit: so passt er beim nächsten
            // Nachholen (after_entry_id) wieder zum Chat.
            s.cachedHistory?.items.append(item)
        case .assistantDelta(let d):
            s.chat.apply(delta: d, at: at)
        case .toolProgress(let p):
            s.chat.apply(progress: p)
        case .branchChanged:
            // Die Session ist im Baum woanders: ein anderer Verlauf.
            s.lastSeq = nil
            s.buffered = []
            fetchHistory(s)
        case .extensionUi(let ui):
            s.chat.apply(extensionUI: ui)
        case .workingChanged(let w):
            // Kommt vor der neuen Ankündigung: sofort zeigen.
            s.info.working = w.working
            // Turn vorbei: jetzt speichern, nicht bei jedem Eintrag.
            if !w.working, let h = s.cachedHistory, !s.ref.sessionID.isEmpty {
                let trimmed = HistoryMerge.trimmed(h)
                s.cachedHistory = trimmed
                saveHistory(trimmed, session: s.ref.sessionID)
            }
        default:
            break
        }
        s.refreshWaiting()
    }
}
