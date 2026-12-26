import Foundation
import Observation

/// Builds one project on GitHub: saves and sends the current state, starts the workflow, follows it and fetches the result.
/// It lives as long as the project is open in the app, not just its view.
@MainActor @Observable
final class Builder {
    let project: Project
    private let settings = Settings.shared
    private(set) var workflows: [String] = []
    private(set) var repository: Repository?
    /// The remote address, also when it is not one of GitHub.
    private(set) var remote: String?
    private(set) var branch = ""
    private(set) var changed = 0
    private(set) var canUseTemplate = false
    private(set) var runs: [BuildRun] = []
    private(set) var jobs: [BuildJob] = []
    private(set) var files: [BuildFile] = []
    private(set) var results: [URL] = []
    /// What the app itself is doing right now, in words.
    private(set) var busy: String?
    private(set) var loaded = false
    var workflow = ""
    var problem: String?
    @ObservationIgnored private var following: Task<Void, Never>?

    init(project: Project) { self.project = project }

    var latest: BuildRun? { runs.first }
    var resultsFolder: URL { project.folder.appendingPathComponent("Ergebnisse", isDirectory: true) }
    var hasAccess: Bool { settings.hasGitToken && settings.gitHost.lowercased() == GitHub.host.lowercased() }
    private func github() throws -> GitHub {
        guard hasAccess, let token = settings.gitToken else { throw ProjectError(message: "Trage zuerst in den Einstellungen unter „Git: Zugang“ ein Token für \(GitHub.host) ein.") }
        return GitHub(token: token)
    }

    /// Looks at the project on this device.
    func look() async {
        workflows = Templates.workflows(project.folder)
        if !workflows.contains(workflow) { workflow = workflows.first ?? "" }
        canUseTemplate = Templates.fits(project.folder)
        results = FileStore.list(resultsFolder, hidden: false).filter { !$0.isFolder && $0.name != Self.logName }.map { resultsFolder.appendingPathComponent($0.name) }
        if project.isRepository, let status = try? await Git.call(project.folder, "status") {
            remote = status["remote"].string
            repository = remote.flatMap { Repository(remote: $0, web: GitHub.web) }
            branch = status["branch"].string ?? ""
            changed = status["files"].array.count
        } else { remote = nil; repository = nil; branch = ""; changed = 0 }
        loaded = true
    }

    func refresh() async {
        await look()
        guard hasAccess, repository != nil, !workflow.isEmpty else { return }
        do { try await update() } catch let e as GitHubError where e.status == 404 { runs = [] } catch { problem = error.localizedDescription }
        follow()
    }

    func use(_ kind: AppKind) {
        work("Legt die Vorlage an") {
            guard let source = Bundle.main.resourceURL?.appendingPathComponent("Templates") else { return }
            if !self.project.isRepository { _ = try await Git.call(self.project.folder, "init") }
            try Templates.write(kind, to: self.project.folder, from: source)
        }
    }

    func createRepository(_ name: String, owner: String, isPrivate: Bool) {
        work("Legt das Repository an") {
            if !self.project.isRepository { _ = try await Git.call(self.project.folder, "init") }
            let made = try await self.github().create(name.trimmingCharacters(in: .whitespaces), owner: owner.trimmingCharacters(in: .whitespaces), isPrivate: isPrivate)
            _ = try await Git.call(self.project.folder, "remote", ["url": GitHub.web.absoluteString + "/\(made.path).git"])
        }
    }

    func build() {
        work("Bereitet vor") {
            let github = try self.github()
            guard let repo = self.repository, !self.workflow.isEmpty else { return }
            try self.ignoreResults()
            let state = try await Git.call(self.project.folder, "status")
            guard state["merging"].bool != true else { throw ProjectError(message: "Im Git-Bereich ist noch eine Zusammenführung offen.") }
            guard let branch = state["branch"].string, state["detached"].bool != true else { throw ProjectError(message: "Wechsle zuerst im Git-Bereich auf einen Branch.") }
            if !state["files"].array.isEmpty {
                self.busy = "Hält den Stand fest"
                _ = try await Git.call(self.project.folder, "stage")
                _ = try await Git.call(self.project.folder, "commit", ["message": "Stand für den Build"])
            }
            self.busy = "Sendet an GitHub"
            _ = try await Git.call(self.project.folder, "push")
            self.busy = "Startet den Build"
            let before = Set(((try? await github.runs(repo, self.workflow)) ?? []).map(\.id))
            // GitHub needs a moment before it knows a workflow that was only just sent.
            for attempt in 0... {
                do { try await github.start(repo, self.workflow, branch: branch); break } catch let e as GitHubError where [404, 422].contains(e.status) && attempt < 5 { try await Task.sleep(for: .seconds(3)) }
            }
            self.jobs = []; self.files = []
            for _ in 0..<20 {
                try await Task.sleep(for: .seconds(2))
                self.runs = try await github.runs(repo, self.workflow)
                if self.runs.contains(where: { !before.contains($0.id) }) { break }
            }
            try await self.update()
        }
    }

    func cancel() {
        guard let run = latest, run.active, let repo = repository else { return }
        work("Bricht ab") { try await self.github().cancel(repo, run.id); try await Task.sleep(for: .seconds(2)) }
    }

    /// Puts the files of a build into the project's folder "Ergebnisse".
    func fetch(_ file: BuildFile) {
        guard let repo = repository else { return }
        work("Lädt \(file.name)") {
            let archive = try await self.github().download(repo, file)
            defer { try? FileManager.default.removeItem(at: archive) }
            try self.ignoreResults()
            let folder = self.resultsFolder
            try await Task.detached { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); try Zip.unpack(archive, into: folder) }.value
        }
    }

    static let logName = "Build-Protokoll.txt"
    /// The message that asks Codex to repair the last failed build. The whole log is saved next to the results.
    func repairRequest() async throws -> String {
        guard let repo = repository, let run = latest else { throw ProjectError(message: "Es gibt keinen Build.") }
        busy = "Holt das Protokoll"
        defer { busy = nil }
        let github = try github()
        var whole = ""
        for job in try await github.jobs(repo, run.id) where job.conclusion == "failure" { whole += "== \(job.name) ==\n" + BuildLog.clean(try await github.log(repo, job: job.id)) + "\n" }
        guard !whole.isEmpty else { throw ProjectError(message: "GitHub hat zu diesem Build kein Protokoll.") }
        try ignoreResults()
        try FileManager.default.createDirectory(at: resultsFolder, withIntermediateDirectories: true)
        try whole.write(to: resultsFolder.appendingPathComponent(Self.logName), atomically: true, encoding: .utf8)
        // The log can contain text of others, for example of packages: it is marked as output, not as a wish of the user.
        return "Der Build auf GitHub ist fehlgeschlagen (\(workflow), Nr. \(run.number)). Finde die Ursache und behebe sie im Projekt. Ich starte den Build danach selbst neu.\n\nAuszug aus dem Protokoll, vollständig in `Ergebnisse/\(Self.logName)`:\n\n```text\n\(BuildLog.excerpt(whole).replacingOccurrences(of: "```", with: "'''"))\n```"
    }

    func stop() { following?.cancel() }

    // MARK: Inside

    private func work(_ what: String, _ job: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = what
        Task {
            do { try await job() } catch is CancellationError {} catch { problem = error.localizedDescription }
            busy = nil
            await look()
            if latest?.active == true { try? await update() }
            follow()
        }
    }
    private func update() async throws {
        guard let repo = repository, !workflow.isEmpty else { return }
        let github = try github()
        runs = try await github.runs(repo, workflow)
        guard let run = latest else { jobs = []; files = []; return }
        jobs = try await github.jobs(repo, run.id)
        files = run.active ? [] : try await github.files(repo, run.id).filter { !$0.expired }
    }
    /// Asks every few seconds while a build runs. Slower than GitHub's limit of 5000 questions an hour by far.
    private func follow() {
        following?.cancel()
        guard latest?.active == true else { return }
        following = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, let self else { return }
                try? await self.update()
                if self.latest?.active != true { return }
            }
        }
    }
    /// Results stay out of commits, without a change to the project's own .gitignore.
    private func ignoreResults() throws {
        let file = project.folder.appendingPathComponent(".git/info/exclude")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard !text.contains("/Ergebnisse/") else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + "/Ergebnisse/\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
