import Foundation
import Observation
import UIKit

struct SessionInfo: Identifiable, Equatable {
    let id: String
    var title: String
    var project: String?
    var updated: Date
    var model: String?
}

struct ModelChoice: Identifiable, Equatable {
    var id: String
    var name: String
    var detail: String
    var efforts: [String]
    var defaultEffort: String
}

/// The app's centre: the running Codex, the sign-in, and the open conversations.
@MainActor @Observable
final class Workbench {
    let server = AppServer()
    let account: Account
    let settings = Settings.shared
    private(set) var projects: [Project] = []
    private(set) var history: [SessionInfo] = []
    private(set) var open: [ChatSession] = []
    private(set) var models: [ModelChoice] = []
    var problem: String?
    @ObservationIgnored private let endpoint: ModelEndpoint
    @ObservationIgnored private var starting: Task<Void, Error>?
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    init(endpoint: ModelEndpoint = .chatGPT, account: Account? = nil) {
        self.endpoint = endpoint
        self.account = account ?? Account()
        try? Folders.prepare()
        AppServer.prepareShell()
        reloadProjects()
        server.onNotification = { [weak self] method, params in self?.notification(method, params) }
        server.onRequest = { [weak self] id, method, params in
            guard let self else { return }
            guard let session = self.session(params["threadId"].string) else { return self.server.refuse(id, "unknown thread") }
            session.request(id, method, params)
        }
    }

    @ObservationIgnored private var terminals: [String: Terminal] = [:]
    func terminal(_ project: Project) -> Terminal {
        if let known = terminals[project.id] { return known }
        let new = Terminal(project: project.folder)
        terminals[project.id] = new
        return new
    }

    @ObservationIgnored private var builders: [String: Builder] = [:]
    func builder(_ project: Project) -> Builder {
        if let known = builders[project.id] { return known }
        let new = Builder(project: project)
        builders[project.id] = new
        return new
    }

    func reloadProjects() { projects = Projects.all() }

    // MARK: Codex

    /// Starts Codex if it does not run. Everything that needs it calls this first.
    func ready() async throws {
        if server.state == .ready { return }
        if let starting { return try await starting.value }
        let task = Task {
            for session in open { session.detach("Codex wurde neu gestartet.") }
            try await server.start(endpoint)
            let list = try await server.call("model/list")
            models = list["data"].array.filter { $0["hidden"].bool != true }.compactMap { m in
                guard let id = m["model"].string else { return nil }
                return ModelChoice(id: id, name: m["displayName"].string ?? id, detail: m["description"].string ?? "",
                                   efforts: m["supportedReasoningEfforts"].array.compactMap { $0["reasoningEffort"].string }, defaultEffort: m["defaultReasoningEffort"].string ?? "medium")
            }
        }
        starting = task
        defer { starting = nil }
        try await task.value
    }

    func modelName(_ session: ChatSession) -> String { models.first { $0.id == session.model }?.name ?? session.model }

    /// What this account may use, in Codex's order. Without the account's list: everything Codex knows.
    var usableModels: [ModelChoice] {
        let allowed = Set(account.models.map(\.slug))
        let known = models.filter { allowed.isEmpty || allowed.contains($0.id) }
        // Without Codex's own data about a model it would lack the tool for editing files, so unknown ones are left out.
        return known.isEmpty ? models : known
    }

    func loadHistory() async {
        do {
            try await ready()
            let answer = try await server.call("thread/list", ["limit": 200, "sortKey": "updated_at"])
            history = answer["data"].array.compactMap { t in
                guard let id = t["id"].string, t["parentThreadId"].string == nil else { return nil }
                let name = t["name"].string ?? "", preview = Attachment.split(t["preview"].string ?? "").0
                return SessionInfo(id: id, title: name.isEmpty ? (preview.isEmpty ? "Ohne Titel" : String(preview.prefix(120))) : name,
                                   project: Projects.name(ofPath: t["cwd"].string ?? ""), updated: Date(timeIntervalSince1970: t["updatedAt"].double ?? 0), model: t["model"].string)
            }
        } catch { problem = error.localizedDescription }
    }

    // MARK: Conversations

    private func session(_ thread: String?) -> ChatSession? { thread.flatMap { id in open.first { $0.threadID == id } } }

    func newSession(in project: Project) -> ChatSession {
        // An untouched new conversation is used again instead of a second one.
        if let empty = open.first(where: { $0.project == project.folder && $0.entries.isEmpty && !$0.running && $0.threadID == nil }) { return empty }
        let session = ChatSession(server: server, project: project.folder, model: settings.model, effort: settings.effort, mode: settings.mode)
        open.append(session)
        return session
    }

    /// The conversation a project opens with: one that waits or runs, else the latest one, else a new one.
    func currentSession(in project: Project) -> ChatSession {
        let mine = open.filter { $0.project == project.folder }
        return mine.first(where: \.waiting) ?? mine.first(where: \.running) ?? mine.last ?? newSession(in: project)
    }

    func session(_ info: SessionInfo) throws -> ChatSession {
        if let session = session(info.id) { return session }
        guard let name = info.project, let project = projects.first(where: { $0.name == name }) else {
            throw ProjectError(message: info.project.map { "Der Projektordner „\($0)“ dieser Sitzung fehlt." } ?? "Zu dieser Sitzung gibt es keinen Projektordner mehr.")
        }
        let session = ChatSession(server: server, project: project.folder, threadID: info.id, title: info.title, model: info.model ?? settings.model, effort: settings.effort, mode: settings.mode)
        open.append(session)
        return session
    }

    /// Loads a saved conversation, also after Codex was restarted.
    func attach(_ session: ChatSession) async {
        guard session.threadID != nil, !session.attached else { return }
        do { try await ready(); try await session.attach() } catch { session.notice(error.localizedDescription, isError: true) }
    }

    func send(_ text: String, files: [URL], to session: ChatSession) async throws {
        try await account.validToken()
        try await ready()
        holdBackground()
        try await session.send(text, files: files)
    }

    func rename(_ id: String, to name: String) async throws {
        try await ready()
        try await server.call("thread/name/set", ["threadId": id, "name": name])
        session(id)?.title = name
        await loadHistory()
    }

    /// For good: Codex removes the conversation's file. The app asks first.
    func delete(_ id: String) async throws {
        try await ready()
        if let session = session(id) { await session.stop(); open.removeAll { $0 === session } }
        try await server.call("thread/delete", ["threadId": id])
        history.removeAll { $0.id == id }
    }

    func forget(project: Project) {
        for session in open where session.project == project.folder { let s = session; Task { await s.stop() } }
        open.removeAll { $0.project == project.folder }
        terminals.removeValue(forKey: project.id)?.stop()
        builders.removeValue(forKey: project.id)?.stop()
        reloadProjects()
    }

    func restart() async {
        for session in open { session.detach("Codex wurde neu gestartet.") }
        await server.stop()
        do { try await ready() } catch { problem = error.localizedDescription }
    }

    private func notification(_ method: String, _ params: JSON) {
        session(params["threadId"].string)?.notification(method, params)
        // While Codex works the screen stays on: a locked iPhone pauses the app after a short while.
        if method == "turn/started" || method == "turn/completed" { UIApplication.shared.isIdleTimerDisabled = open.contains(where: \.running) }
        if method == "turn/completed" {
            if !open.contains(where: \.running) { releaseBackground() }
            reloadProjects()
            // The next message gets a fresh token when OpenAI refused this one.
            if params["turn"]["error"]["codexErrorInfo"].string == "unauthorized" { Task { _ = try? await account.validToken(force: true) } }
        }
    }

    // MARK: Background

    /// iOS lets an app finish for a short while (about 30 seconds) after the user leaves it. Longer work pauses with the app.
    private func holdBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "codex") { [weak self] in
            MainActor.assumeIsolated { self?.releaseBackground() }
        }
    }
    private func releaseBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
}
