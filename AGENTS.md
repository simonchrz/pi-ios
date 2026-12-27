# pi-ios

Native iOS-App (SwiftUI) für den Coding-Agent pi über ein selbst gehostetes
PiRC-Relay. Protokoll `v1alpha1`: Protobuf-Frames über WebSocket, Login mit
Ed25519-Schlüssel aus der Keychain. Fürs Heimnetz, kein E2E.

## Befehle

```sh
make            # xcodegen → PiApp.xcodeproj aus project.yml
make proto      # Swift-Proto-Typen neu erzeugen (nach Änderungen in Proto/)
make test       # Tests des Kerns (Packages/PiKit, Swift Testing)
make apptest    # Render-Tests der App-Views im Simulator (AppTests)
make open       # Projekt in Xcode öffnen
make run        # Auf dem iPhone bauen (Team aus Makefile) und installieren
```

Voraussetzungen: Xcode 27.3, iOS 18+. Für `make proto` zusätzlich
`brew install protobuf swift-protobuf`.

## Aufbau

| Pfad | Inhalt |
|---|---|
| `App` | SwiftUI-App, Views |
| `AppTests` | Render-Tests der Views (Markdown, Tabellen) mit der App als Host. |
| `Packages/PiKit` | Protokoll-Kern ohne UI: Verbindung, Login, Sessions, Chat-Modell, Requests, Fragebogen, Relay-Verwaltung. Hat Tests. |
| `Packages/PiKit/Sources/PiProto/Generated` | **Generiert** aus `Proto/` — nie von Hand ändern, stattdessen `make proto`. |
| `Proto` | Protokoll-Definitionen aus `pirc-dev/pirc` (Tag `v0.5.2`, MIT) — upstream spiegeln, nicht frei ändern. |
| `project.yml` | XcodeGen-Beschreibung; `PiApp.xcodeproj` ist daraus erzeugt, nicht von Hand anfassen. |

## Was der Client kann

- Sessions listen, öffnen, beenden (Swipe in der Liste; beim Beenden wird ein
  beschäftigter pi erst abgebrochen).
- Chatten: Fragen stellen, Bilder und Dateien anhängen (als Chunks, das Relay
  limitiert Framegrößen), Fragebögen beantworten.
- Tool-Aufrufe im Verlauf als einklappbare Gruppen; lange Nachrichten und
große eingefügte Texte werden zugeklappt dargestellt.
- Zwischenablage einfügen (+-Menü) — nimmt Bild, Dateien oder Text an, auch
  Mitschnitte von Charles (`.chlz`, `.chls`, `.chlsj`, HAR); die Art
  entscheidet `ClipboardKind`, geladen wird mit `ItemFile`. Ein
  Chip, der nicht in einen Frame passt, geht als Textdatei mit.
- Hintergrund: Arbeitet pi beim Wechsel in den Hintergrund, bleibt die
  Verbindung bis zu 25 s offen; neue Notices (fertig, Fehler, Frage) werden
  lokale Mitteilungen (`BackgroundWatch`, `BackgroundKeeper` in `PiApp.swift`).
  Mit Push (eigenes pirc-gateway, `PushCoordinator`) trennt die App im
  Hintergrund sofort; das Gateway schickt einen Push mit festem Text, die
  `NoticeExtension` meldet sich mit dem Nur-Lese-Schlüssel beim Relay an
  und schreibt die Mitteilung selbst (`NoticeFetch`, `NoticeShare` in der
  App Group). Tippen auf eine Mitteilung öffnet die Session; nach einem Turn
  kann man direkt aus der Mitteilung antworten (`NotificationRouter`).
- Entwürfe je Session (`DraftStore`): Text, Chip, Bilder und Dateien bleiben
  beim Verlassen der Session erhalten; Text und Chip auch über einen
  Neustart (UserDefaults), Bilder und Dateien nur im Speicher.
- Kopieren: ganze Antwort (Knopf unter fertigen Antworten) und Codeblöcke.
- Ungelesen: Punkt in der Liste und Zahl am App-Icon für Sessions mit neuer
  Notice seit dem letzten Ansehen (`ReadMarks`).
- Netzwechsel (`NetworkMonitor`, `NetworkGate`): zurück im WLAN sofort
  verbinden; liegt das Relay im Heimnetz, ruhen ohne WLAN die Versuche.
- „Ältere Nachrichten laden“ holt den Verlauf bis `Chat.limit`.
- Kontext: Balken mit Prozent im Chat-Kopf; ab 80 % ein Hinweis über dem
  Eingabefeld mit „Kompaktieren“ und „Später“ (`ContextLevel`, `ContextHint`).
- Kontextüberlauf (Modell meldet „context_length_exceeded“ o. ä.) erscheint
  als ruhige Zeile „Kontext übergelaufen (… von max. … Tokens)“ mit dem
  Rohtext zum Aufklappen statt als roter Fehler; pi kompaktiert dann und
  versucht es erneut (`ModelFailure`).
- Warten sichtbar: Ein laufender bash-Aufruf, der nur wartet (`gh pr checks`,
  `gh run watch`, Schleifen mit `sleep`), zeigt „Wartet auf CI · PR 890 · alle
  30 s“ statt des Befehls, auch in der Sessionliste (`WaitActivity`,
  `SessionState.waiting`). Laufende Aufrufe zeigen Laufzeit und letzte
  Ausgabezeile (`ToolOutputLine`).
- Kurzbefehle am App-Icon: die drei obersten Sessions der Liste und „Neuer
  Agent“ (`QuickAction`, `QuickActionRouter`; Scene-Delegate nur dafür).
- Teilen-Erweiterung (`ShareExtension/`): Text, Links, Bilder und Dateien
  aus anderen Apps landen als Entwurf in einer Session. Übergabe über die
  App Group `group.de.simonchrz.pi-ios` (`ShareInbox`); die App holt beim
  Aktivieren ab und öffnet die Session.
- Ohne Verbindung werden Prompts vorgemerkt und beim Wiederverbinden der
  Reihe nach gesendet (`PromptQueue.swift`).
- Im Vordergrund Haptik, wenn eine andere Session fertig wird oder fragt
  (`PiClient.latestNotice`).
- Verlauf zwischen App-Starts: `FileHistoryCache` (Caches/history, je
  pi-Session-ID ein History-Protobuf). Beim Öffnen sofort gezeigt, dann nur
  `after_entry_id` nachgeholt; gespeichert nach jeder History-Antwort und am
  Turn-Ende. Tests nutzen `MemoryHistoryCache` (Default von `PiClient`).
- Relay-Verwaltung in den Einstellungen (nur wenn gekoppelt): wartende
  Rechner freigeben/ablehnen, Geräte umbenennen/entfernen, Token ausstellen.

## Hinweise

- Nach Änderungen an `project.yml` oder `Proto/` die passenden `make`-Ziele
  laufen lassen, bevor man commitet.
- `PiApp.xcodeproj` und `PiProto/Generated` sind Artefakte; Änderungen dort
  gehen beim nächsten `make` verloren.
- Logik gehört in `Packages/PiKit` (testbar), nicht in die App-Views.
  Beispiele: `ComposerDraft` (Eingabefeld), `ChatFollow` (wann der Chat
  ans Ende scrollt), `ChatRow` (Tool-Gruppen), `ToolDisplay` (wie ein
  Tool-Aufruf und ein Fragebogen im Verlauf erscheinen, `DurationText`).
- Darstellungslogik zusätzlich mit erzeugten Eingaben testen (fester Seed,
  `SeededRandom`): `ChatRowPropertyTests` (Regeln für jeden Verlauf),
  `MarkdownFuzzTests` (Parser), `ToolDisplayTests`. Schlägt ein Fall fehl,
  steht der Seed in der Meldung; daraus einen Beispiel-Test machen.
- `PiClient` ist auf mehrere Dateien verteilt: `PiClient.swift` (Zustand,
  Kopplung, Verbindung, Frames), `+Sessions` (öffnen, Verlauf, Events),
  `+Requests` (Requests und Aktionen), `+Launch` (neue Agents),
  `+RelayAdmin` (Host-Freigabe, Schlüssel), dazu `PromptQueue` und
  `SessionActions`.
- Die App sieht nur die öffentliche PiKit-Oberfläche, nicht die Protokoll-
  Typen; nach draussen gehen immer eigene Info-Typen (`SessionInfo`,
  `RelayAdmin`).
- Signing fürs echte iPhone läuft über `make run`; Gerät und Team stehen in
  der ignorierten `Makefile.local` (Vorlage `Makefile.local.example`), nie im Repo.
  `make`/`make run` schreiben das Team zusätzlich in die ignorierte
  `Config/Signing.local.xcconfig` (eingebunden über `Config/Signing.xcconfig`),
  damit auch Xcode selbst signiert. Team nie in Xcodes Signing-Reiter setzen:
  das landet in der pbxproj und damit im öffentlichen Repo.
- `make test`/`make run` nehmen ein Xcode-beta, wenn es installiert ist;
  `xcode-select` nicht umstellen.
- Tests: `make test`, bei Änderungen an Views auch `make apptest`; vor
  jedem Commit mindestens einmal. CI (`.github/workflows/ci.yml`) läuft die
  PiKit-Tests, baut die App für den Simulator und läuft die Render-Tests,
  mit dem neuesten Xcode des Runners.
- Delegate-Methoden von UIKit/UserNotifications nie als `async`-Variante
  umsetzen, sondern mit Completion-Handler und `NotificationRouter.runOnMain`:
  Der async-Thunk ruft den Handler sonst abseits des Main Threads auf, UIKit
  bricht ab (Absturz vom 09.12.). `make lint` (Teil von `make test` und CI)
  prüft das mit `scripts/check-delegates.sh`.
- Neue Frames erst gegen `Proto/` prüfen, dann `make proto`; der Relay
  antwortet auf unbekannte Frames mit `internal`.

Details und Koppeln des Clients ans Relay: siehe `README.md`.