import Foundation

struct FileItem: Identifiable, Hashable {
    let url: URL
    let isFolder: Bool
    let size: Int
    let changed: Date?
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

/// Plain file operations in a project.
enum FileStore {
    static func list(_ folder: URL, hidden: Bool) -> [FileItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: hidden ? [] : [.skipsHiddenFiles])) ?? []
        return urls.map { url in
            let v = try? url.resourceValues(forKeys: keys)
            return FileItem(url: url, isFolder: v?.isDirectory ?? false, size: v?.fileSize ?? 0, changed: v?.contentModificationDate)
        }.sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Relative paths of the files in a project, without what is only bulk.
    static func allFiles(_ folder: URL, limit: Int = 5000) -> [String] {
        let skip: Set<String> = ["node_modules", ".git", "build", "DerivedData", "target", ".build"]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return [] }
        let root = folder.resolvingSymlinksInPath().path + "/"
        var out: [String] = []
        for case let url as URL in walk {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if skip.contains(url.lastPathComponent) { walk.skipDescendants() }
                continue
            }
            let path = url.resolvingSymlinksInPath().path
            if path.hasPrefix(root) { out.append(String(path.dropFirst(root.count))) }
            if out.count >= limit { break }
        }
        return out.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func target(_ name: String, in folder: URL) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"), name.utf8.count <= 255 else { throw ProjectError(message: "Dieser Name ist nicht möglich.") }
        let url = folder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ProjectError(message: "„\(name)“ gibt es schon.") }
        return url
    }
    static func createFile(_ name: String, in folder: URL) throws -> URL {
        let url = try target(name, in: folder)
        try Data().write(to: url, options: .withoutOverwriting)
        return url
    }
    static func createFolder(_ name: String, in folder: URL) throws { try FileManager.default.createDirectory(at: target(name, in: folder), withIntermediateDirectories: false) }
    static func rename(_ url: URL, to name: String) throws {
        let folder = url.deletingLastPathComponent()
        // Only upper and lower case differ: the file system sees the same name.
        if name.lowercased() == url.lastPathComponent.lowercased(), name != url.lastPathComponent { return try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(name)) }
        try FileManager.default.moveItem(at: url, to: target(name, in: folder))
    }
    static func duplicate(_ url: URL) throws {
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for n in 1...99 {
            let name = base + (n == 1 ? " Kopie" : " Kopie \(n)") + (ext.isEmpty ? "" : "." + ext)
            if let free = try? target(name, in: url.deletingLastPathComponent()) { return try FileManager.default.copyItem(at: url, to: free) }
        }
        throw ProjectError(message: "Es gibt schon zu viele Kopien.")
    }
    static func delete(_ url: URL) throws { try FileManager.default.removeItem(at: url) }

    static func importFiles(_ sources: [URL], into folder: URL) throws {
        for source in sources {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            var failure: NSError?, copy: Error?
            let to = try target(source.lastPathComponent, in: folder)
            NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &failure) { url in
                do { try FileManager.default.copyItem(at: url, to: to) } catch { copy = error }
            }
            if let error = failure ?? copy { throw error }
        }
    }

    enum Content: Equatable { case text(String), image, other }
    static func read(_ url: URL) -> Content {
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico"].contains(url.pathExtension.lowercased()) { return .image }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= 2_000_000, let data = try? Data(contentsOf: url), !data.prefix(8000).contains(0), let text = String(data: data, encoding: .utf8) else { return .other }
        return .text(text)
    }
}
