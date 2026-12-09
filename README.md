# pi-ios

Native iOS-App (SwiftUI) für den Coding-Agent [pi](https://pi.dev), über ein
selbst gehostetes [PiRC](https://pirc.dev)-Relay. Ersetzt die Bedienung über
die PiRC-Web-App im Browser.

```
iPhone (diese App) ──ws://──▶ pirc-relay ◀──ws://── pi + PiRC-Extension (Mac)
```

Die App spricht das Relay-Protokoll `v1alpha1` direkt: Protobuf-Frames über
WebSocket, Login mit einem Ed25519-Schlüssel, der in der Keychain liegt. Ein
self-hosted Relay verschlüsselt nicht Ende-zu-Ende; gedacht ist die App fürs
Heimnetz.

## Funktionen

- Koppeln per `pirc://join`-Link (QR-Code scannen oder einfügen)
- Liste der laufenden pi-Sessions mit Status, Modell und letzter Meldung
- Chat mit Live-Streaming: Text, Thinking, Tool-Aufrufe mit Ausgabe und Diffs
- Prompts senden (nach dem Turn oder sofort als Steer), Turn stoppen; Dateien
  anhängen, die als Chunks unter dem Frame-Limit gehen (pi muss
  `attachment_chunk` ankündigen)
- Bilder anhängen (Fotos oder Kamera), wenn das Modell Bilder kann
- Neue Agents starten: neben einem pi in tmux/herdr oder über den Launcher
  des Rechners (`/pirc launcher on`), Ordner wählen oder eintippen
- Fragen von pi beantworten (Auswahl, Bestätigung, Eingabe, Fragebogen)
- Modell und Thinking-Level wählen, kompaktieren, neue Session, umbenennen
- Slash-Befehle mit Vorschlagsliste: pis eigene (`/compact`, `/new`, `/model`,
  `/thinking`, `/name`, `/reload`, `/clone`, `/resume`, `/tree`, `/stats`,
  `/quit`) und die der Session (Extensions, Prompt-Templates, Skills);
  Abzweigen per langem Druck auf eine eigene Nachricht

Nicht enthalten: Push-Benachrichtigungen (laufen bei PiRC über dessen eigenen
APNs-Gateway) und eine echte Baum-Ansicht der Session: das Protokoll nennt
pro Zweig nur seinen Endpunkt, nicht die Verzweigung, also zeigt /tree die
Zweige als Liste mit Suche.

Damit die App Bilder anbietet, muss pi wissen, dass das Modell sie kann: in
`~/.pi/agent/models.json` beim Modell `"input": ["text", "image"]`.

## Aufbau

| Pfad | Inhalt |
|---|---|
| `Packages/PiKit` | Protokoll-Kern ohne UI: Verbindung, Login, Sessions, Chat-Modell, Requests. Mit Tests (Swift Testing). |
| `Packages/PiKit/Sources/PiProto/Generated` | Aus `Proto/` erzeugte Swift-Typen (nicht von Hand ändern) |
| `App` | SwiftUI-App |
| `Proto` | Protokoll-Definitionen aus `pirc-dev/pirc` (Tag `v0.5.2`, MIT) |
| `project.yml` | XcodeGen-Projektbeschreibung, daraus `PiApp.xcodeproj` |

## Bauen

Xcode 27.3, iOS 18 oder neuer.

```sh
brew install xcodegen protobuf swift-protobuf   # nur zum Neu-Erzeugen nötig
scripts/generate-proto.sh                        # nach Änderungen in Proto/
xcodegen                                         # nach Änderungen an project.yml
open PiApp.xcodeproj
```

Für ein echtes iPhone in Xcode unter *Signing & Capabilities* das eigene Team
wählen, oder `Makefile.local.example` nach `Makefile.local` kopieren, Gerät
und Team eintragen und `make run` nutzen.

Tests des Kerns:

```sh
cd Packages/PiKit && swift test
```

## Koppeln

Auf dem Mac, auf dem das Relay läuft (Pfade wie in `~/pirc`):

```sh
PIRC_RELAY_DATA_DIR=~/pirc/data ~/pirc/bin/pirc-relay add-client \
  --url ws://<mac-ip>:8443 --label iphone
```

Den QR-Code mit der Kamera oder in der App scannen, oder den Link einfügen.
Er gilt 15 Minuten (`--ttl 1h` für länger) und nur einmal. Die App erscheint
danach in `pirc-relay list` unter dem Label.
