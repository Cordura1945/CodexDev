// Checks of the app's Foundation-only code. Runs on any system with Swift: scripts/logic_test.sh
import Foundation

var failures = 0
func expect<T: Equatable>(_ actual: T, _ wanted: T, _ name: String) {
    if actual == wanted { print("ok     \(name)") } else { failures += 1; print("FAILED \(name)\n  is     \(actual)\n  should \(wanted)") }
}
func json(_ s: String) -> JSON { JSON(data: Data(s.utf8))! }

// Shell wrappers and quoting, as Codex 0.160 writes them
expect(ChatEntry.shown(#"/bin/bash -lc 'echo hallo'"#), "echo hallo", "plain wrapper")
expect(ChatEntry.shown(#"/bin/sh -c "offen"#), #"/bin/sh -c "offen"#, "broken quoting stays as it is")
expect(ChatEntry.shown(#"/bin/bash -lc 'echo codexdev-$((20+22)) && printf '"'b\\na\\n' | sort""#), #"echo codexdev-$((20+22)) && printf 'b\na\n' | sort"#, "mixed quoting")
expect(ChatEntry.shown("/bin/sh -c ls"), "ls", "bare word")
expect(ChatEntry.shown("git status"), "git status", "no wrapper")

// Patches
let patch = "@@ -1,3 +1,4 @@\n eins\n-zwei\n+ZWEI\n drei\n+vier\n\\ No newline at end of file\n@@ -10 +11,2 @@\n x\n+y\n"
let lines = PatchLine.parse(patch)
expect(lines.map { "\($0.old ?? 0)/\($0.new ?? 0)\($0.text)" }, ["1/1eins", "2/0zwei", "0/2ZWEI", "3/3drei", "0/4vier", "0/0", "10/11x", "0/12y"], "patch lines and numbers")
expect(PatchLine.parse("diff --git a/x b/x\nindex 1..2\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n").map(\.text), ["a", "b"], "git headers are no changes")
expect(PatchLine.parse("@@ -1,2 +1,2 @@\n---\n+++x\n z\n").map(\.text), ["--", "++x", "z"], "changed lines that look like headers")
expect(PatchLine.whole("a\nb\n", added: true).count, 2, "new file")

// Items
let command = ChatEntry(item: json(#"{"type":"commandExecution","id":"c","command":"/bin/sh -c 'ls'","cwd":"/p","status":"failed","aggregatedOutput":"x","exitCode":2,"durationMs":1500}"#))!
expect(command, { var e = ChatEntry(id: "c", kind: .command(line: "ls", cwd: "/p", output: "x", exit: 2, seconds: 1.5)); e.phase = .failed; return e }(), "command item")
expect(ChatEntry(item: json(#"{"type":"etwasNeues","id":"n"}"#)) != nil, true, "unknown items do not break the chat")
expect(ChatEntry(item: json(#"{"id":"n"}"#)) == nil, true, "no type")

// Attachments survive the way through Codex
let input = Attachment.input("Sieh dir das an", [URL(fileURLWithPath: "/a/b c.pdf"), URL(fileURLWithPath: "/a/bild.PNG")])
let item: [String: Any] = ["type": "userMessage", "id": "u", "content": input]
expect(ChatEntry(item: JSON(item))!.kind, .user("Sieh dir das an", attachments: ["/a/b c.pdf", "/a/bild.PNG"]), "attachments")

// Hints on the approval card
for line in ["rm -rf x", "ls && rm a", "find . -name x -delete", "git push", "git -C a push origin main", "git reset --hard", "git clean -fd", "git checkout -- a", "curl -s https://x", "cat ../a", "ls ~/x"] {
    expect(Caution.about(line).isEmpty, false, "warns: \(line)")
}
for line in ["ls -la", "git status", "git commit -m 'push'", "npm run format", "git checkout main", "grep -rn term .", "sed -n 1,5p a.txt"] {
    expect(Caution.about(line), [], "stays quiet: \(line)")
}
expect(ChatEntry(item: json(#"{"type":"commandExecution","id":"c","command":"dash -c 'ls -l'"}"#))!.kind, .command(line: "ls -l", cwd: "", output: "", exit: nil, seconds: nil), "dash is not shown")

// Building on GitHub
expect(Templates.identifier("Meine Über-App 2"), "MeineUeberApp2", "identifier")
expect(Templates.identifier("2048"), "App2048", "identifier starts with a letter")
expect(Templates.identifier("日本"), "App1", "identifier without usable letters")
expect(Templates.identifier("Café crème"), "CafeCreme", "accents")
expect(Templates.display(#"Tom & "Jerry" <$(x)>\"#), "Tom  Jerry x", "name is safe in source code")
expect(Repository.name(for: "Meine Über-App!"), "Meine-Ueber-App", "repository name")
let web = URL(string: "https://github.com")!
expect(Repository(remote: "https://github.com/CodexDev-Output/a.b.git", web: web)?.path, "CodexDev-Output/a.b", "remote")
expect(Repository(remote: "https://gitlab.com/a/b", web: web), nil, "another server")
expect(Repository(remote: "https://github.com/a/b/c", web: web), nil, "no repository")
let rawLog = "\u{FEFF}2026-12-26T12:00:00.0000000Z ##[group]Run x\n2026-12-26T12:00:01.0000000Z \u{1B}[31mA.cs(9,5): error CS1002: ; expected\u{1B}[0m\r\n2026-12-26T12:00:02.0000000Z ok\n2026-12-26T12:00:02.0000000Z ##[error]Process completed with exit code 1.\n"
expect(BuildLog.clean(rawLog).components(separatedBy: "\n")[1], "A.cs(9,5): error CS1002: ; expected", "log without times and colours")
expect(BuildLog.excerpt(BuildLog.clean(rawLog)).hasPrefix("A.cs(9,5): error CS1002"), true, "excerpt starts at the error")
expect(BuildLog.excerpt((1...200).map { "zeile \($0)" }.joined(separator: "\n")).hasSuffix("zeile 200"), true, "excerpt without errors is the end")
expect(BuildLog.excerpt("").isEmpty, true, "empty log")
expect(GitHub.explain(422, json(#"{"message":"x","errors":[{"message":"name already exists on this account"}]}"#)), "Ein Repository mit diesem Namen gibt es dort schon.", "name taken")
let templates = URL(fileURLWithPath: "App/Resources/Templates")
for kind in AppKind.allCases {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Meine Über-App")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "eigene".write(to: folder.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
    expect(Templates.fits(folder), true, "\(kind): empty project")
    try Templates.write(kind, to: folder, from: templates)
    expect(Templates.fits(folder), false, "\(kind): no longer empty")
    expect(Templates.workflows(folder), ["build.yml"], "\(kind): workflow found")
    expect(try String(contentsOf: folder.appendingPathComponent("AGENTS.md"), encoding: .utf8), "eigene", "\(kind): own file kept")
    let left = (FileManager.default.subpaths(atPath: folder.path) ?? []).filter { $0.contains("__") || ((try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) ?? "").contains("__") }
    expect(left, [], "\(kind): everything filled in")
    try FileManager.default.removeItem(at: folder.deletingLastPathComponent())
}

exit(failures == 0 ? 0 : 1)
