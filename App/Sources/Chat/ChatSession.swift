import Foundation
import Observation

/// Something Codex wants to do and may not do without the user.
struct Approval: Identifiable {
    enum Kind { case command(String, cwd: String), files([ChatEntry.FileEdit]), permission(String) }
    let id: String
    let request: Any
    let kind: Kind
    let reason: String?
    /// Set when Codex offers to allow the same kind of command from now on.
    let raw: JSON
}

struct Question: Identifiable {
    struct Item: Identifiable { let id: String; let header: String; let text: String; let options: [(label: String, detail: String)]; let secret: Bool }
    let id: String
    let request: Any
    let items: [Item]
}

struct PlanStep: Equatable { let text: String; let status: String }

enum ApprovalMode: String, CaseIterable, Codable, Identifiable {
    case ask = "untrusted", never = "never"
    var id: String { rawValue }
    var title: String { self == .ask ? "Vor Änderungen fragen" : "Selbstständig arbeiten" }
    var detail: String {
        self == .ask ? "Codex fragt vor Befehlen und Dateiänderungen. Einfache Lesebefehle laufen ohne Rückfrage."
            : "Codex führt Befehle aus und ändert Dateien ohne Rückfrage, auch außerhalb des Projektordners in „Auf meinem iPhone → CodexDEV“."
    }
}

/// One conversation. Codex keeps it on disk; this is what the app shows of it.
@MainActor @Observable
final class ChatSession: Identifiable {
    let project: URL
    private(set) var threadID: String?
    var title = ""
    /// What the user has typed and not sent; it stays when the view goes away.
    var draft = ""
    private(set) var entries: [ChatEntry] = []
    private(set) var plan: [PlanStep] = []
    private(set) var approvals: [Approval] = []
    private(set) var questions: [Question] = []
    private(set) var turnID: String?
    private(set) var sending = false
    private(set) var stopping = false
    private(set) var tokens = 0
    private(set) var contextWindow: Int?
    /// Shown while Codex tries again by itself.
    private(set) var retrying: String?
    /// Changed files of the latest turn, as one patch.
    private(set) var diff = ""
    var model: String
    var effort: String
    var mode: ApprovalMode
    /// Loaded into the running server; after a restart of Codex it has to be resumed.
    @ObservationIgnored var attached = false
    @ObservationIgnored private unowned let server: AppServer
    @ObservationIgnored private var index: [String: Int] = [:]
    nonisolated let id = UUID()

    var running: Bool { turnID != nil || sending }
    var waiting: Bool { !approvals.isEmpty || !questions.isEmpty }

    init(server: AppServer, project: URL, threadID: String? = nil, title: String = "", model: String, effort: String, mode: ApprovalMode) {
        self.server = server; self.project = project; self.threadID = threadID; self.title = title
        self.model = model; self.effort = effort; self.mode = mode
    }

    private var settings: [String: Any] {
        ["cwd": project.path, "model": model, "approvalPolicy": mode.rawValue, "sandbox": "danger-full-access", "developerInstructions": Instructions.text]
    }

    /// Opens the saved conversation, or picks it up again after Codex was restarted.
    func attach() async throws {
        guard !attached else { return }
        if let threadID {
            let answer = try await server.call("thread/resume", settings.merging(["threadId": threadID]) { $1 })
            show(answer["thread"])
        } else {
            let answer = try await server.call("thread/start", settings)
            guard let id = answer["thread"]["id"].string else { throw ServerError(message: "Codex hat keine Sitzung angelegt.") }
            threadID = id
        }
        attached = true
    }

    private func show(_ thread: JSON) {
        entries = []; index = [:]
        if let name = thread["name"].string, !name.isEmpty { title = name }
        for turn in thread["turns"].array {
            for item in turn["items"].array { if let entry = ChatEntry(item: item) { put(entry) } }
            if let message = turn["error"]["message"].string { put(ChatEntry(id: "error-" + (turn["id"].string ?? UUID().uuidString), kind: .notice(message, isError: true), phase: .failed)) }
            if turn["status"].string == "interrupted" { put(ChatEntry(id: "stop-" + (turn["id"].string ?? UUID().uuidString), kind: .notice("Angehalten", isError: false))) }
        }
        // What was open when the app ended does not run any more.
        for i in entries.indices where entries[i].phase == .running { entries[i].phase = .failed }
    }

    private func put(_ entry: ChatEntry) {
        if let i = index[entry.id] { entries[i] = entry } else { index[entry.id] = entries.count; entries.append(entry) }
    }

    // MARK: Actions

    /// Starts a turn, or adds to the one that runs.
    func send(_ text: String, files: [URL] = []) async throws {
        let input = Attachment.input(text, files)
        guard !input.isEmpty else { return }
        sending = true
        defer { sending = false }
        if let turnID, let threadID {
            do {
                try await server.call("turn/steer", ["threadId": threadID, "expectedTurnId": turnID, "input": input])
                return
            } catch let error as ServerError where self.turnID == nil {
                _ = error // it ended just now: a new turn follows
            }
        }
        try await attach()
        diff = ""; plan = []; retrying = nil
        if title.isEmpty { title = String(text.split(separator: "\n").first.map(String.init)?.prefix(80) ?? "Anhang") }
        let answer = try await server.call("turn/start", ["threadId": threadID ?? "", "input": input, "model": model, "effort": effort, "approvalPolicy": mode.rawValue, "cwd": project.path])
        if turnID == nil, answer["turn"]["status"].string == "inProgress", ended != answer["turn"]["id"].string { turnID = answer["turn"]["id"].string }
    }
    @ObservationIgnored private var ended: String?

    func stop() async {
        guard let threadID, let turnID, !stopping else { return }
        stopping = true
        do { try await server.call("turn/interrupt", ["threadId": threadID, "turnId": turnID], timeout: 20) } catch { stopping = false; notice(error.localizedDescription, isError: true) }
    }

    func compact() async throws {
        try await attach()
        try await server.call("thread/compact/start", ["threadId": threadID ?? ""])
    }

    func review() async throws {
        try await attach()
        try await server.call("review/start", ["threadId": threadID ?? "", "target": ["type": "uncommittedChanges"]])
    }

    func answer(_ approval: Approval, _ decision: String) {
        if case .permission = approval.kind {
            let granted = decision == "decline" ? [:] : approval.raw["permissions"].object ?? [:]
            server.respond(approval.request, ["permissions": granted, "scope": decision == "acceptForSession" ? "session" : "turn"])
        } else {
            server.respond(approval.request, ["decision": decision])
        }
        approvals.removeAll { $0.id == approval.id }
    }

    func answer(_ question: Question, _ answers: [String: String]) {
        server.respond(question.request, ["answers": answers.mapValues { ["answers": [$0]] }])
        questions.removeAll { $0.id == question.id }
    }

    /// The server is gone: nothing runs, and open questions can no longer be answered.
    func detach(_ why: String?) {
        attached = false
        approvals = []; questions = []
        if turnID != nil, let why { notice(why, isError: true) }
        turnID = nil; stopping = false; retrying = nil
        for i in entries.indices where entries[i].phase == .running { entries[i].phase = .failed }
    }

    func notice(_ text: String, isError: Bool) {
        put(ChatEntry(id: UUID().uuidString, kind: .notice(text, isError: isError), phase: isError ? .failed : .done))
    }

    // MARK: From Codex

    func request(_ id: Any, _ method: String, _ params: JSON) {
        let key = "\(id)"
        let reason = params["reason"].string
        switch method {
        case "item/commandExecution/requestApproval":
            approvals.append(Approval(id: key, request: id, kind: .command(ChatEntry.shown(params["command"].string ?? ""), cwd: params["cwd"].string ?? project.path), reason: reason, raw: params))
        case "item/fileChange/requestApproval":
            var edits: [ChatEntry.FileEdit] = []
            if let i = index[params["itemId"].string ?? ""], case .files(let all) = entries[i].kind { edits = all }
            approvals.append(Approval(id: key, request: id, kind: .files(edits), reason: reason, raw: params))
        case "item/permissions/requestApproval":
            approvals.append(Approval(id: key, request: id, kind: .permission(params["permissions"].text), reason: reason, raw: params))
        case "item/tool/requestUserInput":
            questions.append(Question(id: key, request: id, items: params["questions"].array.map { q in
                Question.Item(id: q["id"].string ?? "", header: q["header"].string ?? "", text: q["question"].string ?? "",
                              options: q["options"].array.map { ($0["label"].string ?? "", $0["description"].string ?? "") }, secret: q["isSecret"].bool ?? false)
            }))
        case "mcpServer/elicitation/request":
            server.respond(id, ["action": "decline"])
            notice("Ein MCP-Server wollte eine Eingabe, die CodexDEV noch nicht unterstützt.", isError: false)
        default:
            server.refuse(id, "CodexDEV does not support \(method)")
        }
    }

    func notification(_ method: String, _ params: JSON) {
        switch method {
        case "turn/started":
            turnID = params["turn"]["id"].string
            stopping = false
        case "turn/completed":
            let turn = params["turn"]
            ended = turn["id"].string
            turnID = nil; stopping = false; retrying = nil
            approvals = []; questions = []
            for i in entries.indices where entries[i].phase == .running { entries[i].phase = turn["status"].string == "completed" ? .done : .failed }
            if turn["status"].string == "failed" { notice(Self.explain(turn["error"]), isError: true) }
            if turn["status"].string == "interrupted" { notice("Angehalten", isError: false) }
        case "item/started":
            if let entry = ChatEntry(item: params["item"], live: true) { put(entry) }
            retrying = nil
        case "item/completed":
            guard var entry = ChatEntry(item: params["item"]) else { break }
            // The final item can leave out output that was already streamed.
            if case .command(let line, let cwd, "", let exit, let seconds) = entry.kind, let i = index[entry.id], case .command(_, _, let seen, _, _) = entries[i].kind {
                entry.kind = .command(line: line, cwd: cwd, output: seen, exit: exit, seconds: seconds)
            }
            put(entry)
        case "item/agentMessage/delta", "item/plan/delta":
            change(params, new: .agent("")) { if case .agent(let s) = $0 { $0 = .agent(s + (params["delta"].string ?? "")) } }
        case "item/reasoning/summaryTextDelta":
            change(params, new: .reasoning("")) { if case .reasoning(let s) = $0 { $0 = .reasoning(s + (params["delta"].string ?? "")) } }
        case "item/reasoning/summaryPartAdded":
            change(params, new: .reasoning("")) { if case .reasoning(let s) = $0, !s.isEmpty { $0 = .reasoning(s + "\n\n") } }
        case "item/commandExecution/outputDelta":
            change(params, new: nil) {
                guard case .command(let line, let cwd, let output, let exit, let seconds) = $0 else { return }
                // Long output keeps its end; Codex itself has all of it.
                $0 = .command(line: line, cwd: cwd, output: String((output + (params["delta"].string ?? "")).suffix(200_000)), exit: exit, seconds: seconds)
            }
        case "item/fileChange/patchUpdated":
            change(params, new: nil) { if case .files = $0 { $0 = .files(ChatEntry.edits(params["changes"])) } }
        case "turn/plan/updated":
            plan = params["plan"].array.map { PlanStep(text: $0["step"].string ?? "", status: $0["status"].string ?? "") }
        case "turn/diff/updated": diff = params["diff"].string ?? ""
        case "thread/tokenUsage/updated":
            tokens = params["tokenUsage"]["last"]["totalTokens"].int ?? tokens
            contextWindow = params["tokenUsage"]["modelContextWindow"].int ?? contextWindow
        case "thread/name/updated": if let name = params["threadName"].string ?? params["name"].string { title = name }
        case "error":
            if params["willRetry"].bool == true { retrying = Self.explain(params["error"]) }
        case "serverRequest/resolved":
            if let id = params["requestId"].raw { approvals.removeAll { $0.id == "\(id)" }; questions.removeAll { $0.id == "\(id)" } }
        default: break
        }
    }

    private func change(_ params: JSON, new: ChatEntry.Kind?, _ edit: (inout ChatEntry.Kind) -> Void) {
        guard let id = params["itemId"].string else { return }
        if index[id] == nil, let new { put(ChatEntry(id: id, kind: new, phase: .running)) }
        if let i = index[id] { edit(&entries[i].kind) }
    }

    static let usageLink = "https://chatgpt.com/settings/usage"

    /// Codex's message, and for the known problems with a ChatGPT plan what the user can do.
    static func explain(_ error: JSON) -> String {
        let message = error["message"].string ?? "Unbekannter Fehler"
        let all = message + " " + (error["additionalDetails"].string ?? "")
        if all.contains("subscription_sharing_user_not_eligible") { return "Dein ChatGPT-Konto erlaubt die Nutzung in dieser App nicht. Nötig ist ein persönliches Konto mit einem passenden Plan, zum Beispiel Plus oder Pro." }
        if all.contains("usage_limit_exceeded") || error["codexErrorInfo"].string == "usageLimitExceeded" { return "Das Nutzungslimit deines ChatGPT-Plans ist erreicht. Stand und Rücksetzzeit: \(usageLink)" }
        if all.contains("subscription_sharing_usage_unavailable") { return "OpenAI kann dein Plan-Kontingent gerade nicht prüfen. Bitte in ein paar Minuten noch einmal versuchen." }
        if all.contains("subscription_sharing_unsupported_capability") { return "Diese Funktion ist mit der ChatGPT-Anmeldung in Dritt-Apps nicht erlaubt: \(message)" }
        if error["codexErrorInfo"].string == "unauthorized" || all.contains("401") { return "OpenAI hat die Anmeldung nicht angenommen. Bitte sende die Nachricht noch einmal, sonst melde dich in den Einstellungen neu an." }
        if error["codexErrorInfo"].string == "contextWindowExceeded" { return "Die Sitzung ist zu lang für das Modell. Fasse den Verlauf zusammen oder beginne eine neue Sitzung." }
        return message
    }
}
