import AuthenticationServices
import Foundation
import Observation
import UIKit

struct PlanModel: Codable, Equatable, Identifiable, Hashable {
    var slug: String
    var name: String
    var id: String { slug }
}

/// The user's ChatGPT sign-in: tokens in the keychain, renewed before they run out, handed to Codex in memory only.
@MainActor @Observable
final class Account: NSObject {
    enum Status: Equatable { case signedOut, signingIn, signedIn }
    private(set) var status = Status.signedOut
    private(set) var identity: Identity?
    private(set) var models: [PlanModel] = []
    var message: String?

    /// Kept over sign-outs: OpenAI knows this installation by them.
    private struct Registration: Codable { var host: String; var clientID: String? }

    static let appName = AppServer.clientName
    @ObservationIgnored private let client: OAuthClient
    @ObservationIgnored private let endpoint: ModelEndpoint
    @ObservationIgnored private let prefix: String
    @ObservationIgnored private var tokens: TokenSet?
    @ObservationIgnored private var renewal: Task<TokenSet, Error>?
    @ObservationIgnored private var browser: ASWebAuthenticationSession?
    @ObservationIgnored private let loopback = LoopbackServer()
    @ObservationIgnored private var answer: CheckedContinuation<[String: String], Error>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Tests drive the sign-in without a browser.
    @ObservationIgnored var openBrowser: ((URL) -> Void)?

    init(server: OAuthServer = .openAI, endpoint: ModelEndpoint = .chatGPT, keychainPrefix: String = "chatgpt") {
        client = OAuthClient(server: server)
        self.endpoint = endpoint
        prefix = keychainPrefix
        super.init()
        if let saved = Keychain.value(TokenSet.self, key("tokens")), let who = Keychain.value(Identity.self, key("identity")) {
            tokens = saved
            identity = who
            status = .signedIn
            models = (UserDefaults.standard.data(forKey: key("models"))).flatMap { try? JSONDecoder().decode([PlanModel].self, from: $0) } ?? []
            hand(saved)
        }
    }

    private func key(_ name: String) -> String { "\(prefix).\(name)" }

    private func registration() throws -> Registration {
        if let saved = Keychain.value(Registration.self, key("registration")) { return saved }
        // Saved before the first sign-in, so that a second attempt is the same installation.
        let new = Registration(host: "urn:uuid:" + UUID().uuidString.lowercased(), clientID: nil)
        try Keychain.store(new, key("registration"))
        return new
    }

    // MARK: Sign in

    func signIn() async {
        guard status != .signingIn else { return }
        let before = status
        status = .signingIn
        message = nil
        do {
            var registration = try registration()
            let port = try await loopback.start { [weak self] query in self?.finish(.success(query)) }
            let attempt = OAuthAttempt(clientID: registration.clientID ?? OAuthServer.firstClient, redirect: "http://127.0.0.1:\(port)/auth/callback")
            let url = attempt.url(client.server, appName: Self.appName, host: registration.host, idTokenHint: registration.clientID == nil ? nil : tokens?.identity)
            let query = try await withCheckedThrowingContinuation { continuation in
                answer = continuation
                present(url)
            }
            closeBrowser()
            let (code, clientID) = try attempt.accept(query)
            let (new, who) = try await client.exchange(code: code, clientID: clientID, attempt: attempt)
            registration.clientID = clientID
            try Keychain.store(registration, key("registration"))
            try Keychain.store(who, key("identity"))
            try save(new)
            identity = who
            status = .signedIn
            await loadModels()
        } catch {
            closeBrowser()
            status = before
            if !(error is CancellationError) { message = error.localizedDescription }
        }
    }

    func cancelSignIn() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<[String: String], Error>) {
        answer?.resume(with: result)
        answer = nil
    }

    private func present(_ url: URL) {
        if let openBrowser { return openBrowser(url) }
        // The system's own sign-in sheet: the app sees neither the password nor cookies. The answer comes to the
        // loopback address, so the callback scheme here is never used.
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "codexdev-unused") { [weak self] _, error in
            guard error != nil else { return }
            DispatchQueue.main.async { self?.finish(.failure(CancellationError())) }
        }
        session.presentationContextProvider = self
        browser = session
        if !session.start() { finish(.failure(OAuthError(code: "browser", message: "Die Anmeldeseite lässt sich nicht öffnen."))) }
    }

    private func closeBrowser() {
        browser?.cancel()
        browser = nil
        loopback.stop()
    }

    func becameActive() {
        Task {
            if status == .signingIn { await loopback.resume() }
            if status == .signedIn { _ = try? await validToken() }
        }
    }

    // MARK: Tokens

    private func hand(_ new: TokenSet?) {
        AppServer.setToken(new?.access)
        timer?.cancel()
        guard let new else { return }
        timer = Task { [weak self] in
            let wait = max(30, new.expires.timeIntervalSinceNow - 300)
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            _ = try? await self?.validToken()
        }
    }

    private func save(_ new: TokenSet) throws {
        // First to the keychain: a refresh token works once, and losing the newest one means signing in again.
        try Keychain.store(new, key("tokens"))
        tokens = new
        hand(new)
    }

    /// A token that lasts at least a few more minutes. All callers share one renewal.
    @discardableResult
    func validToken(force: Bool = false) async throws -> String {
        guard let current = tokens else { throw OAuthError(code: "signed_out", message: "Bitte melde dich mit ChatGPT an.") }
        if !force, current.expires.timeIntervalSinceNow > 300 { return current.access }
        if let renewal { return try await renewal.value.access }
        guard let clientID = Keychain.value(Registration.self, key("registration"))?.clientID else {
            throw OAuthError(code: "signed_out", message: "Bitte melde dich mit ChatGPT an.")
        }
        let task = Task { () throws -> TokenSet in
            let background = UIApplication.shared.beginBackgroundTask(withName: "token")
            defer { UIApplication.shared.endBackgroundTask(background) }
            let new = try await client.refresh(current, clientID: clientID)
            try save(new)
            return new
        }
        renewal = task
        defer { renewal = nil }
        do { return try await task.value.access } catch let error as OAuthError where error.needsSignIn {
            forget()
            message = "Deine Anmeldung ist abgelaufen. Bitte melde dich erneut mit ChatGPT an."
            throw error
        } catch {
            // Offline or a server fault: what is left of the token stays usable.
            if current.expires > Date() { return current.access }
            throw error
        }
    }

    private func forget() {
        try? Keychain.set(nil, for: key("tokens"))
        try? Keychain.set(nil, for: key("identity"))
        UserDefaults.standard.removeObject(forKey: key("models"))
        tokens = nil
        identity = nil
        models = []
        status = .signedOut
        hand(nil)
    }

    func signOut() async {
        guard let old = tokens, let clientID = Keychain.value(Registration.self, key("registration"))?.clientID else { return forget() }
        renewal?.cancel()
        forget()
        if await !client.revoke(old, clientID: clientID) {
            message = "Du bist auf diesem iPhone abgemeldet. OpenAI hat den Widerruf aber nicht bestätigt. Du kannst CodexDEV in den ChatGPT-Einstellungen unter „Verbundene Apps“ entfernen."
        }
    }

    // MARK: Models

    func loadModels() async {
        guard let token = try? await validToken(), let url = URL(string: endpoint.baseURL + "/models") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, let json = JSON(data: data) else { return }
        let found = json["models"].array.filter { $0["visibility"].string == "list" }
            .compactMap { m in m["slug"].string.map { PlanModel(slug: $0, name: m["display_name"].string ?? $0) } }
        guard !found.isEmpty else { return }
        models = found
        UserDefaults.standard.set(try? JSONEncoder().encode(found), forKey: key("models"))
    }

    /// Test only: what is stored right now.
    var storedTokens: TokenSet? { Keychain.value(TokenSet.self, key("tokens")) }
}

extension Account: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.first { $0.activationState == .foregroundActive }?.keyWindow ?? scenes.first?.keyWindow ?? ASPresentationAnchor()
        }
    }
}
