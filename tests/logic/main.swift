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

exit(failures == 0 ? 0 : 1)
