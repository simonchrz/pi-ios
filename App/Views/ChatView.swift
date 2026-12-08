import PiKit
import SwiftUI
import UIKit

/// Welches Eingabefeld im Chat die Tastatur hat.
enum ChatFocus: Hashable {
    case composer
    case question(String)
}

/// Der Chat einer Session mit Eingabe, Fragen und Aktionen.
struct ChatView: View {
    let sessionID: String
    @Environment(PiClient.self) private var client
    @State private var error: String?
    @State private var showModels = false
    @State private var sheet: ChatSheet?
    @State private var confirmQuit = false
    @State private var toast: Toast?
    @State private var draft = ""
    /// Text, den der Chat wieder anbietet (Abzweigen); der Composer übernimmt ihn.
    @State private var prefill: String?
    @State private var renaming = false
    @State private var newName = ""
    @State private var position = ScrollPosition(edge: .bottom)
    /// Der Chat folgt dem Ende, solange Simon nicht nach oben gescrollt hat.
    @State private var following = true
    @State private var atBottom = true
    @State private var scrolling = false
    /// Bis der Verlauf beim Öffnen einmal ganz da ist, geht es immer ans Ende;
    /// danach entscheidet `following`.
    @State private var initialLoad = true
    /// Höhe des Fragebereichs; gedeckelt, damit Composer und Verlauf
    /// auch bei langen Fragebögen nicht vom Bildschirm rutschen.
    @State private var questionsHeight: CGFloat = 0
    /// Höchste Höhe des Fragebereichs, danach scrollt er selbst.
    static let questionMaxHeight: CGFloat = 340
    /// Suchsheet und Sprungziel für den Highlight-Rahmen.
    @State private var showSearch = false
    @State private var jumpID: String?
    @FocusState private var focus: ChatFocus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var session: SessionState? { client.sessions[sessionID] }

    var body: some View {
        if let session {
            ScrollViewReader { proxy in
                content(session)
                    .onChange(of: jumpID) { _, id in
                        jump(to: id, proxy: proxy)
                    }
            }
        } else {
            ContentUnavailableView("Session beendet", systemImage: "xmark.circle")
        }
    }

    private func content(_ session: SessionState) -> some View {
        let info = session.info
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if session.chat.truncated {
                    Text("Ältere Nachrichten ausgeblendet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                ForEach(rows(of: session.chat.items, working: info.working)) { row in
                    Group {
                        switch row {
                        case .item(let item):
                            if case .user(let text, _, _, _) = item.content {
                                ChatItemView(item: item).equatable()
                                    .contextMenu { userMenu(item, text: text, info: info) }
                            } else {
                                ChatItemView(item: item).equatable()
                            }
                        case .toolGroup(let items):
                            ToolGroupView(items: items)
                        }
                    }
                    .background {
                        if jumpID == row.id {
                            Color.yellow.opacity(0.15)
                        }
                    }
                }
                if info.working, !(session.chat.items.last.map(isStreaming) ?? false) {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(info.compacting ? "Kompaktiert…" : "Arbeitet…").foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollGeometryChange(for: Bool.self) { geo in
            // Der contentInsets-Term muss fort: Sobald die Tastatur offen
            // ist, schiebt SwiftUI einen unteren Insets nach, und die
            // Bedingung wäre nicht erreichbar — der Knopf stünde dann
            // fälschlich über dem Ende, obwohl man ganz unten ist.
            geo.visibleRect.maxY >= geo.contentSize.height - 48
        } action: { _, bottom in
            atBottom = bottom
            // Nur was Simon selbst scrollt, entscheidet übers Folgen;
            // wachsender Inhalt allein schiebt das Ende kurz aus dem Bild.
            if scrolling { following = bottom }
        }
        .onScrollPhaseChange { old, phase in
            scrolling = phase != .idle && phase != .animating
            // Nur ein Scrollen, das Simon selbst beendet, entscheidet übers
            // Folgen. Endet ein programmatisches scrollTo (.animating) kurz
            // vor dem Ende, weil die LazyVStack ihre Zeilen erst danach misst,
            // darf das das Folgen nicht abschalten: sonst zieht nichts mehr
            // nach, und die letzte Nachricht bleibt unter dem Eingabefeld.
            if phase == .idle, old != .animating { following = atBottom }
        }
        .onScrollGeometryChange(for: CGSize.self) { geo in
            CGSize(width: geo.containerSize.height, height: geo.contentSize.height)
        } action: { old, new in
            // Inhalt wächst (Streaming, Nachlauf des Verlaufs) oder die
            // Tastatur kommt: unten bleiben. Die gemessene Höhe ist das
            // echte „fertig gerendert“-Zeichen — deshalb zieht hier nach,
            // sobald die LazyVStack ihre Zeilen gemessen hat, statt auf
            // Timer zu warten.
            if following, !scrolling, new != old {
                // Text kommt in Stücken: sanft nachziehen statt springen.
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { position.scrollTo(edge: .bottom) }
            }
        }
        .onChange(of: session.chat.items.count) { _, new in
            // Beim Wiederbetreten einer Session kommt der Verlauf
            // nacheilend herein; ohne diesen Nachzug bleibt das ScrollView
            // leer, bis man erst einmal scrollt.
            // Danach gilt das nur, solange Simon nicht nach oben gescrollt hat:
            // Neue Einträge (etwa Tool-Aufrufe beim Streaming) reißen ihn
            // sonst aus dem, was er gerade liest.
            guard new > 0, initialLoad || following else { return }
            if initialLoad { following = true }
            position.scrollTo(edge: .bottom)
        }
        .onChange(of: session.chat.loading, initial: true) { _, loading in
            // Erst wenn der komplette Verlauf da ist, unten einpendeln —
            // der Nachlauf, falls die LazyVStack ihre Zeilen später misst,
            // kommt aus dem Inhalts-Beobachter oben, nicht aus Timern.
            guard !loading else { return }
            let first = initialLoad
            initialLoad = false
            guard first || following else { return }
            position.scrollTo(edge: .bottom)
        }
        .onChange(of: session.chat.items.last?.id) { _, _ in
            // Eigener Prompt: wieder ans Ende, auch wenn vorher nach oben gescrollt.
            if session.chat.items.last?.isUser == true {
                following = true
                withAnimation { position.scrollTo(edge: .bottom) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        // Ein Tipp in den Verlauf schließt die Tastatur. Gleichzeitig, damit
        // Knöpfe, aufklappbare Tool-Zeilen und Links weiter reagieren.
        .simultaneousGesture(TapGesture().onEnded { focus = nil })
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                let queued = client.queuedPrompts(for: sessionID)
                if queued > 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "clock")
                        Text(queued == 1 ? "1 Nachricht wartet auf die Verbindung"
                                         : "\(queued) Nachrichten warten auf die Verbindung")
                        Spacer(minLength: 4)
                        Button("Verwerfen", role: .destructive) { client.discardQueued(for: sessionID) }
                            .font(.footnote)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .transition(.opacity)
                }
                if info.compacting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Kontext wird kompaktiert…")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .transition(.opacity)
                }
                if let ui = session.chat.extensionUI, !ui.statuses.isEmpty {
                    StatusLine(ui: ui)
                }
                if !info.questions.isEmpty {
                    // Der Fragebereich bekommt eine eigene, gedeckelte
                    // Scrollfläche: Sonst wächst er mit langen Fragebögen
                    // und presst Verlauf und Composer vom Bildschirm.
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(info.questions) { q in
                                QuestionCard(question: q, sessionID: sessionID, onError: { error = $0 }, focus: $focus)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { geo in geo.size.height } action: { h in
                            questionsHeight = h
                        }
                    }
                    .frame(height: min(questionsHeight, Self.questionMaxHeight))
                }
                Composer(sessionID: sessionID, working: info.working, onError: { error = $0 },
                         acceptsImages: session.acceptsImages, focus: $focus, text: $draft, prefill: $prefill,
                         commands: SlashCommands.available(remote: session.commands, takes: info.takes),
                         sessionCommands: session.commands, takes: info.takes,
                         acceptsFiles: info.requests.contains("attachment_chunk"),
                         onCommand: { perform($0, info: info) })
            }
            .background(.bar)
            // Schwebender Knopf nach unten: kommt, wenn Simon nicht am
            // Ende steht, und springt dann ans Ende zurück.
            .overlay(alignment: .topTrailing) {
                Button {
                    following = true
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                        position.scrollTo(edge: .bottom)
                    }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(.regularMaterial, in: .circle)
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                }
                .padding(.trailing, 16)
                .offset(y: -52)
                .opacity(atBottom ? 0 : 1)
                .allowsHitTesting(!atBottom)
                .animation(.easeOut(duration: 0.2), value: atBottom)
            }
        }
        .navigationTitle(info.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(info.title).font(.headline).lineLimit(1)
                    Text(headerLine(info)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
            }
            ToolbarItem(placement: .topBarTrailing) { actions(info) }
        }
        .animation(.default, value: info.compacting)
        .overlay(alignment: .top) {
            if let toast {
                ToastView(toast: toast)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { if self.toast?.id == toast.id { self.toast = nil } }
                    }
                    .onTapGesture { withAnimation { self.toast = nil } }
            }
        }
        .sheet(isPresented: $showModels) {
            NavigationStack { ModelPickerView(sessionID: sessionID) }
        }
        .sheet(isPresented: $showSearch) {
            ChatSearchSheet(items: session.chat.items) { itemID in
                showSearch = false
                jumpID = rowID(for: itemID, working: session.info.working) ?? itemID
            }
        }
        .sheet(item: $sheet) { which in
            NavigationStack {
                switch which {
                case .resume:
                    ResumeView(sessionID: sessionID) { show("Session fortgesetzt") }
                case .tree:
                    TreeView(sessionID: sessionID) { show("Zweig gewechselt") }
                case .stats:
                    StatsView(sessionID: sessionID)
                }
            }
        }
        .confirmationDialog("pi beenden?", isPresented: $confirmQuit, titleVisibility: .visible) {
            Button("Beenden", role: .destructive) {
                run("pi beendet") { try await client.stop(sessionID) }
            }
        } message: {
            Text("Der pi-Prozess dieser Session endet, wie mit /quit im Terminal.")
        }
        .alert("Umbenennen", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Abbrechen", role: .cancel) {}
            Button("Speichern") { run { try await client.rename(sessionID, to: newName) } }
        }
        .onChange(of: session.queueError) { _, message in
            // Ein vorgemerkter Prompt, den pi nach dem Wiederverbinden ablehnte.
            guard let message else { return }
            error = "Vorgemerkte Nachricht nicht gesendet: \(message)"
            client.clearQueueError(for: sessionID)
        }
        .alert("Fehler", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .onAppear { client.open(sessionID) }
        .onChange(of: client.state) { _, state in
            if state.isReady { client.open(sessionID) }
        }
    }

    private func actions(_ info: SessionInfo) -> some View {
        Menu {
            Button("Modell wählen", systemImage: "cpu") { showModels = true }
                .disabled(!info.takes("list_models"))
            Menu("Thinking: \(info.thinking?.label ?? "–")") {
                ForEach(ThinkingLevel.allCases) { level in
                    Button {
                        run { try await client.setThinking(level, for: sessionID) }
                    } label: {
                        if info.thinking == level { Label(level.label, systemImage: "checkmark") } else { Text(level.label) }
                    }
                }
            }
            .disabled(!info.takes("set_thinking_level"))
            Divider()
            Button("Umbenennen", systemImage: "pencil") {
                newName = info.name
                renaming = true
            }
            .disabled(!info.takes("rename"))
            Button("Kontext kompaktieren", systemImage: "arrow.down.right.and.arrow.up.left") {
                run { try await client.compact(sessionID) }
            }
            .disabled(info.working || !info.takes("compact"))
            Button("Extensions neu laden", systemImage: "arrow.clockwise") {
                run("Neu geladen") { try await client.reload(sessionID) }
            }
            .disabled(info.working || !info.takes("reload"))
            Button("Neue Session", systemImage: "plus.bubble") {
                run { try await client.newSession(sessionID) }
            }
            .disabled(info.working || !info.takes("new_session"))
            Divider()
            Button("Statistik", systemImage: "chart.bar") { sheet = .stats }
                .disabled(!info.takes("stats_request"))
            Button("Session fortsetzen…", systemImage: "clock.arrow.circlepath") { sheet = .resume }
                .disabled(!info.takes("list_past_sessions") || !info.takes("resume"))
            Button("Zweige…", systemImage: "arrow.triangle.branch") { sheet = .tree }
                .disabled(!info.takes("list_tree") || !info.takes("navigate_tree"))
            Divider()
            Button("Pi beenden", systemImage: "power", role: .destructive) {
                confirmQuit = true
            }
            .disabled(!info.takes("stop"))
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    /// Sprung zu einem Suchtreffer; der Highlight-Rahmen verfärbt sich
    /// nach zwei Sekunden zurück.
    private func jump(to id: String?, proxy: ScrollViewProxy) {
        guard let id else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            proxy.scrollTo(id, anchor: .center)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if jumpID == id { jumpID = nil }
        }
    }

    /// Die Zeilen-ID, in der der Eintrag steckt — Gruppen zählen als ihre
    /// Anfangszeile.
    private func rowID(for itemID: String, working: Bool) -> String? {
        guard let session else { return nil }
        for row in rows(of: session.chat.items, working: working) {
            switch row {
            case .item(let item) where item.id == itemID:
                return row.id
            case .toolGroup(let group) where group.contains(where: { $0.id == itemID }):
                return row.id
            default:
                continue
            }
        }
        return nil
    }

    private func headerLine(_ info: SessionInfo) -> String {
        var parts: [String] = []
        if let model = info.model { parts.append(model.displayName) }
        if let use = info.contextUse { parts.append("\(Int((use * 100).rounded())) % Kontext") }
        if let cost = info.cost, cost > 0 { parts.append(String(format: "$%.2f", cost)) }
        return parts.joined(separator: " · ")
    }

    private func isStreaming(_ item: ChatItem) -> Bool {
        switch item.content {
        case .assistant(_, let streaming, _, _, _, _): streaming
        case .tool(_, _, _, let outcome): outcome == nil
        default: false
        }
    }

    /// Zeilen des Chats: aufeinanderfolgende Tool-Aufrufe einer zusammenhängenden
    /// Arbeit werden zu einer Gruppe, sonst steht jeder Eintrag allein.
    private enum Row: Identifiable {
        case item(ChatItem)
        case toolGroup([ChatItem])

        var id: String {
            switch self {
            case .item(let item): item.id
            case .toolGroup(let items): "group-\(items.first?.id ?? "")"
            }
        }
    }

    private func rows(of items: [ChatItem], working: Bool) -> [Row] {
        var out: [Row] = []
        var group: [ChatItem] = []
        /// Löst die Gruppe auf. Läuft die Arbeit noch, bleibt der gerade
        /// laufende Aufruf als eigene Zeile sichtbar.
        func flush() {
            var tools = group
            let calls = tools.reduce(0) { n, item in
                if case .tool = item.content { n + 1 } else { n }
            }
            if working, let last = tools.last,
               case .tool(_, _, _, let outcome) = last.content, outcome == nil {
                if calls >= 3 { out.append(.toolGroup(Array(tools.dropLast()))) }
                out.append(.item(tools.removeLast()))
            }
            if !tools.isEmpty {
                if calls >= 2 { out.append(.toolGroup(tools)) }
                else { for item in tools { out.append(.item(item)) } }
            }
            group = []
        }
        for (index, item) in items.enumerated() {
            switch item.content {
            case .tool:
                group.append(item)
            case .assistant(let blocks, _, _, _, _, _) where isThinkingOnly(blocks):
                // Zwischen zwei Tools stört der Gedanke nichts.
                group.append(item)
            case .assistant:
                // Erzähltext („Ich schaue mir das an…“) gehört in die
                // laufende Gruppe, sobald weiter Tool-Aufrufe folgen.
                // Sonst steht er allein und beendet die Arbeit.
                if !group.isEmpty, hasToolAhead(items, after: index) {
                    group.append(item)
                } else {
                    flush()
                    out.append(.item(item))
                }
            case .user:
                flush()
                out.append(.item(item))
            default:
                flush()
                out.append(.item(item))
            }
        }
        flush()
        return out
    }

    /// Ob hinter `index` noch ein Tool-Aufruf folgt (Gedanken zählen nicht).
    private func hasToolAhead(_ items: [ChatItem], after index: Int) -> Bool {
        for item in items.dropFirst(index + 1) {
            switch item.content {
            case .tool:
                return true
            case .assistant(let blocks, _, _, _, _, _) where isThinkingOnly(blocks):
                continue
            default:
                return false
            }
        }
        return false
    }

    /// Ob ein Assistenz-Eintrag nur Gedankensblöcke (kein Antworttext) trägt.
    private func isThinkingOnly(_ blocks: [ContentBlock]) -> Bool {
        !blocks.isEmpty && blocks.allSatisfy { $0.kind == .thinking }
    }

    private func run(_ success: String? = nil, _ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                if let success { show(success) }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func show(_ message: String, icon: String = "checkmark.circle.fill") {
        withAnimation { toast = Toast(message: message, icon: icon) }
    }

    /// Ein Slash-Befehl aus dem Eingabefeld.
    private func perform(_ action: SlashAction, info: SessionInfo) {
        switch action {
        case .compact(let instructions):
            run("Kontext kompaktiert") { try await client.compact(sessionID, instructions: instructions) }
        case .newSession:
            run("Neue Session") { try await client.newSession(sessionID) }
        case .showModels:
            showModels = true
        case .setModel(let query):
            run { try await setModel(matching: query) }
        case .thinking(let level):
            run("Thinking: \(level.label)") { try await client.setThinking(level, for: sessionID) }
        case .showRename:
            newName = info.name
            renaming = true
        case .rename(let name):
            run("Umbenannt in „\(name)“") { try await client.rename(sessionID, to: name) }
        case .reload:
            run("Neu geladen") { try await client.reload(sessionID) }
        case .clone:
            run("Session kopiert") { try await client.clone(sessionID) }
        case .showResume:
            sheet = .resume
        case .showTree:
            sheet = .tree
        case .forkHint:
            show("Zum Abzweigen lange auf eine eigene Nachricht drücken.", icon: "hand.tap")
        case .showStats:
            sheet = .stats
        case .quit:
            confirmQuit = true
        case .prompt:
            // Geht im Eingabefeld als Prompt raus.
            break
        }
    }

    private func setModel(matching query: String) async throws {
        let (models, _) = try await client.models(sessionID)
        switch SlashCommands.matchModel(query, in: models) {
        case .unique(let choice):
            try await client.setModel(choice.model, for: sessionID)
            show("Modell: \(choice.model.displayName)")
        case .none:
            throw PiError(code: .invalid, message: "Kein Modell passt zu „\(query)“. /model zeigt alle.")
        case .ambiguous(let hits):
            let names = hits.prefix(5).map(\.id).joined(separator: "\n")
            let more = hits.count > 5 ? "\n…" : ""
            throw PiError(code: .invalid, message: "Mehrere Modelle passen zu „\(query)“:\n\(names)\(more)")
        }
    }

    @ViewBuilder private func userMenu(_ item: ChatItem, text: String, info: SessionInfo) -> some View {
        if !text.isEmpty {
            Button("Kopieren", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
        }
        if let entry = item.entryID, info.takes("fork") {
            Button("Ab hier abzweigen", systemImage: "arrow.triangle.branch") {
                run("Abgezweigt: die Nachricht steht wieder im Eingabefeld") {
                    try await client.fork(at: entry, in: sessionID)
                    prefill = text
                    focus = .composer
                }
            }
            .disabled(info.working)
        }
    }
}

/// Die Sheets des Chats, die Slash-Befehle und das Menü öffnen.
enum ChatSheet: String, Identifiable {
    case resume, tree, stats
    var id: String { rawValue }
}

/// Eine kurze Rückmeldung oben im Chat.
struct Toast: Equatable {
    let id = UUID()
    let message: String
    let icon: String
}

struct ToastView: View {
    let toast: Toast

    var body: some View {
        Label(toast.message, systemImage: toast.icon)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: .capsule)
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(.horizontal)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// Status-Texte anderer pi-Extensions (pis Footer).
struct StatusLine: View {
    let ui: ExtensionUI

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(ui.statuses) { status in
                    Text(status.text).lineLimit(1)
                }
            }
            .padding(.horizontal)
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}
