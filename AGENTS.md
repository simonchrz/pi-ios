# pi-ios

Native iOS-App (SwiftUI) für den Coding-Agent pi über ein selbst gehostetes
PiRC-Relay. Protokoll `v1alpha1`: Protobuf-Frames über WebSocket, Login mit
Ed25519-Schlüssel aus der Keychain. Fürs Heimnetz, kein E2E.

## Befehle

```sh
make            # xcodegen → PiApp.xcodeproj aus project.yml
make proto      # Swift-Proto-Typen neu erzeugen (nach Änderungen in Proto/)
make test       # Tests des Kerns (Packages/PiKit, Swift Testing)
make open       # Projekt in Xcode öffnen
make run        # Auf dem iPhone bauen (Team aus Makefile) und installieren
```

Voraussetzungen: Xcode 27.3, iOS 18+. Für `make proto` zusätzlich
`brew install protobuf swift-protobuf`.

## Aufbau

| Pfad | Inhalt |
|---|---|
| `App` | SwiftUI-App, Views |
| `Packages/PiKit` | Protokoll-Kern ohne UI: Verbindung, Login, Sessions, Chat-Modell, Requests. Hat Tests. |
| `Packages/PiKit/Sources/PiProto/Generated` | **Generiert** aus `Proto/` — nie von Hand ändern, stattdessen `make proto`. |
| `Proto` | Protokoll-Definitionen aus `pirc-dev/pirc` (Tag `v0.5.1`, MIT) — upstream spiegeln, nicht frei ändern. |
| `project.yml` | XcodeGen-Beschreibung; `PiApp.xcodeproj` ist daraus erzeugt, nicht von Hand anfassen. |

## Hinweise

- Nach Änderungen an `project.yml` oder `Proto/` die passenden `make`-Ziele
  laufen lassen, bevor man commitet.
- `PiApp.xcodeproj` und `PiProto/Generated` sind Artefakte; Änderungen dort
  gehen beim nächsten `make` verloren.
- Logik gehört in `Packages/PiKit` (testbar), nicht in die App-Views.
- Signing fürs echte iPhone läuft in Xcode (*Signing & Capabilities*), nicht
  im Repo.

Details und Koppeln des Clients ans Relay: siehe `README.md`.