import Foundation

/// One thing in a conversation, as the app shows it. Made from Codex's thread items, live and from history alike.
struct ChatEntry: Identifiable, Equatable {
    enum Phase: Equatable { case running, done, failed, declined }

    struct FileEdit: Equatable, Identifiable {
        enum Kind: Equatable { case add, delete, update }
        var path: String
        var kind: Kind
        var movedTo: String?
        var diff: String
        var id: String { path }
        /// Codex sends new and deleted files as plain text, changed ones as a patch.
        var lines: [PatchLine] { kind == .update ? PatchLine.parse(diff) : PatchLine.whole(diff, added: kind == .add) }
        var added: Int { lines.filter { $0.kind == .added }.count }
        var removed: Int { lines.filter { $0.kind == .removed }.count }
    }

    enum Kind: Equatable {
        case user(String, attachments: [String])
        case agent(String)
        case reasoning(String)
        case command(line: String, cwd: String, output: String, exit: Int?, seconds: Double?)
        case files([FileEdit])
        /// Anything else Codex does: a search, an image, another tool.
        case tool(name: String, detail: String, symbol: String)
        case notice(String, isError: Bool)
    }

    let id: String
    var kind: Kind
    var phase: Phase

    init(id: String, kind: Kind, phase: Phase = .done) { self.id = id; self.kind = kind; self.phase = phase }

    private static func phase(_ status: String?) -> Phase {
        switch status {
        case "inProgress": return .running
        case "failed": return .failed
        case "declined": return .declined
        default: return .done
        }
    }

    /// `live`: the item has just started, so texts are still being written.
    init?(item: JSON, live: Bool = false) {
        guard let id = item["id"].string, let type = item["type"].string else { return nil }
        self.id = id
        phase = item["status"].exists ? Self.phase(item["status"].string) : live ? .running : .done
        switch type {
        case "userMessage":
            var text: [String] = [], attachments: [String] = []
            for part in item["content"].array {
                switch part["type"].string {
                case "text":
                    let (words, files) = Attachment.split(part["text"].string ?? "")
                    if !words.isEmpty { text.append(words) }
                    attachments += files
                case "localImage", "mention", "skill": if let path = part["path"].string { attachments.append(path) }
                default: break
                }
            }
            kind = .user(text.joined(separator: "\n"), attachments: attachments)
            phase = .done
        case "agentMessage", "plan":
            kind = .agent(item["text"].string ?? "")
        case "reasoning":
            kind = .reasoning(item["summary"].strings.joined(separator: "\n\n"))
        case "commandExecution":
            kind = .command(line: Self.shown(item["command"].string ?? ""), cwd: item["cwd"].string ?? "", output: item["aggregatedOutput"].string ?? "",
                            exit: item["exitCode"].int, seconds: item["durationMs"].double.map { $0 / 1000 })
        case "fileChange":
            kind = .files(Self.edits(item["changes"]))
        case "webSearch":
            kind = .tool(name: "Websuche", detail: item["query"].string ?? "", symbol: "globe")
        case "imageView":
            kind = .tool(name: "Bild angesehen", detail: (item["path"].string as NSString?)?.lastPathComponent ?? "", symbol: "photo")
        case "mcpToolCall":
            kind = .tool(name: [item["server"].string, item["tool"].string].compactMap { $0 }.joined(separator: " · "), detail: item["error"]["message"].string ?? "", symbol: "puzzlepiece.extension")
        case "contextCompaction":
            kind = .notice("Der bisherige Verlauf wurde für Codex zusammengefasst.", isError: false)
        case "enteredReviewMode": kind = .notice("Codex prüft die Änderungen: \(item["review"].string ?? "")", isError: false)
        case "exitedReviewMode": kind = .agent(item["review"].string ?? "")
        case "hookPrompt", "functionCallOutput": return nil
        default: kind = .tool(name: item["tool"].string ?? type, detail: "", symbol: "wrench.and.screwdriver")
        }
    }

    static func edits(_ changes: JSON) -> [FileEdit] {
        changes.array.compactMap { change in
            guard let path = change["path"].string else { return nil }
            let kind: FileEdit.Kind = change["kind"]["type"].string == "add" ? .add : change["kind"]["type"].string == "delete" ? .delete : .update
            return FileEdit(path: path, kind: kind, movedTo: change["kind"]["move_path"].string, diff: change["diff"].string ?? "")
        }
    }

    /// The line itself, without the shell that Codex wraps around it.
    static func shown(_ command: String) -> String {
        for shell in ["/bin/bash", "/bin/zsh", "/bin/sh", "bash", "zsh", "sh", "dash"] {
            for flag in ["-lc", "-c"] {
                let start = "\(shell) \(flag) "
                guard command.hasPrefix(start) else { continue }
                return unquoted(String(command.dropFirst(start.count))) ?? command
            }
        }
        return command
    }

    /// Undoes shell quoting of one word: '…', "…", \x and pieces of them next to each other.
    static func unquoted(_ text: String) -> String? {
        var out = "", rest = Array(text)[...]
        while let c = rest.popFirst() {
            switch c {
            case "'":
                guard let end = rest.firstIndex(of: "'") else { return nil }
                out += String(rest[..<end]); rest = rest[(end + 1)...]
            case "\"":
                var closed = false
                while let d = rest.popFirst() {
                    if d == "\"" { closed = true; break }
                    if d == "\\", let e = rest.first, "\"\\$`".contains(e) { out.append(e); rest.removeFirst() } else { out.append(d) }
                }
                if !closed { return nil }
            case "\\": if let d = rest.popFirst() { out.append(d) }
            case " ", "\n": return nil // more than one word
            default: out.append(c)
            }
        }
        return out
    }
}

/// One line of a patch, with its place in both versions.
struct PatchLine: Equatable {
    enum Kind { case same, added, removed, gap }
    var kind: Kind
    var text: String
    var old: Int?
    var new: Int?

    static func whole(_ text: String, added: Bool) -> [PatchLine] {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines.enumerated().map { PatchLine(kind: added ? .added : .removed, text: $1, old: added ? nil : $0 + 1, new: added ? $0 + 1 : nil) }
    }

    /// Reads unified diffs, with or without file headers.
    static func parse(_ diff: String) -> [PatchLine] {
        var out: [PatchLine] = [], old = 0, new = 0, inside = false
        var lines = diff.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        for line in lines {
            if line.hasPrefix("@@") {
                let numbers = line.split(separator: " ").dropFirst().prefix(2).map { Int($0.dropFirst().split(separator: ",").first ?? "") ?? 1 }
                old = numbers.first ?? 1; new = numbers.last ?? 1
                if !out.isEmpty { out.append(PatchLine(kind: .gap, text: "")) }
                inside = true
                continue
            }
            if line.hasPrefix("diff --git") { inside = false }
            guard inside, let first = line.first else { if inside { out.append(PatchLine(kind: .same, text: "", old: old, new: new)); old += 1; new += 1 }; continue }
            let text = String(line.dropFirst())
            switch first {
            case "+": out.append(PatchLine(kind: .added, text: text, new: new)); new += 1
            case "-": out.append(PatchLine(kind: .removed, text: text, old: old)); old += 1
            case " ": out.append(PatchLine(kind: .same, text: text, old: old, new: new)); old += 1; new += 1
            default: break // "\ No newline at end of file"
            }
        }
        return out
    }
}

/// Files that go with a message. Codex reads them itself, so a message only names their paths.
enum Attachment {
    private static let start = "\n\n[CodexDEV-Anhang] "
    static let images: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]

    static func input(_ text: String, _ files: [URL]) -> [[String: Any]] {
        let pictures = files.filter { images.contains($0.pathExtension.lowercased()) }
        let others = files.filter { !images.contains($0.pathExtension.lowercased()) }
        let words = text + others.map { start + $0.path }.joined()
        return (words.isEmpty ? [] : [["type": "text", "text": words]]) + pictures.map { ["type": "localImage", "path": $0.path] }
    }
    static func split(_ text: String) -> (String, [String]) {
        let parts = text.components(separatedBy: start)
        return (parts[0], Array(parts.dropFirst()))
    }
}
