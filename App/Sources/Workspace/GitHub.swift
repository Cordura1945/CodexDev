import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GitHubError: LocalizedError { let status: Int, message: String; var errorDescription: String? { message } }

struct Repository: Equatable {
    let owner: String, name: String
    var path: String { "\(owner)/\(name)" }

    /// From a remote address such as https://github.com/owner/name.git
    init?(remote: String, web: URL) {
        guard let url = URL(string: remote), url.host?.lowercased() == web.host, url.port == web.port else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        self.init(owner: parts[0], name: parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1])
    }
    init(owner: String, name: String) { self.owner = owner; self.name = name }

    /// GitHub allows letters, digits, "-", "_" and "."; everything else becomes "-".
    static func name(for project: String) -> String {
        let id = project.map { c in c.isASCII && (c.isLetter || c.isNumber || "-_.".contains(c)) ? String(c) : ["ä": "ae", "ö": "oe", "ü": "ue", "Ä": "Ae", "Ö": "Oe", "Ü": "Ue", "ß": "ss"][String(c)] ?? "-" }.joined()
        let short = id.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return short.isEmpty || short.allSatisfy({ $0 == "." }) ? "app" : String(short.prefix(90))
    }
}

struct BuildRun: Identifiable, Equatable {
    let id: Int, number: Int, status: String, conclusion: String?, created: Date, page: URL?, commit: String
    var active: Bool { status != "completed" }
    var succeeded: Bool { conclusion == "success" }
    init?(_ j: JSON) {
        guard let id = j["id"].int, let status = j["status"].string else { return nil }
        self.id = id; self.status = status
        number = j["run_number"].int ?? 0
        conclusion = j["conclusion"].string
        created = j["created_at"].string.flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        page = j["html_url"].string.flatMap(URL.init)
        commit = j["head_commit"]["message"].string?.split(separator: "\n").first.map(String.init) ?? ""
    }
}

struct BuildJob: Identifiable, Equatable {
    struct Step: Equatable { let name: String, status: String, conclusion: String? }
    let id: Int, name: String, status: String, conclusion: String?, steps: [Step]
    init?(_ j: JSON) {
        guard let id = j["id"].int else { return nil }
        self.id = id
        name = j["name"].string ?? ""
        status = j["status"].string ?? ""
        conclusion = j["conclusion"].string
        steps = j["steps"].array.map { Step(name: $0["name"].string ?? "", status: $0["status"].string ?? "", conclusion: $0["conclusion"].string) }
    }
    /// What a person wants to know about a job: the step it is at, or the one that broke.
    var now: String {
        if status == "queued" || status == "waiting" || status == "pending" { return "Wartet auf einen freien Rechner" }
        if let broken = steps.first(where: { $0.conclusion == "failure" }) { return "Fehler bei „\(broken.name)“" }
        if status == "completed" { return conclusion == "success" ? "Fertig" : conclusion == "cancelled" ? "Abgebrochen" : "Fehlgeschlagen" }
        return steps.first(where: { $0.status == "in_progress" })?.name ?? "Läuft"
    }
    var progress: Double { steps.isEmpty ? 0 : Double(steps.filter { $0.status == "completed" }.count) / Double(steps.count) }
}

struct BuildFile: Identifiable, Equatable { let id: Int, name: String, size: Int, expired: Bool }

/// GitHub's REST API, as far as building needs it. The token goes to GitHub's own server only.
struct GitHub {
    // The interface test points both at a stand-in on this device.
    nonisolated(unsafe) static var web = URL(string: "https://github.com")!
    nonisolated(unsafe) static var api = URL(string: "https://api.github.com")!
    static var host: String { web.port.map { "\(web.host ?? ""):\($0)" } ?? web.host ?? "" }

    let token: String
    private static let guardian = RedirectGuard()
    private static let session = URLSession(configuration: .ephemeral, delegate: guardian, delegateQueue: nil)

    private func request(_ path: String, _ method: String = "GET", _ body: [String: Any]? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: Self.api.absoluteString + path)!, timeoutInterval: 60)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.setValue("CodexDEV", forHTTPHeaderField: "User-Agent")
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
    private static func check(_ response: URLResponse, _ body: @autoclosure () -> Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(status) else { return }
        throw GitHubError(status: status, message: explain(status, JSON(data: body()) ?? JSON(nil)))
    }
    static func explain(_ status: Int, _ body: JSON) -> String {
        let said = ([body["message"].string] + body["errors"].array.map { $0["message"].string }).compactMap { $0 }.joined(separator: " ")
        switch status {
        case 401: return "GitHub nimmt das Token nicht an. Es ist abgelaufen oder falsch. Trage in den Einstellungen ein neues ein."
        case 403, 404: return "GitHub verweigert den Zugriff. Dem Token fehlt vermutlich ein Recht oder dieses Repository. Welche Rechte nötig sind, steht in den Einstellungen unter „Git: Zugang“.\n\nGitHub sagt: \(said)"
        case 422 where said.contains("already exists"): return "Ein Repository mit diesem Namen gibt es dort schon."
        case 429: return "GitHub bittet um eine Pause. Versuche es in ein paar Minuten noch einmal."
        default: return "GitHub meldet einen Fehler (\(status)). \(said)"
        }
    }
    @discardableResult
    private func call(_ path: String, _ method: String = "GET", _ body: [String: Any]? = nil) async throws -> JSON {
        let (data, response) = try await Self.session.data(for: request(path, method, body))
        try Self.check(response, data)
        return JSON(data: data) ?? JSON(nil)
    }

    /// Creates an empty repository in `owner`, or in the token's own account when that is empty.
    func create(_ name: String, owner: String, isPrivate: Bool) async throws -> Repository {
        var path = "/user/repos"
        if !owner.isEmpty, try await call("/user")["login"].string?.lowercased() != owner.lowercased() { path = "/orgs/\(owner)/repos" }
        let made = try await call(path, "POST", ["name": name, "private": isPrivate])
        guard let login = made["owner"]["login"].string, let real = made["name"].string else { throw GitHubError(status: 0, message: "Unerwartete Antwort von GitHub.") }
        return Repository(owner: login, name: real)
    }
    func runs(_ repo: Repository, _ workflow: String) async throws -> [BuildRun] {
        try await call("/repos/\(repo.path)/actions/workflows/\(workflow)/runs?per_page=10")["workflow_runs"].array.compactMap(BuildRun.init)
    }
    func start(_ repo: Repository, _ workflow: String, branch: String) async throws {
        try await call("/repos/\(repo.path)/actions/workflows/\(workflow)/dispatches", "POST", ["ref": branch])
    }
    func cancel(_ repo: Repository, _ run: Int) async throws { try await call("/repos/\(repo.path)/actions/runs/\(run)/cancel", "POST") }
    func jobs(_ repo: Repository, _ run: Int) async throws -> [BuildJob] {
        try await call("/repos/\(repo.path)/actions/runs/\(run)/jobs?per_page=50")["jobs"].array.compactMap(BuildJob.init)
    }
    func files(_ repo: Repository, _ run: Int) async throws -> [BuildFile] {
        try await call("/repos/\(repo.path)/actions/runs/\(run)/artifacts?per_page=50")["artifacts"].array.compactMap { a in
            a["id"].int.map { BuildFile(id: $0, name: a["name"].string ?? "", size: a["size_in_bytes"].int ?? 0, expired: a["expired"].bool ?? false) }
        }
    }
    func log(_ repo: Repository, job: Int) async throws -> String {
        let (data, response) = try await Self.session.data(for: request("/repos/\(repo.path)/actions/jobs/\(job)/logs"))
        try Self.check(response, data)
        return String(decoding: data, as: UTF8.self)
    }
    #if !canImport(FoundationNetworking)
    /// The artifact's zip archive, as a file the caller removes.
    func download(_ repo: Repository, _ file: BuildFile) async throws -> URL {
        let (url, response) = try await Self.session.download(for: request("/repos/\(repo.path)/actions/artifacts/\(file.id)/zip"))
        try Self.check(response, (try? Data(contentsOf: url)) ?? Data())
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        try FileManager.default.moveItem(at: url, to: kept)
        return kept
    }
    #endif
}

/// GitHub sends logs and archives from a storage server. The token must not travel there.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = newRequest
        let old = task.originalRequest?.url
        guard next.url?.scheme == "https" || next.url?.scheme == old?.scheme else { return completionHandler(nil) }
        if next.url?.host != old?.host || next.url?.port != old?.port { next.setValue(nil, forHTTPHeaderField: "Authorization") }
        completionHandler(next)
    }
}

/// A build log made short enough for a message.
enum BuildLog {
    static func clean(_ log: String) -> String {
        log.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var s = String(line)
            if let r = s.range(of: #"^\uFEFF?\d{4}-\d\d-\d\dT[\d:.]+Z ?"#, options: .regularExpression) { s.removeSubrange(r) }
            return s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }
    /// The lines around errors, or the end when none are marked.
    static func excerpt(_ clean: String, limit: Int = 5000) -> String {
        // After the failed step only GitHub's own tidying follows.
        let work = clean.range(of: "##[error]Process completed with exit code").map { String(clean[..<$0.lowerBound]) } ?? clean
        let lines = work.components(separatedBy: "\n").filter { !$0.hasPrefix("##[group]") && !$0.hasPrefix("##[endgroup]") }
        // GitHub's own last word ("Process completed with exit code 1") explains nothing.
        let marks = lines.indices.filter {
            lines[$0].range(of: #"(^|\s|\[)(error|fatal|FAILED|FAILURE)\b|(^|\s)e: |error [A-Z]+\d+|^\* What went wrong"#, options: .regularExpression) != nil && !lines[$0].contains("Process completed with exit code")
        }
        var keep = Set<Int>()
        for i in marks.prefix(40) { for j in max(0, i - 1)...min(lines.count - 1, i + (lines[i].hasPrefix("* What went wrong") ? 14 : 3)) { keep.insert(j) } }
        var seen = Set<String>()
        let chosen = marks.isEmpty ? Array(lines.suffix(60)) : keep.sorted().map { lines[$0] }.filter { $0.trimmingCharacters(in: .whitespaces).isEmpty || seen.insert($0).inserted }
        let text = chosen.map { String($0.prefix(400)) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return marks.isEmpty ? String(text.suffix(limit)) : String(text.prefix(limit))
    }
}
