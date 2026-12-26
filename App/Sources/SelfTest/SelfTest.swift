#if DEBUG
import Foundation

/// The function test: starts the real app-server in this app, lets it work through requests against a stand-in for the
/// model, and writes what happened to Documents/selftest.json. Runs only with `-selftest <base url>`, never with a real token.
/// The stand-in is tests/mock_responses.py.
@MainActor
enum SelfTest {
    static var endpoint: ModelEndpoint? { argument("-selftest").map { ModelEndpoint(baseURL: $0) } }
    private static func argument(_ name: String) -> String? {
        let all = ProcessInfo.processInfo.arguments
        guard let i = all.firstIndex(of: name), i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    private static var report: [String: Any] = [:]
    private static var checks: [[String: Any]] = []
    private static let start = Date()

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        checks.append(["name": name, "ok": ok, "detail": detail, "seconds": Date().timeIntervalSince(start)])
        NSLog("SELFTEST %@ %@ %@", ok ? "ok" : "FAILED", name, detail)
        save(done: false)
    }

    private static func save(done: Bool) {
        report["checks"] = checks
        report["done"] = done
        report["ok"] = done && checks.allSatisfy { $0["ok"] as? Bool == true }
        report["memoryMB"] = memory()
        let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try? data?.write(to: Folders.documents.appendingPathComponent("selftest.json"), options: .atomic)
    }

    static func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    static func run(_ endpoint: ModelEndpoint) async {
        let server = AppServer()
        do {
            try Folders.prepare()
            let project = Folders.projects.appendingPathComponent("Funktionstest", isDirectory: true)
            try? FileManager.default.removeItem(at: project)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            report["memoryBeforeMB"] = memory()

            AppServer.prepareShell()
            await shell(in: project)

            if let oauth = argument("-oauth") { await SignInTest.run(oauth, models: endpoint, check: check) }

            AppServer.setToken("mock-access-token")
            var approvals: [String] = [], text = "", outputs: [String] = [], methods: Set<String> = [], completed: JSON?
            var finished: CheckedContinuation<Void, Never>?
            server.onRequest = { id, method, _ in approvals.append(method); server.respond(id, ["decision": "accept"]) }
            server.onNotification = { method, params in
                methods.insert(method)
                if method == "item/agentMessage/delta" { text += params["delta"].string ?? "" }
                if method == "item/completed", params["item"]["type"].string == "commandExecution" {
                    outputs.append("\(params["item"]["exitCode"].int ?? -1): \(params["item"]["aggregatedOutput"].string ?? "")")
                }
                if method == "turn/completed" { completed = params["turn"]; finished?.resume(); finished = nil }
            }
            func turn(_ thread: String, _ prompt: String) async throws {
                completed = nil; text = ""
                try await server.call("turn/start", ["threadId": thread, "input": [["type": "text", "text": prompt]]])
                DispatchQueue.main.asyncAfter(deadline: .now() + 120) { finished?.resume(); finished = nil }
                if completed == nil { await withCheckedContinuation { finished = $0 } }
            }

            let began = Date()
            try await server.start(endpoint)
            report["startSeconds"] = Date().timeIntervalSince(began)
            check("Codex app-server started", server.state == .ready, "Codex \(server.version)")

            let models = try await server.call("model/list")
            check("model/list", !models["data"].array.isEmpty, models["data"].array.compactMap { $0["model"].string }.joined(separator: " "))

            var threads: [String] = []
            for model in ["gpt-5.5", "gpt-6.1-sol"] {
                approvals = []; outputs = []
                try? FileManager.default.removeItem(at: project.appendingPathComponent("hallo.txt"))
                let thread = try await server.call("thread/start", ["cwd": project.path, "model": model, "approvalPolicy": "untrusted", "sandbox": "danger-full-access"])
                let id = thread["thread"]["id"].string ?? ""
                threads.append(id)
                try await turn(id, "Teste die Werkzeuge")
                check("\(model): turn completed", completed?["status"].string == "completed", completed?["error"].exists == true ? completed!["error"].text : "")
                check("\(model): command ran in the project", outputs.contains { $0.contains("codexdev-42") && $0.contains("/Projekte/Funktionstest") }, outputs.joined(separator: "|"))
                check("\(model): approvals asked", approvals.contains("item/commandExecution/requestApproval") && approvals.contains("item/fileChange/requestApproval"), approvals.joined(separator: " "))
                let file = try? String(contentsOf: project.appendingPathComponent("hallo.txt"), encoding: .utf8)
                check("\(model): file written by apply_patch", file == "Hallo aus Codex\n", file ?? "missing")
                check("\(model): answer streamed", text.contains("codexdev-42"), text)
            }
            let list = try await server.call("thread/list", ["limit": 10])
            check("thread/list", threads.allSatisfy { id in list["data"].array.contains { $0["id"].string == id } }, "\(list["data"].array.count)")
            report["memoryRunningMB"] = memory()

            // The server ends, starts again in the same process and finds the session.
            await server.stop()
            check("Codex ended", server.state == .stopped)
            try await server.start(endpoint)
            let resumed = try await server.call("thread/resume", ["threadId": threads[0], "cwd": project.path, "approvalPolicy": "untrusted", "sandbox": "danger-full-access"])
            check("session resumed after a restart", resumed["thread"]["turns"].array.count == 1, "\(resumed["thread"]["turns"].array.count) turns")
            try await turn(threads[0], "Antworte nur Text")
            check("resumed session answers", completed?["status"].string == "completed" && !text.isEmpty, text)

            // A renewed token reaches the next request without a restart.
            AppServer.setToken("expired")
            try await turn(threads[0], "Antworte nur Text")
            let refused = completed?["status"].string == "failed"
            AppServer.setToken("mock-access-token")
            try await turn(threads[0], "Antworte nur Text")
            check("token replaced while running", refused && completed?["status"].string == "completed", "refused: \(refused)")
            report["notifications"] = methods.sorted()
            await server.stop()
        } catch {
            check("no error", false, error.localizedDescription)
        }
        report["log"] = String((try? String(contentsOf: Folders.log, encoding: .utf8))?.suffix(6000) ?? "")
        save(done: true)
    }

    /// What the runner recorded for its newest processes, to explain a wrong exit code.
    private static func exitCodes() -> String {
        typealias Status = @convention(c) (Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ios_pidStatus") else { return "?" }
        let status = unsafeBitCast(symbol, to: Status.self)
        return (1...40).map { "\(status(Int32($0)))" }.joined(separator: " ")
    }

    /// The programs Codex relies on, each through the real tool runner.
    private static func shell(in project: URL) async {
        let cases: [(String, String)] = [
            ("echo hallo | tr a-z A-Z", "HALLO"), ("echo hallo | tr a-z A-Z; echo $?", "HALLO\n0"), ("printf 'c\\na\\nb\\n' | sort | head -2 | tail -1", "b"),
            ("echo hallo | cat", "hallo"), ("echo hallo | tr -d l", "hao"), ("false | true; echo $?; true | false; echo $?", "0\n1"),
            ("echo eins > a.txt; echo zwei >> a.txt; cat a.txt | wc -l | tr -d ' '", "2"),
            ("sed -n '2p' a.txt", "zwei"), ("grep -rn zwei . | cut -d: -f2", "2"), ("rg -n eins a.txt", "1:eins"),
            ("awk 'END{print NR*21}' a.txt", "42"), ("find . -name '*.txt' | xargs basename", "a.txt"),
            ("for i in $(seq 1 3); do printf $i; done; echo", "123"), ("bash -lc 'echo $((6*7))'", "42"),
            ("mkdir -p x/y && touch x/y/z && ls x/y && rm x/y/z && rmdir x/y x && test ! -e x && echo weg", "z\nweg"),
            ("cd /tmp 2>/dev/null; cd \"$OLDPWD\"; false || echo $?", "1"), ("tar cf t.tar a.txt && tar tf t.tar", "a.txt"),
            ("node -e 'console.log([1,2].map(x=>x*2), {a:1})'", "[ 2, 4 ] { a: 1 }"),
            ("printf 'const t=require(\"node:test\"),a=require(\"assert\");t(\"geht\",()=>a.equal(1,1))' > t.js; node --test t.js", "ok 1 - geht"),
            ("printf hallo | shasum -a 256 | cut -c1-8", "d3751d33"), ("which sed >/dev/null && echo da", "da"),
            ("mktemp -d | grep -c tmp", "1"), ("git init -q && git config user.name T && git config user.email t@example.com && git add a.txt && git commit -qm eins && git log --format=%s", "eins"),
            ("echo drei >> a.txt; git diff | grep '^+drei'; git status --porcelain a.txt", "+drei\n M a.txt"),
            ("cat <<EOF\n$((1+1))\nEOF", "2"), ("unbekannt_xyz; echo $?", "127"), ("echo ende | tr a-z A-Z", "ENDE"),
        ]
        for (line, expected) in cases {
            let collected = Collector()
            let command = ShellCommand()
            let watchdog = Task { try await Task.sleep(for: .seconds(20)); check("shell: hangs: \(line)", false, collected.text); command.cancel() }
            let status = await command.run(line, in: project) { collected.add($0) }
            watchdog.cancel()
            let output = collected.text.trimmingCharacters(in: .whitespacesAndNewlines)
            check("shell: \(line)", status == 0 && output == expected || (expected == "127" && output.hasSuffix("127")), "\(status): \(output)")
            if status != 0 { check("exit codes by process: \(line)", true, exitCodes()) }
        }
        // A long command can be stopped, and the shell works afterwards.
        let slow = ShellCommand(), began = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { slow.cancel() }
        _ = await slow.run("sleep 20", in: project) { _ in }
        let collected = Collector()
        _ = await ShellCommand().run("echo weiter", in: project) { collected.add($0) }
        check("shell: a command can be stopped", Date().timeIntervalSince(began) < 10 && collected.text.contains("weiter"), String(format: "%.1f s", Date().timeIntervalSince(began)))
    }
}

final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var parts = ""
    func add(_ s: String) { lock.lock(); parts += s; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return parts }
}
#endif
