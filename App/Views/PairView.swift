import PiKit
import SwiftUI
import VisionKit

/// Erstes Koppeln mit dem Relay über den Link aus `pirc-relay add-client`.
struct PairView: View {
    @Environment(PiClient.self) private var client
    @State private var linkText = ""
    @State private var error: String?
    @State private var scanning = false

    private var link: JoinLink? { JoinLink(link: linkText) }

    var body: some View {
        Form {
            Section {
                Text("Erzeuge auf dem Mac einen Kopplungs-Link und scanne den QR-Code oder füge den Link ein.")
                Text(verbatim: "pirc-relay add-client --url ws://<mac-ip>:8443 --label iphone")
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            } header: {
                Text("Mit PiRC-Relay koppeln")
            }

            Section {
                TextField("pirc://join?relay=…&token=…", text: $linkText, axis: .vertical)
                    .font(.callout.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                PasteButton(payloadType: String.self) { values in
                    if let first = values.first { linkText = first }
                }
                if DataScannerViewController.isSupported {
                    Button("QR-Code scannen", systemImage: "qrcode.viewfinder") { scanning = true }
                }
            } footer: {
                if let link {
                    Text("Relay: \(link.relay.absoluteString)")
                } else if !linkText.isEmpty {
                    Text("Das ist kein pirc://join-Link.").foregroundStyle(.red)
                }
            }

            Section {
                Button("Koppeln") { pair() }
                    .disabled(link == nil)
            } footer: {
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("pi")
        .sheet(isPresented: $scanning) {
            QRScannerView { code in
                linkText = code
                scanning = false
                if link != nil { pair() }
            }
            .ignoresSafeArea()
        }
    }

    private func pair() {
        guard let link else { return }
        do {
            try client.pair(with: link)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Scannt QR-Codes mit der Kamera und meldet den ersten pirc://join-Link.
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighlightingEnabled: true
        )
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in items {
                if case .barcode(let code) = item, let text = code.payloadStringValue, text.hasPrefix("pirc://") {
                    done = true
                    scanner.stopScanning()
                    onCode(text)
                    return
                }
            }
        }
    }
}
