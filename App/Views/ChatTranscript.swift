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

    var body: some View {
        let info = session.info
        ScrollViewReader { proxy in
            transcript(info)
                .onChange(of: builtRows) { _, n in
                    if ChatFollow.isBlank(builtRows: n, itemCount: session.chat.items.count) {
                        recoverFromBlank(proxy: proxy)
                    }
                }
                // Weiß geworden, während die App im Hintergrund war: Die Zahl
                // der gebauten Zeilen ändert sich dann nicht mehr, also beim
                // Zurückkommen und bei neuen Einträgen selbst nachsehen.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, ChatFollow.isBlank(builtRows: builtRows, itemCount: session.chat.items.count) {
                        recoverFromBlank(proxy: proxy)
                    }
                }
                .onChange(of: session.chat.items.count) { _, n in
                    if ChatFollow.isBlank(builtRows: builtRows, itemCount: n) {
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
                            // Liegt der Suchtreffer in der Gruppe, klappt sie auf.
                            ToolGroupView(items: items, reveal: jumpTarget.map { target in
                                target.rowID == row.id && items.contains { $0.id == target.itemID }
                            } ?? false, expansionKey: Expansion.Key.group(row.id))
                        }
                    }
                    .background {
                        if jumpTarget?.rowID == row.id {
                            Color.yellow.opacity(0.15)
                        }
                    }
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
            .id(lazyGeneration)
            .environment(\.expansionStore, expansion)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // Solange man folgt, hält SwiftUI das Ende selbst fest (Streaming,
        // einklappende Gruppen); Begründung bei `ChatFollow.anchorsEnd`.
        .defaultScrollAnchor(follow.anchorsEnd ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: Bool.self) { geo in
            ChatFollow.isAtBottom(visibleMaxY: geo.visibleRect.maxY, contentHeight: geo.contentSize.height)
        } action: { _, bottom in
            follow.bottomChanged(bottom)
        }
        .onScrollPhaseChange { _, phase in
            // Zur Ruhe gekommen und hinter dem Ende: zurück (`phaseChanged`).
            follow.phaseChanged(to: phase == .idle ? .idle : phase == .animating ? .animating : .user)
                .perform(on: $position, reduceMotion: reduceMotion)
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
        .onChange(of: session.chat.loading, initial: true) { _, loading in
            follow.loadingChanged(loading: loading).perform(on: $position, reduceMotion: reduceMotion)
        }
        .onChange(of: session.chat.items.last?.id) { _, _ in
            follow.lastItemChanged(isUser: session.chat.items.last?.isUser == true)
                .perform(on: $position, reduceMotion: reduceMotion)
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
                guard ChatFollow.isBlank(builtRows: builtRows, itemCount: session.chat.items.count) else { return }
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
                // Treffer in einer Tool-Gruppe: Sie klappt erst auf, wenn ihre
                // Zeile steht; danach zum Eintrag selbst.
                try? await Task.sleep(for: .milliseconds(350))
                guard jumpTarget == target else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                    proxy.scrollTo(target.itemID, anchor: .center)
                }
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
