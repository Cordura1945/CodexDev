import SwiftUI

@main
struct CodexDEVApp: App {
    #if DEBUG
    private static let bench = Demo.bench() ?? Workbench()
    #else
    private static let bench = Workbench()
    #endif

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let endpoint = SelfTest.endpoint {
                ProgressView("Funktionstest").task { await SelfTest.run(endpoint) }
            } else {
                RootView(bench: Self.bench)
            }
            #else
            RootView(bench: Self.bench)
            #endif
        }
    }
}

#if DEBUG
/// The whole app against the stand-ins in tests/, for the interface tests: `-demo <model url> <sign-in url>`.
/// It has its own keychain entries, so a real sign-in never meets a stand-in.
@MainActor
enum Demo {
    static func bench() -> Workbench? {
        let all = ProcessInfo.processInfo.arguments
        guard let i = all.firstIndex(of: "-demo"), i + 2 < all.count else { return nil }
        let endpoint = ModelEndpoint(baseURL: all[i + 1])
        if all.contains("-fresh") {
            for name in ["tokens", "identity", "registration"] { try? Keychain.set(nil, for: "demo.\(name)") }
            for folder in [Folders.projects, Folders.codexHome, Folders.documents.appendingPathComponent(".gitconfig")] { try? FileManager.default.removeItem(at: folder) }
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        }
        // A stand-in for GitHub: `-github <address>`, with the API under /api.
        if let g = all.firstIndex(of: "-github"), g + 1 < all.count, let web = URL(string: all[g + 1]) {
            GitHub.web = web
            GitHub.api = web.appendingPathComponent("api")
            Settings.shared.gitHost = GitHub.host
            try? Settings.shared.setGitToken("geheim")
        }
        let account = Account(server: SignInTest.server(all[i + 2]), endpoint: endpoint, keychainPrefix: "demo")
        account.openBrowser = { url in Task { _ = try? await URLSession(configuration: .ephemeral).data(from: url) } }
        return Workbench(endpoint: endpoint, account: account)
    }
}
#endif
