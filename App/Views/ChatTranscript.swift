import PiKit
import SwiftUI

/// Ein Sprung aus der Suche. Die Marke macht jeden Sprung neu, auch
/// wenn derselbe Treffer zweimal hintereinander getippt wird.
struct JumpTarget: Equatable {
    let itemID: String
    let rowID: String
    let nonce = UUID()
}

/// Der Verlauf eines Chats mit seinem Scroll-Verhalten. Eine eigene View,
/// damit beim Streaming nur sie neu rechnet: Sie allein liest
/// `session.chat`, Eingabe, Fragen und Toolbar des Chats bleiben stehen.
struct ChatTranscript<UserMenu: View>: View {
    let session: SessionState
    @Binding var follow: ChatFollow
    @Binding var position: ScrollPosition
    @Binding var jumpTarget: JumpTarget?
    var focus: FocusState<ChatFocus?>.Binding
    /// Das Kontextmenü einer eigenen Nachricht (Kopieren, Abzweigen).
    @ViewBuilder let userMenu: (ChatItem, String) -> UserMenu
    @Environment(PiClient.self) private var client
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Der bisher erste Eintrag, solange ältere Nachrichten nachladen.
    @State private var olderAnchor: String?
    /// Wie viele Zeilen die LazyVStack gerade gebaut hat, und welche
    /// zuletzt erschien (siehe `ChatFollow.isBlank`).
    @State private var builtRows = 0
    @State private var lastBuilt: String?
    /// Läuft gerade ein Versuch, den weißen Verlauf zurückzuholen?
    @State private var recovering = false
    /// Zählt hoch, um die LazyVStack neu aufzubauen (`recoverFromBlank`).
    @State private var lazyGeneration = 0
    @Environment(\.scenePhase) private var scenePhase
    /// Welche Zeilen aufgeklappt sind; überlebt den Neubau einer Zeile.
    @State private var expansion = ExpansionStore()
    /// Die im Sheet geöffnete Tool-Gruppe.
    @State private var openRun: ToolRunTarget?
    /// Lesestellen aller Sessions; die eigene wird gemerkt, wenn das
    /// Scrollen zur Ruhe kommt, und beim Erscheinen geholt.
    @Environment(ReadingSpots.self) private var spots
    /// Wo die gebauten Zeilen liegen und wo die sichtbare Oberkante steht,
    /// für die Lesestelle. Eine Referenz ohne Beobachtung: Schreiben lässt
    /// nichts neu rechnen.
    @State private var layout = TranscriptLayout()

    var body: some View {
        let info = session.info
        ScrollViewReader { proxy in
            transcript(info)
                .onChange(of: builtRows) { _, n in
                    if isBlank(builtRows: n) {
                        recoverFromBlank(proxy: proxy)
                    }
                }
                // Weiß geworden, während die App im Hintergrund war: Die Zahl
                // der gebauten Zeilen ändert sich dann nicht mehr, also beim
                // Zurückkommen und bei neuen Einträgen selbst nachsehen.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, isBlank() {
                        recoverFromBlank(proxy: proxy)
                    }
                }
                .onChange(of: session.chat.items.count) { _, n in
                    if isBlank(itemCount: n) {
                        recoverFromBlank(proxy: proxy)
                    }
                }
                .onChange(of: jumpTarget) { _, target in
                    if let target { jump(to: target, proxy: proxy) }
                }
                .onChange(of: session.chat.loading) { _, loading in
                    // Nach „Ältere Nachrichten laden“ dort bleiben, wo
                    // man war: beim bisher ersten Eintrag.
                    guard !loading, let anchor = olderAnchor else { return }
                    olderAnchor = nil
                    let row = ChatRow.rowID(for: anchor, in: session.chat.items, working: session.info.working)
                    proxy.scrollTo(row ?? anchor, anchor: .top)
                }
        }
    }

    private func transcript(_ info: SessionInfo) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if session.chat.truncated {
                    olderHeader
                }
                let rows = ChatRow.rows(of: session.chat.items, working: info.working)
                ForEach(rows) { row in
                    Group {
                        switch row {
                        case .item(let item):
                            if case .user(let text, _, _, _) = item.content {
                                ChatItemView(item: item).equatable()
                                    .contextMenu { userMenu(item, text) }
                            } else {
                                ChatItemView(item: item).equatable()
                            }
                        case .toolGroup(let items):
                            ToolGroupView(items: items) {
                                openRun = ToolRunTarget(groupID: row.id)
                            }
                        }
                    }
                    .background {
                        if jumpTarget?.rowID == row.id {
                            Color.yellow.opacity(0.15)
                        }
                    }
                    // Die Lage für die Lesestelle, im Koordinatenraum des
                    // Inhalts. Im Messen statt in `action`
                    // (wie beim Versatz unten): Nach dem Wiederöffnen in der
                    // NavigationSplitView kommen bei den Zeilen weder
                    // `action` noch onAppear an (gleich nach dem Erscheinen
                    // meldet SwiftUI den Chat als verschwunden), gemessen
                    // wird aber weiter. Gemerkt wird, in welchem Durchgang:
                    // Nur frisch gemessene Zeilen gelten (`fresh`).
                    .onGeometryChange(for: Bool.self) { geo in
                        let frame = geo.frame(in: .named(TranscriptLayout.space))
                        layout.measured(row.id, ReadingSpot.Span(minY: frame.minY, maxY: frame.maxY))
                        return true
                    } action: { _ in }
                    .onAppear {
                        builtRows += 1
                        lastBuilt = row.id
                    }
                    .onDisappear { builtRows -= 1 }
                }
                if let activity = ChatRow.activity(of: rows, working: info.working, compacting: info.compacting) {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(Self.label(activity)).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .coordinateSpace(.named(TranscriptLayout.space))
            .id(lazyGeneration)
            .environment(\.expansionStore, expansion)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // Solange man folgt, hält SwiftUI das Ende selbst fest (Streaming,
        // einklappende Gruppen); Begründung bei `ChatFollow.anchorsEnd`.
        .defaultScrollAnchor(follow.anchorsEnd ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: Bool.self) { geo in
            // Hier statt in `action`: Die meldet nur Änderungen, und beim
            // Wiederöffnen steht die sichtbare Höhe oft von Anfang an fest.
            // `layout` ist nicht beobachtet, das Schreiben kostet nichts.
            layout.visibleTop = geo.contentOffset.y + geo.contentInsets.top
            layout.pass += 1
            layout.viewHeight = geo.containerSize.height
            return true
        } action: { _, _ in }
        .onScrollGeometryChange(for: Bool.self) { geo in
            ChatFollow.isAtBottom(visibleMaxY: geo.visibleRect.maxY, contentHeight: geo.contentSize.height)
        } action: { _, bottom in
            follow.bottomChanged(bottom)
        }
        .onScrollPhaseChange { _, phase in
            // Kam das Scrollen zur Ruhe (und meldet nicht nur ein frischer
            // Chat beim Erscheinen „ruhig“)?
            let settled = phase == .idle && follow.phase != .idle
            // Zur Ruhe gekommen und hinter dem Ende: zurück (`phaseChanged`).
            follow.phaseChanged(to: phase == .idle ? .idle : phase == .animating ? .animating : .user)
                .perform(on: $position, reduceMotion: reduceMotion)
            // Die Lesestelle merken, wenn das Scrollen zur Ruhe kommt, nicht
            // beim Verlassen: `onDisappear` kommt beim Wiederöffnen gleich
            // nach dem Erscheinen (Push-Übergang) und beim Verlassen nicht.
            // Ohne gemessene Zeilen bleibt die alte.
            if settled, let spot = ReadingSpot.at(visibleTop: layout.visibleTop, spans: layout.fresh) {
                spots[session.id] = follow.leaving(at: spot)
            }
        }
        .onScrollGeometryChange(for: Resize.self) { geo in
            Resize(container: geo.containerSize.height, content: geo.contentSize.height,
                   pastEnd: ChatFollow.isPastEnd(offsetY: geo.contentOffset.y,
                                                 contentHeight: geo.contentSize.height,
                                                 visibleHeight: geo.visibleRect.height,
                                                 insetTop: geo.contentInsets.top,
                                                 insetBottom: geo.contentInsets.bottom))
        } action: { old, new in
            // Geänderte Höhe, oder nur der Versatz kam hinter das Ende bzw.
            // davor. Gescrollt wird nur hinter dem Ende, und nicht, solange
            // Simon selbst scrollt (Nachfedern am Ende).
            if new.container != old.container || new.content != old.content {
                follow.contentResized(pastEnd: new.pastEnd)
                    .perform(on: $position, reduceMotion: reduceMotion)
            } else {
                follow.pastEndChanged(new.pastEnd)
                    .perform(on: $position, reduceMotion: reduceMotion)
            }
        }
        .onChange(of: session.chat.items.count) { _, new in
            follow.itemCountChanged(to: new).perform(on: $position, reduceMotion: reduceMotion)
        }
        .onChange(of: session.chat.loading, initial: true) { old, loading in
            // Gleich nur beim ersten Aufruf, also beim Erscheinen
            // (`ChatFollow.appeared`).
            if old == loading {
                let rows = ChatRow.rows(of: session.chat.items, working: session.info.working)
                let saved = spots[session.id].flatMap { spot in rows.contains { $0.id == spot.rowID } ? spot : nil }
                if let spot = follow.appeared(loading: loading, resume: saved) {
                    resume(at: spot)
                }
            } else {
                follow.loadingChanged(loading: loading).perform(on: $position, reduceMotion: reduceMotion)
            }
        }
        .onChange(of: session.chat.items.last?.id) { _, _ in
            follow.lastItemChanged(isUser: session.chat.items.last?.isUser == true)
                .perform(on: $position, reduceMotion: reduceMotion)
        }
        .sheet(item: $openRun) { target in
            ToolRunSheet(session: session, target: target)
                .environment(\.expansionStore, expansion)
        }
        .scrollDismissesKeyboard(.interactively)
        // Ein Tipp in den Verlauf schließt die Tastatur. Gleichzeitig, damit
        // Knöpfe, aufklappbare Tool-Zeilen und Links weiter reagieren.
        .simultaneousGesture(TapGesture().onEnded { focus.wrappedValue = nil })
        .overlay {
            // Bis der komplette Verlauf da ist, bleibt sichtbar, dass
            // geladen wird — auch wenn schon alte Einträge zu sehen sind.
            if session.chat.loading {
                VStack {
                    Spacer()
                    ProgressView("Lade Verlauf…")
                        .padding(14)
                        .background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
            }
        }
    }

    /// Über dem Verlauf, wenn ältere Einträge fehlen: nachladen, solange
    /// der Chat unter seinem Limit ist.
    @ViewBuilder
    private var olderHeader: some View {
        Group {
            if session.chat.canLoadOlder {
                Button {
                    olderAnchor = session.chat.items.first?.id
                    follow.jumped()
                    client.loadOlder(session.id)
                } label: {
                    if olderAnchor != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Ältere Nachrichten laden", systemImage: "arrow.up.circle")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!client.state.isReady || session.chat.loading)
            } else {
                Text("Ältere Nachrichten ausgeblendet (höchstens \(Chat.limit) Einträge)")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity)
    }

    /// Ob der Verlauf weiß ist (`ChatFollow.isBlank`). Neben der Zählung der
    /// gebauten Zeilen zählt, ob gerade eine Zeile im Bild gemessen wurde:
    /// Nach dem Wiederöffnen stimmt die Zählung nicht (siehe dort).
    private func isBlank(builtRows: Int? = nil, itemCount: Int? = nil) -> Bool {
        ChatFollow.isBlank(builtRows: builtRows ?? self.builtRows, itemCount: itemCount ?? session.chat.items.count,
                           rowInView: layout.rowInView)
    }

    /// Der Verlauf ist weiß (`ChatFollow.isBlank`): an eine bestimmte Zeile
    /// springen, damit die LazyVStack sie baut. Wer folgt, an die letzte;
    /// wer weiter oben liest, an die zuletzt gebaute. Solange die Schätzung
    /// noch springt, verpufft ein einzelner Sprung, also nachfassen. Hilft
    /// auch das nicht (Einträge kamen im Hintergrund, 18:19), die
    /// LazyVStack neu aufbauen (`ChatFollow.rebuildsOnBlank`).
    private func recoverFromBlank(proxy: ScrollViewProxy) {
        guard !recovering else { return }
        recovering = true
        Task { @MainActor in
            defer { recovering = false }
            var attempt = 0
            while attempt < ChatFollow.blankRetries {
                try? await Task.sleep(for: .milliseconds(ChatFollow.blankRetryMs))
                // Im Hintergrund baut nichts; dort keine Versuche verbrauchen.
                // Beim Zurückkommen stößt `scenePhase` erneut an.
                guard scenePhase == .active else { return }
                guard isBlank() else { return }
                attempt += 1
                let rows = ChatRow.rows(of: session.chat.items, working: session.info.working)
                let target = follow.following ? rows.last?.id
                    : rows.first { $0.id == lastBuilt }?.id ?? rows.last?.id
                guard let target else { return }
                if ChatFollow.rebuildsOnBlank(attempt: attempt) {
                    // Die LazyVStack ganz neu aufbauen: Sie vergisst ihre
                    // Schätzungen und baut an der Stelle, an der man steht.
                    // Aufgeklappt bleibt, was aufgeklappt war (`ExpansionStore`).
                    lazyGeneration += 1
                    await Task.yield()
                }
                proxy.scrollTo(target, anchor: .bottom)
            }
        }
    }

    /// Zurück an die Lesestelle, Schritt für Schritt wie mit dem Finger
    /// (`ReadingSpot.nextStep`): Ein Sprung zur ID der Zeile landet viele
    /// Zeilen daneben, weil die LazyVStack ihre Lage anders schätzt, als sie
    /// dann baut (im Simulator gemessen). Ein Schritt je Frame, höchstens
    /// `ChatFollow.resumeSteps`; so fängt es auch ab, dass der Push-Übergang
    /// den Versatz anfangs zurücksetzt. Kein Nachziehen bei Größenänderungen
    /// (siehe `ChatFollow.anchorsEnd`); scrollt Simon selbst, ist Schluss.
    private func resume(at spot: ReadingSpot) {
        let order = ChatRow.rows(of: session.chat.items, working: session.info.working).map(\.id)
        Task { @MainActor in
            var settled = 0
            var stride = ReadingSpot.Stride()
            for _ in 0..<ChatFollow.resumeSteps {
                try? await Task.sleep(for: .milliseconds(16))
                guard !follow.following, follow.phase != .user else { return }
                let fresh = layout.fresh
                let topRow = ReadingSpot.at(visibleTop: layout.visibleTop, spans: fresh)?.rowID
                switch spot.nextStep(visibleTop: layout.visibleTop, viewHeight: layout.viewHeight,
                                     topRow: topRow, span: fresh[spot.rowID], order: order, stride: stride.length) {
                case .scroll(let top):
                    settled = 0
                    stride.stepped(from: layout.visibleTop, to: top, viewHeight: layout.viewHeight)
                    position.scrollTo(y: top)
                case .arrived:
                    // Ein paar Frames ruhig: angekommen.
                    settled += 1
                    if settled >= ChatFollow.resumeSettledFrames { return }
                case .wait:
                    settled = 0
                case .gone:
                    return
                }
            }
        }
    }

    /// Sprung zu einem Suchtreffer; der Highlight-Rahmen verfärbt sich
    /// nach zwei Sekunden zurück.
    private func jump(to target: JumpTarget, proxy: ScrollViewProxy) {
        // Wer springt, liest dort: nicht mehr ans Ende folgen, sonst zieht
        // die nächste Höhenänderung (Streaming, Nachmessen) zurück nach unten.
        follow.jumped()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            proxy.scrollTo(target.rowID, anchor: .center)
        }
        Task { @MainActor in
            if target.itemID != target.rowID {
                // Treffer in einer Tool-Gruppe: Erst die Zeile zeigen, dann
                // die Gruppe im Sheet öffnen, dort am Treffer. Gewartet wird,
                // bis das Suchsheet ganz zu ist; sonst kommt das neue nicht.
                try? await Task.sleep(for: .milliseconds(500))
                guard jumpTarget == target else { return }
                openRun = ToolRunTarget(groupID: target.rowID, focusItem: target.itemID)
            }
            try? await Task.sleep(for: .seconds(2))
            if jumpTarget == target { jumpTarget = nil }
        }
    }

    /// Was beim Nachziehen zählt: sichtbare Höhe, Inhaltshöhe und ob die
    /// Ansicht hinter dem Ende des Inhalts steht.
    private struct Resize: Equatable {
        var container: Double
        var content: Double
        var pastEnd: Bool
    }

    private static func label(_ activity: ChatRow.Activity) -> String {
        switch activity {
        case .working: "Arbeitet…"
        case .thinking: "Denkt nach…"
        case .compacting: "Kompaktiert…"
        }
    }
}

extension ChatFollow.Scroll {
    /// Führt aus, was `ChatFollow` entschieden hat.
    @MainActor
    func perform(on position: Binding<ScrollPosition>, reduceMotion: Bool) {
        switch self {
        case .stay:
            break
        case .toEnd:
            position.wrappedValue.scrollTo(edge: .bottom)
        case .toEndAnimated:
            // Text kommt in Stücken: sanft nachziehen statt springen.
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                position.wrappedValue.scrollTo(edge: .bottom)
            }
        }
    }
}

/// Wo die gebauten Zeilen des Verlaufs liegen (Inhaltskoordinaten) und wo
/// die sichtbare Oberkante steht, für die Lesestelle. Keine beobachtete
/// Eigenschaft: Geschrieben wird beim Messen und bei jedem Scroll-Frame,
/// das ließe sonst den Verlauf neu rechnen.
final class TranscriptLayout {
    static let space = "transcript"
    var visibleTop: Double = 0
    var viewHeight: Double = 0
    /// Zählt die Messungen des ScrollViews (jeder Scroll-Frame).
    var pass = 0
    private var frames: [String: ReadingSpot.Span] = [:]
    private var seen: [String: Int] = [:]

    func measured(_ row: String, _ span: ReadingSpot.Span) {
        frames[row] = span
        seen[row] = pass
    }

    /// Die zuletzt gemessenen Zeilen. Ältere Lagen können überholt sein: Die
    /// LazyVStack hält Zeilen außerhalb des Bilds mit alter Lage, und weil
    /// onDisappear nach dem Wiederöffnen nicht ankommt, räumt nichts auf.
    var fresh: [String: ReadingSpot.Span] {
        frames.filter { seen[$0.key, default: .min] >= pass - 2 }
    }

    /// Ob eine frisch gemessene Zeile ins Bild reicht (`ChatFollow.isBlank`).
    var rowInView: Bool {
        fresh.values.contains { $0.maxY > visibleTop && $0.minY < visibleTop + viewHeight }
    }
}

/// Die Statuszeilen der Extensions. Eigene View, weil sie `session.chat`
/// liest und sonst den ganzen Chat bei jedem Token neu rechnen ließe.
struct ExtensionStatus: View {
    let session: SessionState

    var body: some View {
        if let ui = session.chat.extensionUI, !ui.statuses.isEmpty {
            StatusLine(ui: ui)
        }
    }
}

/// Welche Tool-Gruppe das Sheet zeigt, und an welchem Eintrag es öffnet
/// (Suchtreffer).
struct ToolRunTarget: Identifiable, Equatable {
    let groupID: String
    var focusItem: String?
    var id: String { groupID }
}

/// Eine Tool-Gruppe im Sheet: jeder Aufruf mit Befehl, Ausgabe und Diff zum
/// Aufklappen, außerhalb des Verlaufs. Liest die Gruppe live aus dem Chat
/// (`ChatRow.sheetItems`), wächst also mit, solange pi arbeitet. Ein
/// VStack statt LazyVStack: Eine Gruppe hat Dutzende Zeilen, nicht
/// Tausende, und so gibt es hier keine Höhenschätzung, die springt.
struct ToolRunSheet: View {
    let session: SessionState
    let target: ToolRunTarget
    @Environment(\.dismiss) private var dismiss
    /// Der Suchtreffer leuchtet kurz auf.
    @State private var highlight: String?

    var body: some View {
        let items = ChatRow.sheetItems(groupID: target.groupID, in: session.chat.items, working: session.info.working)
        let summary = items.map(ToolGroupSummary.init(of:))
        NavigationStack {
            Group {
                if let items, !items.isEmpty {
                    list(items, running: summary?.working == true)
                } else {
                    ContentUnavailableView("Nicht mehr im Verlauf", systemImage: "hammer",
                                           description: Text("Die Befehle stehen nach dem Kompaktieren oder Neuladen nicht mehr im Chat."))
                }
            }
            .navigationTitle(title(summary))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let items {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(title(summary)).font(.headline)
                            Text(ToolGroupView.took(items))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }

    private func list(_ items: [ChatItem], running: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        ChatItemView(item: item).equatable()
                            .id(item.id)
                            .background {
                                if highlight == item.id {
                                    Color.yellow.opacity(0.15)
                                }
                            }
                    }
                }
                .padding()
            }
            // Öffnet beim Neuesten; solange pi arbeitet, bleibt das Ende
            // stehen, wenn neue Aufrufe dazukommen.
            .defaultScrollAnchor(target.focusItem == nil ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(running ? .bottom : .top, for: .sizeChanges)
            .task {
                guard let focus = target.focusItem else { return }
                highlight = focus
                try? await Task.sleep(for: .milliseconds(100))
                proxy.scrollTo(focus, anchor: .center)
                try? await Task.sleep(for: .seconds(2))
                withAnimation { highlight = nil }
            }
        }
    }

    private func title(_ summary: ToolGroupSummary?) -> String {
        guard let summary else { return "Befehle" }
        return summary.working ? "Arbeitet… (\(summary.toolCount))" : ToolGroupView.count(summary.toolCount)
    }
}
