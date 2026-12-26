import Foundation

/// Where things live. Documents is visible in the Files app; everything of Codex itself is not.
enum Folders {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
    static let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
    static let projects = documents.appendingPathComponent("Projekte", isDirectory: true)
    /// Must be named Library/codex: Codex finds its sessions again by that name when iOS gives the app a new container path.
    static let codexHome = library.appendingPathComponent("codex", isDirectory: true)
    static let log = library.appendingPathComponent("Logs/codex.log")
    static let attachments = library.appendingPathComponent("Attachments", isDirectory: true)

    static func prepare() throws {
        for folder in [projects, codexHome, log.deletingLastPathComponent(), attachments] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // The log starts again when it gets long.
        if let size = try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int, size > 2_000_000 {
            try? FileManager.default.removeItem(at: log)
        }
    }

    /// The environment of Codex and of every command. No credentials belong here.
    static var environment: [String: String] {
        let app = Bundle.main.resourcePath ?? ""
        return [
            "HOME": documents.path, "CODEX_HOME": codexHome.path, "TMPDIR": NSTemporaryDirectory(),
            "PATH": "\(app)/bin:\(documents.path)/bin", "APPDIR": app, "SHELL": "/bin/sh", "USER": "mobile", "LOGNAME": "mobile",
            "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "TERM": "dumb", "NO_COLOR": "1", "PAGER": "cat", "GIT_PAGER": "cat",
            "SSL_CERT_FILE": "\(app)/cacert.pem",
        ]
    }
}
