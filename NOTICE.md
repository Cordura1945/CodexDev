# Herkunft und Lizenzen

CodexDEV steht unter der **GNU General Public License, Version 3 oder später** (`LICENSE`).

**Zusätzliche Erlaubnis nach Abschnitt 7 der GPL:** CodexDEV darf mit den unten genannten Teilen verbunden und in dieser Verbindung weitergegeben werden, auch wo einzelne Dateien der Unix-Werkzeuge unter der Apple Public Source License stehen, sowie mit den Systembibliotheken von iOS. Für alle übrigen Teile gilt die GPL.

| Teil | Quelle | Lizenz | Verwendung |
|---|---|---|---|
| OpenAI Codex 0.160.0 | https://github.com/openai/codex (`rust-v0.160.0`) | Apache-2.0 | der Agent selbst, für iOS angepasst (`engine/codex-ios.patch`) |
| iOS-Port von Codex, Werkzeugausführung | https://github.com/holzschu/a-shell (Commit `65fd19e`) | BSD-3-Clause | Grundlage des Patches und von `engine/CodexHost.m` |
| ios_system und Unix-Befehle | https://github.com/holzschu/ios_system | BSD-3-Clause; Befehle überwiegend BSD, einzelne Dateien APSL | Shell-Befehle innerhalb der App |
| dash, libedit, ncurses | mit a-Shell ausgeliefert | BSD-3-Clause, MIT | Shell |
| ripgrep 15.2.0 | https://github.com/BurntSushi/ripgrep | MIT oder Unlicense | `rg` |
| libgit2, git2-rs | https://github.com/libgit2/libgit2, https://github.com/rust-lang/git2-rs | GPL-2.0 mit Linking Exception; MIT oder Apache-2.0 | Git |
| Rust-Bibliotheken | crates.io, siehe `App/Resources/Licenses/Rust-Bibliotheken.txt` | überwiegend MIT und Apache-2.0, einige MPL-2.0 | in Codex, ripgrep und Git |
| CA-Zertifikate | https://github.com/certifi/python-certifi | MPL-2.0 | `cacert.pem` |
| Editor, Syntaxfarben, Markdown | https://github.com/Cordura1945/ClaudeDEV | GPL-2.0-or-later | `App/Sources/Shared` |

Alle Lizenztexte liegen in `App/Resources/Licenses` und sind in der App unter „Einstellungen → Lizenzen“ lesbar. `scripts/rust_licenses.py` erzeugt die Liste der Rust-Bibliotheken neu.

**Weitergabe der IPA:** Wer die App weitergibt, muss den passenden Quelltext zugänglich machen. Dafür genügt dieses Repository am zugehörigen Commit: Es nennt für jede fremde Quelle Version und Prüfsumme.

Aus Foundry, Husk oder StikJIT ist nichts enthalten.

„OpenAI“, „ChatGPT“ und „Codex“ sind Bezeichnungen von OpenAI. CodexDEV ist ein unabhängiges Projekt und keine App von OpenAI. App-Icon und Zeichen wurden für CodexDEV entworfen.
