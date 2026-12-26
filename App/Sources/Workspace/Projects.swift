import Foundation

struct ProjectError: LocalizedError { let message: String; var errorDescription: String? { message } }

struct Project: Identifiable, Hashable {
    let folder: URL
    init(folder: URL, changed: Date? = nil) {
        // One spelling, so that two references to a project are equal.
        self.folder = URL(fileURLWithPath: Projects.plain(folder.path), isDirectory: true)
        self.changed = changed
    }
    var name: String { folder.lastPathComponent }
    var id: String { folder.path }
    var changed: Date?
    var isRepository: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) }
    var agentsFile: URL { folder.appendingPathComponent("AGENTS.md") }
}

/// The folders in Documents/Projekte. Plain folders: the Files app sees and changes the same ones.
enum Projects {
    static func all() -> [Project] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(at: Folders.projects, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        return found.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isDirectory == true else { return nil }
            return Project(folder: url.standardizedFileURL.resolvingSymlinksInPath(), changed: v.contentModificationDate)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A free folder for this name. Nothing is created.
    static func folder(_ name: String) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.hasPrefix("."), name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:\0\n")) == nil else {
            throw ProjectError(message: "Dieser Name ist als Ordnername nicht möglich.")
        }
        let url = Folders.projects.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ProjectError(message: "„\(name)“ gibt es schon.") }
        return url
    }

    static func create(_ name: String, git: Bool) async throws -> Project {
        let url = try folder(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if git { _ = try await Git.call(url, "init") }
        return Project(folder: url)
    }

    static func clone(_ address: String, name: String) async throws -> Project {
        var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // "name/projekt" means GitHub.
        if address.range(of: "^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$", options: .regularExpression) != nil { address = "https://github.com/" + address }
        let last = address.split(separator: "/").last.map(String.init) ?? ""
        let url = try folder(name.isEmpty ? last.replacingOccurrences(of: ".git", with: "") : name)
        do { _ = try await Git.call(url, "clone", ["url": address]) } catch {
            // Only what this attempt itself created: the folder did not exist before.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return Project(folder: url)
    }

    /// Copies a folder the user picked in the Files app.
    static func importFolder(_ source: URL) async throws -> Project {
        let target = try folder(source.lastPathComponent)
        try await Task.detached {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            var failure: NSError?
            var copy: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &failure) { url in
                do { try FileManager.default.copyItem(at: url, to: target) } catch { copy = error }
            }
            if let error = failure ?? copy { throw error }
        }.value
        return Project(folder: target)
    }

    static func rename(_ project: Project, to name: String) throws -> Project {
        let url = try folder(name)
        try FileManager.default.moveItem(at: project.folder, to: url)
        return Project(folder: url)
    }

    static func delete(_ project: Project) throws { try FileManager.default.removeItem(at: project.folder) }

    /// The project a saved session belongs to. iOS gives the app a new container path now and then, so only
    /// the part after "Projekte" counts.
    static func name(ofPath path: String) -> String? {
        guard let range = path.range(of: "/Documents/Projekte/", options: .backwards) else { return nil }
        return path[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    /// iOS knows its folders under two names: /private/var/… is /var/….
    static func plain(_ path: String) -> String { path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path }
    /// A path as shown: relative inside the project, and otherwise recognisably outside.
    static func shown(_ path: String, in project: URL) -> String {
        let path = plain(path)
        let root = project.path + "/"
        if path.hasPrefix(root) { return String(path.dropFirst(root.count)) }
        if path == project.path { return "." }
        if path.hasPrefix(Folders.documents.path + "/") { return "↗ " + path.dropFirst(Folders.documents.path.count + 1) }
        return path
    }
    static func isInside(_ path: String, _ project: URL) -> Bool {
        let clean = plain(URL(fileURLWithPath: path, relativeTo: project).standardizedFileURL.path)
        return clean == project.path || clean.hasPrefix(project.path + "/")
    }
}
