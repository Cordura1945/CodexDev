import Foundation
import Observation
import SwiftUI

/// The app's own settings. Codex's sit in config.toml in its folder.
@MainActor @Observable
final class Settings {
    static let shared = Settings()

    var model: String { didSet { save("model", model) } }
    var effort: String { didSet { save("effort", effort) } }
    var mode: ApprovalMode { didSet { save("mode", mode.rawValue) } }
    var appearance: String { didSet { save("appearance", appearance) } }
    /// Whether Codex and the terminal may push with the user's GitHub token.
    var commandsMayPush: Bool { didSet { save("commandsMayPush", commandsMayPush); applyGit() } }
    var gitHost: String { didSet { save("gitHost", gitHost) } }
    /// Where new repositories go: an organization, or empty for the user's own account.
    var buildOwner: String { didSet { save("buildOwner", buildOwner) } }
    private(set) var hasGitToken = false

    static let defaultModel = "gpt-6.1-sol"

    private init() {
        let d = UserDefaults.standard
        model = d.string(forKey: "model") ?? Self.defaultModel
        effort = d.string(forKey: "effort") ?? "medium"
        mode = d.string(forKey: "mode").flatMap(ApprovalMode.init) ?? .ask
        appearance = d.string(forKey: "appearance") ?? "system"
        commandsMayPush = d.bool(forKey: "commandsMayPush")
        gitHost = d.string(forKey: "gitHost") ?? "github.com"
        buildOwner = d.string(forKey: "buildOwner") ?? ""
        applyGit()
    }
    private func save(_ key: String, _ value: Any) { UserDefaults.standard.set(value, forKey: key) }

    var colorScheme: ColorScheme? { appearance == "light" ? .light : appearance == "dark" ? .dark : nil }

    private struct GitSignIn: Codable { var host: String; var user: String; var token: String }

    /// The saved token, for the server it was saved for.
    var gitToken: String? { Keychain.value(GitSignIn.self, "git").flatMap { $0.host == gitHost.trimmingCharacters(in: .whitespaces).lowercased() ? $0.token : nil } }

    func setGitToken(_ token: String?) throws {
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = gitHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try Keychain.store(token.flatMap { $0.isEmpty ? nil : GitSignIn(host: host, user: "", token: $0) }, "git")
        applyGit()
    }
    private func applyGit() {
        let saved = Keychain.value(GitSignIn.self, "git")
        hasGitToken = saved != nil
        Git.setCredentials(saved.map { [($0.host, $0.user, $0.token, commandsMayPush)] } ?? [])
    }
}
