import Foundation
import GitCore

struct GitError: LocalizedError { let message: String; var errorDescription: String? { message } }

/// Calls into GitCore, off the main thread.
enum Git {
    static func call(_ folder: URL, _ op: String, _ arguments: [String: Any] = [:]) async throws -> JSON {
        var request = arguments
        request["op"] = op
        let text = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        return try await Task.detached(priority: .userInitiated) {
            let raw = codexdev_git_call(folder.path, text)
            defer { codexdev_git_free(raw) }
            let answer = JSON(data: Data(String(cString: raw).utf8)) ?? JSON(nil)
            if let error = answer["error"].string { throw GitError(message: error) }
            return answer["ok"]
        }.value
    }

    /// Sign-ins for https remotes, in memory only. `commands`: whether Codex's and the terminal's `git push` may use them too.
    static func setCredentials(_ all: [(host: String, user: String, token: String, commands: Bool)]) {
        let list = all.map { ["host": $0.host, "user": $0.user, "token": $0.token, "commands": $0.commands] as [String: Any] }
        if let data = try? JSONSerialization.data(withJSONObject: list) { codexdev_git_set_credentials(String(decoding: data, as: UTF8.self)) }
    }
}
