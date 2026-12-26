# Arbeiten an CodexDEV

Native iPhone-App (SwiftUI) mit dem echten Codex App-Server im selben Prozess. Architektur und Stand: `HANDOVER.md`.

## Grenzen des Projekts

- ClaudeDEV (https://github.com/Cordura1945/ClaudeDEV) wird nie verändert.
- Der Agent ist immer der echte Codex App-Server, nie ein Ersatz über eine Chat-API. Kein WebView-Wrapper.
- Anmeldung nur über das dokumentierte „Sign in with ChatGPT“ für Open-Source-Apps. Keine Cookies, keine Proxys, kein Wechsel auf API-Abrechnung.
- Was nur im Simulator oder gar nicht geprüft ist, steht auch so in der Dokumentation.
- Tokens stehen nur im Schlüsselbund und im Speicher: nicht in Umgebungsvariablen von Befehlen, Protokollen, `config.toml` oder Tests.

## Aufbau

- `engine/`: Patch für Codex, Laufzeit für Befehle, `CodexCore.framework`. `engine/git/`: `GitCore.framework` (libgit2).
- `App/`: `project.yml` für XcodeGen. In `Sources`: `Engine` (Verbindung), `Account` (Anmeldung), `Workspace`, `Chat` (Zustand), `Views` (Oberfläche), `Shared`, `SelfTest`.
- `scripts/`, `tests/`: Bau und Prüfungen.

## Befehle

```sh
bash scripts/logic_test.sh                              # Logik, auch unter Linux (Swift)
cargo test --manifest-path engine/git/Cargo.toml        # Git gegen das echte git, auch unter Linux
bash scripts/fetch_frameworks.sh                        # fertige Unix-Befehle, mit Prüfsummen
bash engine/build.sh simulator && bash engine/git/build.sh simulator   # Mac mit Xcode; rund 25 Minuten beim ersten Mal
bash scripts/build_app.sh simulator                     # oder device: packt die unsignierte IPA
bash scripts/function_test.sh build/derived/Build/Products/Debug-iphonesimulator/CodexDEV.app
```

GitHub Actions führt alles bei jedem Push auf `main` aus. Reine Änderungen an `.md` lösen keinen Lauf aus.

## Regeln

- Oberfläche und Dokumentation auf Deutsch, Code-Kommentare auf Englisch. Farben nur aus `Theme`.
- Der Patch wird nie von Hand bearbeitet: Codex auspacken, `engine/codex-ios.patch` anwenden, ändern, `git diff --cached --binary` neu schreiben.
- `CODEX_HOME` muss `Library/codex` heißen, sonst findet Codex alte Sitzungen nach einem App-Update nicht.
- Der Name `CodexDEV` in `initialize` und in der Anmeldung muss gleich sein (Vorgabe von OpenAI).
- Neue Befehle gehören in `scripts/make_resources.py`, in `Chat/Instructions.swift` und in den Funktionstest.
- Neue fremde Teile gehören in `NOTICE.md` und nach `App/Resources/Licenses`.
