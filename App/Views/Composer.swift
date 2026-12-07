import PhotosUI
import PiKit
import SwiftUI
import UIKit

/// Eingabe für Prompts. Läuft pi gerade, wird der Prompt nach dem Turn
/// ausgeführt; über das Menü des Senden-Knopfs unterbricht er stattdessen.
struct Composer: View {
    let sessionID: String
    let working: Bool
    let onError: (String) -> Void
    /// Ob das Modell Bilder annimmt; nil, wenn unbekannt.
    let acceptsImages: Bool?
    /// Gehört dem Chat, damit ein Tipp in den Verlauf die Tastatur schließt.
    var focus: FocusState<ChatFocus?>.Binding
    /// Gehört dem Chat, damit er Text wieder anbieten kann (Abzweigen).
    @Binding var text: String
    /// Die Slash-Befehle, die die Session gerade annimmt.
    let commands: [SlashCommand]
    /// Die Befehle der Session aus ListCommands; nil, solange unbekannt.
    let sessionCommands: [SlashCommand]?
    /// Welche Requests die Session annimmt.
    let takes: (String) -> Bool
    /// Führt einen eingebauten Befehl aus.
    let onCommand: (SlashAction) -> Void
    @Environment(PiClient.self) private var client
    @State private var refusal: Refusal?
    @State private var sending = false
    @State private var attachments: [Attachment] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showCamera = false

    /// Ein angehängtes Bild: das Original, verkleinert wird beim Senden.
    struct Attachment: Identifiable {
        let id = UUID()
        let data: Data
        let thumbnail: UIImage
    }

    static let maxAttachments = 10

    /// Ein Befehl, der so nicht geht, mit dem Text, der sonst gesendet würde.
    struct Refusal {
        let message: String
        let text: String
        let delivery: PiClient.Delivery
    }

    private var suggestions: [SlashCommand] {
        guard attachments.isEmpty, focus.wrappedValue == .composer else { return [] }
        return SlashCommands.suggestions(for: text, in: commands)
    }

    private var canSend: Bool {
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
            && !sending && client.state.isReady
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let shown = suggestions
            if !shown.isEmpty {
                CommandSuggestions(commands: shown) { command in
                    text = "/\(command.name) "
                }
            }
            if !attachments.isEmpty { thumbnails }
            inputRow
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .animation(.snappy(duration: 0.2), value: suggestions.map(\.id))
        .alert("Befehl nicht gesendet", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }),
               presenting: refusal) { r in
            Button("Als Text senden") { sendText(r.text, images: [], delivery: r.delivery) }
            Button("OK", role: .cancel) {}
        } message: { r in
            Text(r.message)
        }
        .photosPicker(isPresented: $showPhotos, selection: $pickerItems,
                      maxSelectionCount: Self.maxAttachments - attachments.count,
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: pickerItems) { _, items in load(items) }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in add(camera: image) }
                .ignoresSafeArea()
        }
    }

    private var thumbnails: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    Image(uiImage: a.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(.rect(cornerRadius: 10))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                attachments.removeAll { $0.id == a.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .font(.system(size: 20))
                            }
                            .padding(3)
                            .accessibilityLabel("Bild entfernen")
                        }
                }
            }
            .padding(.top, 4)
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            attachMenu

            TextField(working ? "Nachricht für danach…" : "Nachricht an pi…", text: $text, axis: .vertical)
                .lineLimit(1...8)
                .focused(focus, equals: .composer)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.background, in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))

            if working {
                Button {
                    Task {
                        do { try await client.abort(sessionID) } catch { onError(error.localizedDescription) }
                    }
                } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 30))
                }
                .tint(.red)
                .accessibilityLabel("Stoppen")
            }

            Button { send(.followUp) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
            }
            .disabled(!canSend)
            .accessibilityLabel("Senden")
            .contextMenu {
                if working {
                    Button("Sofort senden (unterbricht)", systemImage: "bolt") { send(.steer) }
                    Button("Nach dem Turn senden", systemImage: "clock") { send(.followUp) }
                }
            }
        }
    }

    private var imagesUnsupported: Bool { acceptsImages == false }

    private var attachMenu: some View {
        Menu {
            if imagesUnsupported {
                Text("Das aktuelle Modell kann keine Bilder lesen.")
            } else {
                Button("Fotos", systemImage: "photo.on.rectangle") { showPhotos = true }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Kamera", systemImage: "camera") { showCamera = true }
                }
            }
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(imagesUnsupported ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        }
        .disabled(attachments.count >= Self.maxAttachments || sending)
        .accessibilityLabel(imagesUnsupported ? "Bilder anhängen (Modell kann keine Bilder)" : "Bilder anhängen")
    }

    private func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        Task {
            for item in items {
                guard attachments.count < Self.maxAttachments else { break }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self),
                          let thumb = await Self.thumbnail(data)
                    else { throw ImagePreparationError.unreadable }
                    attachments.append(Attachment(data: data, thumbnail: thumb))
                } catch {
                    onError(ImagePreparationError.unreadable.localizedDescription)
                }
            }
        }
    }

    private func add(camera image: UIImage) {
        guard attachments.count < Self.maxAttachments, let data = image.jpegData(compressionQuality: 0.95) else { return }
        attachments.append(Attachment(data: data, thumbnail: image.preparingThumbnail(of: CGSize(width: 192, height: 192)) ?? image))
    }

    private static func thumbnail(_ data: Data) async -> UIImage? {
        await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 192, height: 192))
    }

    private func send(_ delivery: PiClient.Delivery) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent = attachments
        guard !prompt.isEmpty || !sent.isEmpty else { return }
        switch SlashCommands.parse(prompt, remote: sessionCommands, takes: takes) {
        case .text:
            sendText(prompt, images: sent, delivery: delivery)
        case .action(.prompt(let command)):
            // Befehl einer Extension, ein Prompt-Template oder ein Skill.
            sendText(command, images: sent, delivery: delivery)
        case .action(let action):
            guard sent.isEmpty else {
                refusal = Refusal(message: "Bilder lassen sich nicht mit einem Befehl senden.", text: prompt, delivery: delivery)
                return
            }
            text = ""
            focus.wrappedValue = nil
            onCommand(action)
        case .refused(let why):
            guard sent.isEmpty else {
                sendText(prompt, images: sent, delivery: delivery)
                return
            }
            refusal = Refusal(message: why, text: prompt, delivery: delivery)
        }
    }

    private func sendText(_ prompt: String, images sent: [Attachment], delivery: PiClient.Delivery) {
        text = ""
        attachments = []
        sending = true
        Task {
            defer { sending = false }
            do {
                let limit = client.imageByteLimit - prompt.utf8.count
                let originals = sent.map(\.data)
                // Verkleinern kostet Zeit: nicht auf dem Main Thread.
                let images = try await Task.detached(priority: .userInitiated) {
                    try ImagePreparer.prepare(originals, limit: limit)
                }.value
                try await client.prompt(prompt, images: images, to: sessionID, delivery: delivery)
            } catch {
                // Text und Bilder zurückgeben, damit nichts verloren geht.
                if text.isEmpty { text = prompt }
                if attachments.isEmpty { attachments = sent }
                onError(error.localizedDescription)
            }
        }
    }
}

/// Die Befehle, die zum Getippten passen, über dem Eingabefeld.
struct CommandSuggestions: View {
    let commands: [SlashCommand]
    let onPick: (SlashCommand) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(commands) { c in
                    Button { onPick(c) } label: { row(c) }
                        .buttonStyle(.plain)
                    if c.id != commands.last?.id { Divider().padding(.leading, 12) }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 232)
        .fixedSize(horizontal: false, vertical: true)
        .background(.background, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func row(_ c: SlashCommand) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("/" + c.name).font(.body.monospaced()).foregroundStyle(.primary)
                    if !c.argumentHint.isEmpty {
                        Text(c.argumentHint).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                if !c.description.isEmpty {
                    Text(c.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Text(c.origin.label)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .capsule)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Übernimmt den Befehl ins Eingabefeld")
    }
}

/// Die Kamera, für ein Foto zum Anhängen.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
