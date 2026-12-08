import PiKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Einstieg der Teilen-Erweiterung: zeigt `ShareView` und liest, was
/// geteilt wurde (Text, Links, Bilder, Dateien).
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        let inbox = ShareInbox.shared()
        let view = ShareView(
            sessions: inbox?.readSessions() ?? [],
            loader: SharedContentLoader(providers: providers),
            onSave: { [weak self] item in
                do {
                    guard let inbox else { throw CocoaError(.fileWriteUnknown) }
                    try inbox.add(item)
                    self?.extensionContext?.completeRequest(returningItems: nil)
                } catch {
                    self?.extensionContext?.cancelRequest(withError: error)
                }
            },
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        )
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

/// Was geteilt wurde, gelesen aus den Item-Providern.
struct SharedContent: Sendable {
    var text: [String] = []
    var images: [Data] = []
    var files: [SharedItem.File] = []

    var isEmpty: Bool { text.isEmpty && images.isEmpty && files.isEmpty }
}

/// Liest die Item-Provider: Bilder als Daten, Links und Text als Text,
/// alles andere als Datei.
struct SharedContentLoader: @unchecked Sendable {
    let providers: [NSItemProvider]

    func load() async -> SharedContent {
        var content = SharedContent()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               let data = await data(provider, .image) {
                content.images.append(data)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                      let url = await url(provider), !url.isFileURL {
                content.text.append(url.absoluteString)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let text = await text(provider) {
                content.text.append(text)
            } else if let file = await file(provider) {
                content.files.append(file)
            }
        }
        return content
    }

    private func data(_ provider: NSItemProvider, _ type: UTType) async -> Data? {
        await withCheckedContinuation { c in
            _ = provider.loadDataRepresentation(for: type) { data, _ in c.resume(returning: data) }
        }
    }

    private func url(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) }
        }
    }

    private func text(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { c in
            _ = provider.loadObject(ofClass: String.self) { text, _ in c.resume(returning: text) }
        }
    }

    /// Eine Datei: über ihre Datei-Repräsentation, mit Namen und MIME-Typ.
    private func file(_ provider: NSItemProvider) async -> SharedItem.File? {
        let type = provider.registeredContentTypes.first ?? .data
        let suggested = provider.suggestedName
        return await withCheckedContinuation { c in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                guard let url, let data = try? Data(contentsOf: url) else { return c.resume(returning: nil) }
                let name = suggested.map { name in
                    url.pathExtension.isEmpty || name.hasSuffix(".\(url.pathExtension)") ? name : "\(name).\(url.pathExtension)"
                } ?? url.lastPathComponent
                let mime = type.preferredMIMEType ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                    ?? "application/octet-stream"
                c.resume(returning: SharedItem.File(name: name, mimeType: mime, data: data))
            }
        }
    }
}
