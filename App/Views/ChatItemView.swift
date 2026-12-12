import PiKit
import SwiftUI
import UIKit

/// Ein Eintrag im Chat. Equatable, damit bei einem Delta nur der Eintrag
/// neu dargestellt wird, der sich geändert hat.
struct ChatItemView: View, Equatable {
    let item: ChatItem

    var body: some View {
        switch item.content {
        case .user(let text, let images, let attachments, let requestID):
            UserBubble(text: text, images: images, attachments: attachments,
                       pending: item.entryID == nil, sentFromHere: requestID != nil,
                       expansionKey: Expansion.Key.item(item.id))
        case .assistant(let blocks, let streaming, let stop, let error, _, _):
            AssistantView(blocks: blocks, streaming: streaming, stop: stop, error: error, itemID: item.id)
        case .tool(let name, let arguments, let progress, let outcome):
            switch ToolDisplay(name: name, arguments: arguments, outcome: outcome) {
            case .questionnaire(let call, let state):
                QuestionnaireToolView(call: call, state: state, durationMs: outcome?.durationMs, start: item.at)
            case .tool:
                ToolView(name: name, arguments: arguments, progress: progress, outcome: outcome, start: item.at,
                         expansionKey: Expansion.Key.item(item.id))
            }
        case .compaction(let summary, let tokensBefore):
            SystemNote(icon: "arrow.down.right.and.arrow.up.left",
                       title: "Kontext kompaktiert (vorher \(tokensBefore.formatted()) Tokens)", detail: summary,
                       expansionKey: Expansion.Key.item(item.id))
        case .branchSummary(let summary):
            SystemNote(icon: "arrow.triangle.branch", title: "Zusammenfassung des verlassenen Zweigs", detail: summary,
                       expansionKey: Expansion.Key.item(item.id))
        case .notification(let level, let text):
            Label(text, systemImage: level == .error ? "exclamationmark.octagon" : level == .warning ? "exclamationmark.triangle" : "info.circle")
                .font(.footnote)
                .foregroundStyle(level == .error ? .red : level == .warning ? .orange : .secondary)
        case .extensionMessage(let type, let text, let images):
            VStack(alignment: .leading, spacing: 6) {
                if !type.isEmpty { Text(type).font(.caption).foregroundStyle(.secondary) }
                MarkdownText(text: text)
                ImageStrip(images: images)
            }
            .padding(10)
            .background(.yellow.opacity(0.12), in: .rect(cornerRadius: 10))
        }
    }
}

struct UserBubble: View {
    let text: String
    let images: [ChatImage]
    let attachments: [ChatAttachment]
    let pending: Bool
    /// Ob die Nachricht von hier aus gesendet wurde (hat eine request_id).
    let sentFromHere: Bool
    /// Schlüssel im `ExpansionStore`; ohne bleibt der Zustand lokal.
    var expansionKey: String?

    @State private var localExpanded = false
    @Environment(\.expansionStore) private var store

    private var expandedBinding: Binding<Bool> {
        expansionBinding(store: store, key: expansionKey, local: $localExpanded)
    }
    private var expanded: Bool { expandedBinding.wrappedValue }

    private var collapseable: Bool { MessageCollapse.isCollapseable(text) }

    private var shownText: String { MessageCollapse.shown(text, expanded: expanded) }

    var body: some View {
        HStack {
            Spacer(minLength: 40)
            VStack(alignment: .trailing, spacing: 6) {
                ImageStrip(images: images)
                ForEach(attachments, id: \.self) { a in
                    Label(a.name, systemImage: "doc").font(.caption)
                }
                if !text.isEmpty {
                    // Kein textSelection: das Kontextmenü bietet Kopieren und Abzweigen.
                    Text(shownText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(pending ? 0.5 : 0.9), in: .rect(cornerRadius: 16))
                        .foregroundStyle(.white)
                    if collapseable {
                        Button(expanded ? "Weniger" : "Mehr") {
                            withAnimation(.snappy(duration: 0.2)) { expandedBinding.wrappedValue.toggle() }
                        }
                        .font(.caption)
                    }
                }
                // Von hier gesendet: solange pi sie nicht bestätigt hat,
                // steht darunter, dass sie noch zugestellt wird.
                if sentFromHere {
                    HStack(spacing: 4) {
                        if pending {
                            ProgressView().controlSize(.mini)
                            Text("Wird zugestellt…")
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Zugestellt")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct AssistantView: View {
    let blocks: [ContentBlock]
    let streaming: Bool
    let stop: StopReason?
    let error: String?
    /// Der Eintrag, für die Schlüssel der Gedanken und Notizen darin.
    var itemID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block.kind {
                case .thinking:
                    if !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ThinkingView(text: block.text, streaming: streaming,
                                     expansionKey: itemID.map { Expansion.Key.thinking(item: $0, block: index) })
                    }
                case .text:
                    RevealingText(text: block.text, streaming: streaming) { shown in
                        MarkdownText(shown)
                    }
                }
            }
            if stop == .aborted {
                Label("Abgebrochen", systemImage: "stop.circle").font(.footnote).foregroundStyle(.secondary)
            }
            if stop == .error || error != nil {
                let failure = ModelFailure(error)
                if case .contextOverflow(_, _, let raw) = failure {
                    // Kein echter Fehler: pi verwirft den Versuch, kompaktiert
                    // und schickt die Anfrage erneut (Zeile darunter).
                    SystemNote(icon: "gauge.with.dots.needle.100percent", title: failure.title,
                               detail: "pi verwirft diesen Versuch, kompaktiert den Kontext und schickt die Anfrage erneut.\n\n```\n\(raw)\n```",
                               expansionKey: itemID.map { Expansion.Key.note(item: $0, "overflow") })
                } else {
                    Label(failure.title, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            if stop == .length {
                Label("Antwort wegen Längenlimit abgeschnitten", systemImage: "scissors")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            // Ganze Antwort kopieren, sobald sie fertig ist. Ein Knopf statt
            // Kontextmenü: Langes Drücken gehört der Textauswahl.
            let answer = blocks.answerText
            if !streaming, !answer.isEmpty {
                CopyButton(text: answer, label: "Antwort kopieren")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Kopiert Text in die Zwischenablage und bestätigt kurz mit einem Haken.
struct CopyButton: View {
    let text: String
    let label: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(.rect)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Kopiert" : label)
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

struct ThinkingView: View {
    let text: String
    let streaming: Bool
    /// Schlüssel im `ExpansionStore`; ohne bleibt der Zustand lokal.
    var expansionKey: String?
    @State private var localExpanded = false
    @Environment(\.expansionStore) private var store

    private var expanded: Binding<Bool> {
        expansionBinding(store: store, key: expansionKey, local: $localExpanded)
    }

    var body: some View {
        SelectableDisclosure(isExpanded: expanded) {
            RevealingText(text: text, streaming: streaming) { shown in
                MarkdownBlockView.fading(AttributedString(shown.text),
                                         before: shown.settledPrefix.map { AttributedString(String($0)) },
                                         fresh: .init(before: nil, opacity: shown.opacity))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            Label(streaming ? "Denkt nach…" : "Gedanken", systemImage: "brain")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Aufeinanderfolgende Tool-Aufrufe einer Arbeit, eingeklappt zu einer
/// Zeile („12 Befehle ausgeführt“), ausklappbar wie in der Claude-App.
struct ToolGroupView: View {
    let items: [ChatItem]
    /// Ein Suchtreffer liegt in der Gruppe: aufklappen.
    var reveal = false
    /// Schlüssel im `ExpansionStore`; ohne bleibt der Zustand lokal.
    var expansionKey: String?
    @State private var localExpanded = false
    @Environment(\.expansionStore) private var store

    private var expanded: Binding<Bool> {
        expansionBinding(store: store, key: expansionKey, local: $localExpanded)
    }

    private var summary: ToolGroupSummary { ToolGroupSummary(of: items) }

    private var working: Bool { summary.working }

    var body: some View {
        DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    // Sprungziel der Suche innerhalb der Gruppe.
                    ChatItemView(item: item).equatable().id(item.id)
                }
            }
        } label: {
            HStack(spacing: 8) {
                if working {
                    ProgressView().controlSize(.mini)
                } else if summary.failedCount > 0 {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.footnote)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.footnote)
                }
                Text(working ? "Arbeitet…"
                             : "\(summary.toolCount) \(summary.toolCount == 1 ? "Befehl ausgeführt" : "Befehle ausgeführt")")
                    .font(.footnote.bold())
                if summary.failedCount > 0 {
                    Text("\(summary.failedCount) fehlgeschlagen")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(Self.took(items))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 8))
        .onChange(of: reveal, initial: true) { _, reveal in
            if reveal { expanded.wrappedValue = true }
        }
    }

    /// Die Dauer der Gruppe: vom ersten Aufruf bis zum letzten Ergebnis —
    /// die Phasendauer inklusive der Denkpausen dazwischen. Nicht die
    /// Länge des einzelnen schnellsten Befehls.
    private static func took(_ items: [ChatItem]) -> String {
        DurationText.span(of: items).map(DurationText.short) ?? ""
    }
}

struct ToolView: View {
    let name: String
    let arguments: String
    let progress: String?
    let outcome: ToolOutcome?
    /// Seit wann der Aufruf läuft: für die Laufzeit, solange er läuft.
    var start: Date = .now
    /// Schlüssel im `ExpansionStore`; ohne bleibt der Zustand lokal.
    var expansionKey: String?
    @State private var localExpanded = false
    @Environment(\.expansionStore) private var store

    private var expanded: Binding<Bool> {
        expansionBinding(store: store, key: expansionKey, local: $localExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if !arguments.isEmpty, arguments != "{}" {
                    CodeBlock(language: "Argumente", code: ToolDisplay.prettyJSON(arguments))
                }
                if let outcome {
                    if !outcome.diff.isEmpty {
                        DiffView(diff: outcome.diff)
                    } else if !outcome.text.isEmpty {
                        CodeBlock(language: outcome.isError ? "Fehler" : "Ergebnis", code: ToolDisplay.clipLines(outcome.text))
                    }
                    ImageStrip(images: outcome.images)
                } else if let progress, !progress.isEmpty {
                    CodeBlock(language: "Ausgabe bisher", code: ToolDisplay.clipLines(progress))
                }
            }
        } label: {
            // Ein laufender Aufruf, der nur wartet (CI, sleep-Schleife), sagt
            // worauf, statt den abgeschnittenen Befehl zu zeigen.
            let wait = outcome == nil ? WaitActivity.detect(tool: name, arguments: arguments) : nil
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    status
                    if let wait {
                        Text(wait.label)
                            .font(.footnote.bold())
                            .lineLimit(1)
                    } else {
                        Text(name.isEmpty ? "Tool" : name).font(.footnote.bold())
                        Text(ToolDisplay.summary(arguments: arguments))
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if let ms = outcome?.durationMs {
                        Text(Self.took(ms)).font(.caption2).foregroundStyle(.tertiary)
                    } else if outcome == nil {
                        RunningClock(start: start)
                    }
                }
                // Was der Befehl zuletzt ausgab, ohne aufzuklappen.
                if outcome == nil, let line = ToolOutputLine.last(in: progress) {
                    Text(line)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 22)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 8))
    }

    @ViewBuilder private var status: some View {
        if let outcome {
            let failed = outcome.isError || (outcome.exitCode ?? 0) != 0
            Image(systemName: failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(failed ? .red : .green)
                .font(.footnote)
        } else {
            ProgressView().controlSize(.mini)
        }
    }

    /// Dauer kurz: „1.2s“, „42s“, „54m 2s“, „1h 3m“ (`DurationText`).
    static func took(_ ms: UInt32) -> String {
        DurationText.short(ms: ms)
    }
}

struct DiffView: View {
    let diff: String

    /// Die Zeilen eines Diff sind fertig, ändern sich aber nie; der Verlauf
    /// zeichnet aber oft neu (Streaming, Auf-/Zuklappen). Also einmal pro
    /// Diff merken statt bei jedem Render neu parsen.
    private static let lineCache = SmallCache<String, [DiffLines.Line]>(capacity: 8)

    var body: some View {
        let lines = Self.lineCache.value(for: diff) { DiffLines.lines(of: $0) }
        return ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(.caption.monospaced())
                        .foregroundStyle(line.kind == .hunk ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(background(line.kind))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    private func background(_ kind: DiffLines.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.18)
        case .removed: .red.opacity(0.18)
        default: .clear
        }
    }
}

/// Wie `DisclosureGroup`, aber für Inhalt mit `.textSelection(.enabled)`:
/// Der Tippbereich der Textauswahl reicht ein Stück über den Text hinaus
/// in die Kopfzeile und gewinnt in einer `DisclosureGroup` dort. Aufgeklappt
/// ließen sich Gedanken und Systemnotizen so nicht mehr zuklappen (Simulator:
/// nur ein Tipp an die Oberkante der Kopfzeile kam an). Hier ist die
/// Kopfzeile ein eigener Knopf, der über dem Inhalt liegt (`zIndex`).
struct SelectableDisclosure<Content: View, Label: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    label()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityValue(isExpanded ? "Aufgeklappt" : "Zugeklappt")
            .zIndex(1)
            if isExpanded {
                content()
            }
        }
    }
}

struct SystemNote: View {
    let icon: String
    let title: String
    let detail: String
    /// Schlüssel im `ExpansionStore`; ohne bleibt der Zustand lokal.
    var expansionKey: String?
    @State private var localExpanded = false
    @Environment(\.expansionStore) private var store

    private var expanded: Binding<Bool> {
        expansionBinding(store: store, key: expansionKey, local: $localExpanded)
    }

    var body: some View {
        SelectableDisclosure(isExpanded: expanded) {
            MarkdownText(text: detail).font(.footnote)
        } label: {
            Label(title, systemImage: icon).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct ImageStrip: View {
    let images: [ChatImage]
    /// Das angetippte Bild, groß in der Vorschau.
    @State private var zoomed: ZoomImage?
    /// Verkleinerte Bilder in derselben Reihenfolge wie `images` (siehe
    /// `ChatImageCache`); nil, solange eines noch lädt oder nicht kam.
    @State private var thumbs: [UIImage?] = []
    /// Ob das Laden durchgelaufen ist: nil davor heißt „läuft“, danach
    /// „nicht übertragen“.
    @State private var loaded = false

    var body: some View {
        Group {
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(images.enumerated()), id: \.offset) { offset, image in
                            cell(offset, image)
                        }
                    }
                }
            }
        }
        // Verkleinern kostet ~130 ms pro Bild und gehört nicht auf den Main
        // Thread; der Cache hält das Ergebnis für Rückkehr und Neubau.
        .task(id: images) { await load() }
        .fullScreenCover(item: $zoomed) { preview in
            ImagePreview(chat: preview.chat)
        }
    }

    @ViewBuilder
    private func cell(_ offset: Int, _ image: ChatImage) -> some View {
        if thumbs.indices.contains(offset), let ui = thumbs[offset] {
            Image(uiImage: ui)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 220)
                .clipShape(.rect(cornerRadius: 8))
                .onTapGesture { zoomed = ZoomImage(chat: image) }
                .accessibilityAddTraits(.isButton)
        } else if loaded {
            Label("Bild nicht übertragen", systemImage: "photo")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Rectangle()
                .fill(.quaternary)
                .frame(width: 220, height: 220)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityLabel("Bild wird geladen")
        }
    }

    private func load() async {
        let images = self.images
        loaded = false
        thumbs = Array(repeating: nil, count: images.count)
        var out: [UIImage?] = Array(repeating: nil, count: images.count)
        await withTaskGroup(of: (Int, UIImage?).self) { group in
            for (offset, image) in images.enumerated() {
                group.addTask { (offset, await ChatImageCache.thumbnail(image.data)) }
            }
            for await (offset, ui) in group { out[offset] = ui }
        }
        thumbs = out
        loaded = true
    }
}

/// Ein angetipptes Bild, einmalig antippbar.
private struct ZoomImage: Identifiable {
    let chat: ChatImage
    var id: ChatImage { chat }
}

/// Ein angetipptes Bild groß; Antippen schließt wieder. Die große Variante
/// kommt aus dem Cache (siehe `ChatImageCache.large`), bis sie da ist, steht
/// ein Ladezeiger.
struct ImagePreview: View {
    let chat: ChatImage
    @State private var image: UIImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding()
            } else {
                ProgressView()
            }
        }
        .contentShape(.rect)
        .onTapGesture { dismiss() }
        .task { image = await ChatImageCache.large(chat.data) }
    }
}

/// Laufzeit eines laufenden Tool-Aufrufs, sekündlich: „4:12“.
struct RunningClock: View {
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            Text(CompactionProgress.clock(context.date.timeIntervalSince(start)))
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
        }
    }
}
