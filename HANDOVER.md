# Übergabe: CodexDEV

Stand: 26. Dezember 2026, Version 0.2.0. Codex läuft nativ in der App, die Oberfläche ist vollständig, die unsignierte IPA wird automatisch gebaut. Auf einem echten iPhone lief die App noch nicht.

## Idee

ClaudeDEV führt Claude Code auf dem iPhone aus, indem es ein macOS-Programm lädt und dafür JIT braucht. CodexDEV geht einen anderen Weg: Codex ist quelloffen und in Rust geschrieben. Es wird deshalb als normale iOS-Bibliothek übersetzt und läuft im Prozess der App. Dafür sind weder JIT noch Emulation nötig.

### Geprüfte Wege

| Weg | Ergebnis |
|---|---|
| Laufzeit von ClaudeDEV (Foundry) | Kein eingebettetes Linux, sondern ein Lader für macOS-Programme. Er braucht JIT bei jedem Start und deckt nur ab, was Claude Code benutzt. Nicht übernommen. |
| Linux-Emulation (iSH, [openai/codex#39186](https://github.com/openai/codex/issues/39186)) | Codex stürzt dort beim Aufbau der verschlüsselten Verbindung ab; die Emulation ist zudem langsam. Verworfen. |
| Codex nativ für iOS | Gewählt. Grundlage ist der Port aus [a-Shell](https://github.com/holzschu/a-shell) (BSD-3-Clause). |

## Architektur

```
SwiftUI (App/Sources/Views)
  Workbench ─ ChatSession ─ Terminal ─ Git ─ Account
      │                        │        │       │
  AppServer (JSON-RPC)   ShellCommand  GitCore  OAuth, Schlüsselbund
      │ Socket                 │
  CodexCore.framework: Codex App-Server 0.160.0 + Werkzeugausführung
      │ Befehle als Threads
  ios_system, dash, rg, awk, tar …, git (GitCore), node/curl/cut … (engine/Commands.m)
```

- **Verbindung:** `codexdev_start` startet den App-Server in einem eigenen Thread. Ein Socketpaar ersetzt stdin und stdout, darüber läuft das [dokumentierte Protokoll](https://github.com/openai/codex/blob/rust-v0.160.0/codex-rs/app-server/README.md), eine JSON-Nachricht je Zeile. Stopp und Neustart im selben Prozess sind möglich.
- **Befehle:** iOS erlaubt keine Unterprozesse. `codex_ios_tool_start` führt jede Befehlszeile mit dash und ios_system in Threads aus, immer nur eine zur selben Zeit. Terminal und Codex teilen sich diese Warteschlange.
- **Werkzeuge von Codex:** Neuere Modelle verlangen am Desktop den „Code Mode“ mit V8. Der Patch schaltet unter iOS auf direkte Werkzeugaufrufe um. `apply_patch` arbeitet unverändert.
- **Git:** libgit2 in `engine/git`. `ops.rs` bedient die App, `cli.rs` den Befehl `git`, `http.rs` überträgt mit NSURLSession, weil libgit2 2.0 für https sonst OpenSSL bräuchte. Codex selbst ruft den Befehl `git` auf.
- **Ordner:** Projekte in `Documents/Projekte`, Codex in `Library/codex` (Sitzungen, `config.toml`, globale `AGENTS.md`), Anhänge in `Library/Attachments`, Protokoll in `Library/Logs/codex.log`. iOS ändert den Pfad der App gelegentlich; Sitzungen werden deshalb über den Projektnamen zugeordnet.
- **Bestätigungen:** `untrusted` („Vor Änderungen fragen“) oder `never`. Codex' eigene Sandbox gibt es unter iOS nicht (`danger-full-access`); die Grenze ist die Sandbox der App.

### Apps bauen

`Workspace/Builder.swift` hält den Stand fest, sendet ihn, startet den Workflow, verfolgt ihn über GitHubs REST-API (`GitHub.swift`) und packt das Ergebnis mit `Zip.swift` nach `Ergebnisse/` aus. Das Token geht nur an `api.github.com`; bei der Weiterleitung zum Speicherserver wird es entfernt. Die Vorlagen liegen in `App/Resources/Templates`. `.github/workflows/templates.yml` baut jede davon wirklich. In der App zählt jeder Workflow mit `workflow_dispatch` und `upload-artifact`.

### Anmeldung

`Account/OAuth.swift` setzt den [dokumentierten Ablauf](https://developers.openai.com/siwc/token-sharing-open-source) um: Systembrowser, PKCE, `state`, `nonce`, geprüfte Signatur des ID-Tokens, Rücksprung auf eine Loopback-Adresse, Registrierung der Installation über `dynamic_agent_client`. Tokens liegen im Schlüsselbund, nur auf diesem Gerät. Erneuert wird fünf Minuten vor Ablauf und nur einmal gleichzeitig, denn ein Refresh-Token gilt einmal. Codex bekommt das Zugriffstoken über eine Funktion im Speicher (`ACCESS_TOKEN`), nicht als Umgebungsvariable der Befehle. Der Provider `openai_chatgpt_plan` ist fest eingestellt, einen API-Schlüssel gibt es nirgends.

OpenAI beschreibt für ein neues Token einen Neustart des App-Servers mit `thread/resume`. Hier wird es im laufenden Server getauscht; der Funktionstest prüft das.

## Bau

GitHub Actions (`.github/workflows/build.yml`), bei jedem Push auf `main` außer reinen `.md`-Änderungen:

1. **Logic and Git (Linux):** Git gegen das echte `git`, Logik der App.
2. **Function test (simulator):** Engine, App, Funktionstest, Rundgang durch die Oberfläche mit Bildern.
3. **iPhone build:** unsignierte IPA als Artefakt `CodexDEV-ipa`, mit Prüfung aller Frameworks.

Übersetztes Rust liegt im Cache. Ein Lauf ohne Cache braucht je Plattform rund 25 Minuten, mit Cache wenige. GitHub hat nicht immer einen freien Mac und bricht nach 15 Minuten Warten ab; dann hilft ein Start von Hand mit dem anderen `runner`.

### Version veröffentlichen

`MARKETING_VERSION` in `App/project.yml` und die Nennungen in README und HANDOVER anpassen, dann den Tag `v<Version>` setzen, mit Git oder über „Draft a new release“ auf GitHub. Der iPhone-Job baut und hängt die IPA an.

### Codex aktualisieren

`engine/build.sh` nennt Version und Prüfsumme. Neue Quelle auspacken, `engine/codex-ios.patch` mit `git apply --3way` anwenden, Konflikte lösen, Patch neu schreiben, `scripts/rust_licenses.py` laufen lassen, Version anpassen. Der Port in a-Shell zieht oft zuerst nach und hilft bei Konflikten.

## Wiederverwendet aus ClaudeDEV

Editor, Syntaxfarben und Markdown-Darstellung (`App/Sources/Shared`), angepasst. Nicht übernommen: Foundry, Husk, StikJIT, die Claude-Anbindung, das Design und das Zeichen. ClaudeDEV wurde nicht verändert.

## Geprüft und nicht geprüft

| Bereich | Simulator (automatisch) | Echtes iPhone |
|---|---|---|
| Codex startet, beantwortet eine Anfrage, streamt | geprüft, Modell war ein Testserver | **nicht geprüft** |
| Befehl und Dateiänderung mit Bestätigung, Ablehnen | geprüft | **nicht geprüft** |
| Sitzung nach Neustart fortsetzen, Token im Betrieb tauschen | geprüft | **nicht geprüft** |
| Anmeldung, Erneuerung, Abmeldung, falsche Antworten des Servers | geprüft gegen einen Test-Anmeldeserver | **nicht geprüft** |
| Eingebaute Befehle (rund 25 Befehlszeilen) | geprüft | **nicht geprüft** |
| Oberfläche: Projekt, Chat, Diff, Dateien, Editor, Git, Terminal, Einstellungen, hell und dunkel | geprüft mit Bildern | **nicht geprüft** |
| Bauen: Vorlage, neues Repository in einer Organisation, Fortschritt, Fehler an Codex, fertige Datei | geprüft gegen ein nachgebautes GitHub | **nicht geprüft** |
| Start der IPA nach dem Signieren mit Sideloadly oder AltStore | nicht möglich | **nicht geprüft** |

Git (auch Holen und Senden über http) wird unter Linux gegen das echte `git` geprüft.

Nirgends geprüft, weder im Simulator noch auf einem Gerät:

- ein echtes ChatGPT-Konto und ein echtes Modell. Ob OpenAI den Ablauf für dieses Konto und diesen Plan freigibt, zeigt erst die erste Anmeldung
- Klonen, Holen und Senden aus der App heraus gegen einen echten Server (NSURLSession)
- „Bauen“ aus der App heraus gegen das echte GitHub, mit echtem Token. Die drei Vorlagen selbst baut GitHub Actions wirklich; die fertigen Programme hat noch niemand gestartet
- Anhänge, Import aus der Dateien-App und Rückfragen von Codex mit Auswahl
- Verhalten beim Wechsel in den Hintergrund, Speicherbedarf und Wärme bei langen Aufgaben

Messwerte aus dem Simulator: Start von Codex 0,9 Sekunden, rund 45 MB Speicher, IPA 57 MB.

## Offene Punkte

1. App auf einem iPhone installieren, anmelden und eine echte Aufgabe ausführen. Das Protokoll zeigt die App unter Einstellungen, „Protokoll ansehen“.
2. Aufgaben im Hintergrund: iOS beendet sie nach rund 30 Sekunden. `BGContinuedProcessingTask` (ab iOS 26) könnte das verlängern.
3. Python und weitere Laufzeiten fehlen. Der Port in a-Shell zeigt, wie Python eingebettet werden kann; die App würde deutlich größer.
4. Befehle laufen nacheinander. Ein Befehl, der sich nicht beenden lässt, blockiert Terminal und Codex bis zum Neustart der App.
5. MCP geht nur über http und hat noch keine Oberfläche.

## Fallen

- Sitzungen mit `SessionSource::Custom` erscheinen nie in `thread/list`; der Patch meldet sich deshalb als `VSCode`.
- Modelle ohne Metadaten in Codex bekommen kein `apply_patch`. Die App blendet unbekannte Modelle darum aus.
- `libgit2` 2.0 kann kein SecureTransport mehr.
- Im Simulator braucht die App eine Ad-hoc-Signatur, sonst gibt es keinen Schlüsselbund.
- Die Funktionstests laufen gegen `tests/mock_responses.py` und `tests/mock_oauth.py`. Neuere Modelle bekommen ihre Werkzeuge als ersten Eintrag in `input` (`additional_tools`), nicht im Feld `tools`.
- Das `tr` aus den ios_system-Paketen endet mit `pthread_exit(0)` und meldet keinen Status, die Shell sähe 130. `codexdev_tr_main` trägt den Erfolg vorher ein.
- Das App-Icon und das Zeichen in der App (`WaveRing` in `Theme.swift`) benutzen dieselbe Formel. Wer `scripts/make_icon.py` ändert, ändert beides.
