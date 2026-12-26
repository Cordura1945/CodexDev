<p align="center"><img src="App/Resources/Assets.xcassets/AppIcon.appiconset/icon.png" width="120" alt=""></p>

# CodexDEV

Der Coding-Agent [OpenAI Codex](https://github.com/openai/codex) als native iPhone-App. CodexDEV enthält den echten Codex App-Server 0.160.0, für iOS übersetzt, und eine eigene SwiftUI-Oberfläche. Projekte liegen auf dem iPhone. Codex liest und ändert sie dort, führt Befehle aus und fragt vorher.

CodexDEV ist ein unabhängiges Open-Source-Projekt und keine App von OpenAI.

## Was die App kann

- **Chat mit Codex:** Antworten erscheinen, während sie entstehen, mit Plan, Überlegungen, Befehlen samt Ausgabe und geänderten Dateien. Fotos und Dateien lassen sich anhängen.
- **Bestätigungen:** Vor Befehlen und Dateiänderungen zeigt die App, was passieren soll, und weist auf Löschen, Hochladen und Zugriffe außerhalb des Projekts hin.
- **Modelle und Sitzungen:** Modell und Gründlichkeit wählen, Sitzungen suchen, fortsetzen, umbenennen, löschen und zusammenfassen.
- **Projekte und Dateien:** anlegen, klonen, importieren, bearbeiten und ansehen. Die Ordner erscheinen auch in der Dateien-App.
- **Git:** Status, Diffs, Vormerken, Commit, Branches, Verlauf, Holen und Senden über https.
- **Apps bauen:** Ein Knopf macht aus dem Projekt auf GitHub eine IPA, APK oder EXE. Vorlagen, Repository, Fortschritt und Ergebnis sind in der App, Fehler gehen auf Wunsch direkt an Codex.
- **Terminal:** dieselbe Shell mit denselben Befehlen, die Codex benutzt.
- **AGENTS.md** je Projekt und für alle Projekte.

## Stand

Vorabversion 0.2.0. Geprüft ist sie bisher **nur im iOS-Simulator**, mit Testservern anstelle von Modell und ChatGPT-Anmeldung. Dort startet der echte Codex, fragt nach Bestätigung, führt Befehle aus, schreibt Dateien und setzt Sitzungen fort.

**Noch nicht verifiziert:** Installation und Betrieb auf einem echten iPhone, die Anmeldung mit einem echten ChatGPT-Konto und Antworten eines echten Modells. Die vollständige Liste steht in [HANDOVER.md](HANDOVER.md#geprüft-und-nicht-geprüft).

## Installieren

Voraussetzung: iPhone mit iOS 17 oder neuer.

1. Die Datei `CodexDEV-<Version>-unsigned.ipa` laden: aus den [Releases](https://github.com/Cordura1945/CodexDev/releases). Den Stand jedes Commits gibt es unter [Actions](https://github.com/Cordura1945/CodexDev/actions/workflows/build.yml) als Artefakt `CodexDEV-ipa`.
2. Die IPA ist nicht signiert. Installiere sie mit einem Werkzeug, das sie mit deiner Apple-ID signiert, zum Beispiel [Sideloadly](https://sideloadly.io) oder [AltStore](https://altstore.io). Mit einer kostenlosen Apple-ID gilt die Signatur sieben Tage.
3. JIT, Jailbreak oder besondere Berechtigungen sind nicht nötig.

## Anmelden

„Mit ChatGPT anmelden“ öffnet die Anmeldeseite von OpenAI im Browser des Systems. Codex nutzt danach das Kontingent deines ChatGPT-Plans. Der Weg ist OpenAIs dokumentierte [Anmeldung für Open-Source-Apps](https://developers.openai.com/siwc/token-sharing-open-source); welche Konten und Pläne sie nutzen dürfen, legt OpenAI fest. CodexDEV kennt keine API-Schlüssel und wechselt nie auf eine Abrechnung nach Verbrauch.

## Apps bauen

iOS erlaubt keine Compiler, deshalb baut GitHub Actions. Einmal nötig:

1. Wenn du willst, eine [kostenlose Organisation](https://github.com/account/organizations/new) nur für diese Apps.
2. Ein [Fine-grained token](https://github.com/settings/personal-access-tokens/new): „Resource owner“ ist die Organisation, „Repository access“ steht auf „All repositories“, dazu „Actions“, „Administration“, „Contents“ und „Workflows“ mit „Read and write“.
3. Beides in CodexDEV unter Einstellungen, „Git: Zugang“ eintragen.

Danach im Projekt „Bauen“ öffnen und iPhone-App, Android-App oder Windows-Programm wählen. Builds in öffentlichen Repositorys sind kostenlos, private verbrauchen dein Freikontingent bei GitHub. Eine IPA muss vor der Installation signiert werden, eine APK trägt eine Testsignatur, eine EXE ist nicht signiert und löst unter Windows eine Warnung aus.

## Grenzen

- **Hintergrund:** iOS lässt der App nach dem Verlassen rund 30 Sekunden. Längere Aufgaben brauchen die App im Vordergrund. Solange Codex arbeitet, bleibt der Bildschirm an.
- **Befehle:** iOS erlaubt keine fremden Programme. Es gibt gut 80 eingebaute Befehle, aber kein Python, kein npm, keine Compiler und keine Server. `node` ist ein kleiner Ersatz auf Basis von JavaScriptCore.
- **Git:** nur https, kein SSH, kein Rebase, keine Submodule.
- **Kein zweiter Schutzwall:** Ein erlaubter Befehl erreicht den gesamten eigenen Bereich der App, auch andere Projekte. Mehr als diesen Bereich gibt iOS keiner App.
- Codex' „Code Mode“, lokale MCP-Server und interaktive Terminalprogramme laufen unter iOS nicht.

## Selbst bauen

Auf einem Mac mit Xcode 26, [XcodeGen](https://github.com/yonaskolb/XcodeGen) und [rustup](https://rustup.rs):

```sh
bash scripts/fetch_frameworks.sh
bash engine/build.sh device
bash engine/git/build.sh device
bash scripts/build_app.sh device      # build/CodexDEV-<Version>-unsigned.ipa
```

Der erste Bau von Codex dauert rund 25 Minuten. Ohne Mac: Repository forken und Actions einschalten. Weitere Befehle stehen in `AGENTS.md`, Architektur und Projektstand in `HANDOVER.md`.

## Lizenz

GPL-3.0-or-later. Herkunft und Lizenzen aller Bestandteile: `NOTICE.md`.
