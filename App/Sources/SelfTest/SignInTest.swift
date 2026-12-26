#if DEBUG
import Foundation

/// The sign-in flow against tests/mock_oauth.py, which is as strict as OpenAI's documentation. It proves the app's side only:
/// a real ChatGPT account has not been part of any automatic test.
@MainActor
enum SignInTest {
    static func server(_ base: String) -> OAuthServer {
        OAuthServer(authorize: URL(string: base + "/authorize")!, token: URL(string: base + "/token")!,
                    discovery: URL(string: base + "/.well-known/openid-configuration")!, issuer: base)
    }

    static func run(_ base: String, models: ModelEndpoint, check: (String, Bool, String) -> Void) async {
        let server = server(base)
        func fetch(_ path: String) async -> JSON {
            guard let (data, _) = try? await URLSession(configuration: .ephemeral).data(from: URL(string: base + path)!) else { return JSON(nil) }
            return JSON(data: data) ?? JSON(nil)
        }
        func account() -> Account {
            let a = Account(server: server, endpoint: models, keychainPrefix: "selftest")
            // In place of the browser: follows the redirect to the app's loopback address.
            a.openBrowser = { url in Task { _ = try? await URLSession(configuration: .ephemeral).data(from: url) } }
            return a
        }
        for name in ["tokens", "identity", "registration"] { try? Keychain.set(nil, for: "selftest.\(name)") }
        let a = account()

        for mode in ["bad_nonce", "bad_signature", "no_scope"] {
            _ = await fetch("/_set?mode=\(mode)")
            await a.signIn()
            check("sign-in refuses \(mode)", a.status == .signedOut && a.message != nil && a.storedTokens == nil, a.message ?? "")
        }
        _ = await fetch("/_set")
        await a.signIn()
        check("sign-in", a.status == .signedIn && a.identity?.email == "test@example.com", a.message ?? "")
        check("models of the account", a.models.map(\.slug) == ["gpt-5.5", "gpt-6.1-sol"], a.models.map(\.slug).joined(separator: " "))

        let first = a.storedTokens?.refresh
        async let one = try? a.validToken(force: true)
        async let two = try? a.validToken(force: true)
        let both = await [one, two]
        let state = await fetch("/_state")
        check("one shared renewal, newest token stored", both.allSatisfy { $0 != nil } && state["refreshes"].int == 1 && a.storedTokens?.refresh != first && a.storedTokens?.refresh == state["refresh_token"].string, "\(state["refreshes"].int ?? -1)")
        check("sign-in survives a new start", account().status == .signedIn, "")

        await a.signOut()
        let after = await fetch("/_state")
        check("sign-out withdraws the token", a.status == .signedOut && a.storedTokens == nil && after["revoked"].int == 1, a.message ?? "")
        await a.signIn()
        let clients = await fetch("/_state")["authorize"].strings
        check("second sign-in uses the issued client id", a.status == .signedIn && clients.last != OAuthServer.firstClient && clients.first == OAuthServer.firstClient, clients.joined(separator: " "))

        _ = await fetch("/_set?mode=expire")
        _ = try? await a.validToken(force: true)
        check("expired sign-in ends clearly", a.status == .signedOut && a.storedTokens == nil && a.message != nil, a.message ?? "")
        let errors = await fetch("/_state")["errors"].strings
        check("no wrong request", errors == ["refresh_token_expired: expired"], errors.joined(separator: " | "))
        for name in ["tokens", "identity", "registration"] { try? Keychain.set(nil, for: "selftest.\(name)") }
    }
}
#endif
