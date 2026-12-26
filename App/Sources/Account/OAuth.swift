import CryptoKit
import Foundation
import Security

/// "Sign in with ChatGPT" for open-source apps, as OpenAI documents it:
/// https://developers.openai.com/siwc/token-sharing-open-source
///
/// Nothing here falls back to an API key: without a valid sign-in the app sends no model request.
struct OAuthServer: Equatable {
    var authorize: URL
    var token: URL
    var discovery: URL
    var issuer: String

    static let openAI = OAuthServer(
        authorize: URL(string: "https://auth.openai.com/api/accounts/authorize")!,
        token: URL(string: "https://auth.openai.com/api/accounts/oauth/token")!,
        discovery: URL(string: "https://auth.openai.com/.well-known/openid-configuration")!,
        issuer: "https://auth.openai.com")

    static let resource = "https://api.openai.com/v1"
    static let planScope = "chatgpt.tokens.use.direct"
    static let scope = "openid profile email offline_access resource.invoke \(planScope)"
    /// The public id for an app's first sign-in; OpenAI then issues this installation its own.
    static let firstClient = "dynamic_agent_client"
}

struct OAuthError: LocalizedError, Equatable {
    var code: String
    var message: String
    var errorDescription: String? { message }
    /// The refresh token is used up or withdrawn; only a new sign-in helps.
    var needsSignIn: Bool {
        ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(code)
    }
}

struct TokenSet: Codable, Equatable {
    var access: String
    var refresh: String
    var identity: String
    var expires: Date
    var scope: String
}

struct Identity: Codable, Equatable {
    var subject: String
    var email: String?
    var name: String?
}

/// One sign-in attempt: the values that tie the browser's answer to this request.
struct OAuthAttempt {
    let state = Self.random(), nonce = Self.random(), verifier = Self.random()
    let clientID: String
    let redirect: String

    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        return Data(bytes).base64URL
    }

    func url(_ server: OAuthServer, appName: String, host: String, idTokenHint: String?) -> URL {
        var items = [
            "client_id": clientID, "ext_agent_host_id": host, "response_type": "code", "redirect_uri": redirect,
            "scope": OAuthServer.scope, "resource": OAuthServer.resource, "state": state, "nonce": nonce,
            "code_challenge_method": "S256", "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL,
        ]
        if clientID == OAuthServer.firstClient { items["agent_name_hint"] = appName }
        if let idTokenHint { items["id_token_hint"] = idTokenHint }
        var parts = URLComponents(url: server.authorize, resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = FormBody.encode(items)
        return parts.url!
    }

    /// Checks the browser's answer. Returns the code and the client id to use from now on.
    func accept(_ query: [String: String]) throws -> (code: String, clientID: String) {
        guard let returned = query["state"], returned == state else {
            throw OAuthError(code: "state", message: "Die Antwort gehört nicht zu dieser Anmeldung. Bitte noch einmal versuchen.")
        }
        if let error = query["error"] {
            let denied = error == "access_denied"
            throw OAuthError(code: error, message: denied ? "Die Anmeldung wurde abgelehnt." : query["error_description"] ?? "Anmeldung fehlgeschlagen: \(error)")
        }
        guard let code = query["code"], !code.isEmpty else { throw OAuthError(code: "no_code", message: "Die Anmeldung kam ohne Code zurück.") }
        if clientID == OAuthServer.firstClient {
            guard let issued = query["client_id"], !issued.isEmpty, issued != OAuthServer.firstClient else {
                throw OAuthError(code: "no_client", message: "OpenAI hat für diese App keine Kennung ausgestellt.")
            }
            return (code, issued)
        }
        if let returned = query["client_id"], returned != clientID {
            throw OAuthError(code: "client", message: "Die Antwort gehört zu einer anderen App-Kennung.")
        }
        return (code, clientID)
    }
}

enum FormBody {
    /// Strict percent-encoding: "+" and "&" in values must not change their meaning.
    static func encode(_ items: [String: String]) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return items.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(base64URL text: String) {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
}

/// The requests to the authorization server.
struct OAuthClient {
    let server: OAuthServer
    // No cookies and no cache: this session shares nothing with the browser.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    private func post(_ url: URL, _ form: [String: String]) async throws -> (JSON, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(FormBody.encode(form).utf8)
        let (data, response) = try await Self.session.data(for: request)
        return (JSON(data: data) ?? JSON(nil), (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func error(_ json: JSON, _ status: Int) -> OAuthError {
        // Both forms occur: {"error": "code", "error_description": …} and {"error": {"code": …, "message": …}}.
        let code = json["error"].string ?? json["error"]["code"].string ?? "http_\(status)"
        return OAuthError(code: code, message: json["error_description"].string ?? json["error"]["message"].string ?? "OpenAI hat die Anmeldung nicht angenommen (\(code)).")
    }

    private func tokens(_ json: JSON, previous: TokenSet?) throws -> TokenSet {
        guard let access = json["access_token"].string, let refresh = json["refresh_token"].string ?? previous?.refresh,
              let identity = json["id_token"].string ?? previous?.identity else {
            throw OAuthError(code: "incomplete", message: "Die Antwort von OpenAI ist unvollständig.")
        }
        let scope = json["scope"].string ?? previous?.scope ?? ""
        guard scope.split(separator: " ").contains(Substring(OAuthServer.planScope)) else {
            throw OAuthError(code: "scope", message: "Dieses Konto hat die Nutzung des ChatGPT-Plans durch CodexDEV nicht freigegeben.")
        }
        return TokenSet(access: access, refresh: refresh, identity: identity, expires: Date().addingTimeInterval(json["expires_in"].double ?? 3600), scope: scope)
    }

    func exchange(code: String, clientID: String, attempt: OAuthAttempt) async throws -> (TokenSet, Identity) {
        let (json, status) = try await post(server.token, [
            "grant_type": "authorization_code", "client_id": clientID, "code": code, "code_verifier": attempt.verifier,
            "redirect_uri": attempt.redirect, "resource": OAuthServer.resource,
        ])
        guard status == 200 else { throw Self.error(json, status) }
        let tokens = try tokens(json, previous: nil)
        return (tokens, try await verify(tokens.identity, clientID: clientID, nonce: attempt.nonce))
    }

    func refresh(_ old: TokenSet, clientID: String) async throws -> TokenSet {
        let (json, status) = try await post(server.token, [
            "grant_type": "refresh_token", "client_id": clientID, "refresh_token": old.refresh, "resource": OAuthServer.resource,
        ])
        guard status == 200 else { throw Self.error(json, status) }
        return try tokens(json, previous: old)
    }

    /// True when the server confirmed that the sign-in is withdrawn.
    func revoke(_ tokens: TokenSet, clientID: String) async -> Bool {
        guard let configuration = try? await configuration(), let address = configuration["revocation_endpoint"].string, let url = trusted(address),
              let (_, status) = try? await post(url, ["token": tokens.refresh, "token_type_hint": "refresh_token", "client_id": clientID]) else { return false }
        return status == 200
    }

    // MARK: Identity token

    private func get(_ url: URL) async throws -> JSON {
        let (data, response) = try await Self.session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let json = JSON(data: data) else {
            throw OAuthError(code: "discovery", message: "Die Schlüssel von OpenAI sind gerade nicht abrufbar.")
        }
        return json
    }
    private func configuration() async throws -> JSON {
        let json = try await get(server.discovery)
        guard json["issuer"].string == server.issuer else { throw OAuthError(code: "issuer", message: "Unerwarteter Aussteller der Anmeldung.") }
        return json
    }
    /// Only addresses at the issuer itself.
    private func trusted(_ address: String) -> URL? {
        guard let url = URL(string: address), let home = URL(string: server.issuer), url.scheme == home.scheme, url.host == home.host else { return nil }
        return url
    }

    /// Signature, issuer, audience, expiry and nonce, as OpenID Connect requires.
    func verify(_ token: String, clientID: String, nonce: String) async throws -> Identity {
        let invalid = OAuthError(code: "id_token", message: "Der Identitätsnachweis von OpenAI ist ungültig.")
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let header = Data(base64URL: parts[0]).flatMap(JSON.init(data:)), let claims = Data(base64URL: parts[1]).flatMap(JSON.init(data:)),
              let signature = Data(base64URL: parts[2]) else { throw invalid }
        let configuration = try await configuration()
        guard let address = configuration["jwks_uri"].string, let url = trusted(address) else { throw invalid }
        let keys = try await get(url)["keys"].array
        let algorithm = header["alg"].string
        guard let key = keys.first(where: { $0["kid"].string == header["kid"].string && ($0["use"].string ?? "sig") == "sig" }) else { throw invalid }
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        guard Self.verifies(signed, signature, key, algorithm) else { throw invalid }
        let audience = claims["aud"].string.map { [$0] } ?? claims["aud"].strings
        guard claims["iss"].string == server.issuer, audience.contains(clientID), audience.count == 1 || claims["azp"].string == clientID,
              let expiry = claims["exp"].double, expiry > Date().timeIntervalSince1970 - 60,
              claims["nonce"].string == nonce, let subject = claims["sub"].string, !subject.isEmpty else { throw invalid }
        return Identity(subject: subject, email: claims["email"].string, name: claims["name"].string)
    }

    private static func verifies(_ data: Data, _ signature: Data, _ key: JSON, _ algorithm: String?) -> Bool {
        switch (algorithm, key["kty"].string) {
        case ("RS256", "RSA"):
            guard let n = key["n"].string.flatMap({ Data(base64URL: $0) }), let e = key["e"].string.flatMap({ Data(base64URL: $0) }), n.count >= 256 else { return false }
            let body = der(0x02, integer(n)) + der(0x02, integer(e))
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
            guard let publicKey = SecKeyCreateWithData(der(0x30, body) as CFData, attributes, nil) else { return false }
            return SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, data as CFData, signature as CFData, nil)
        case ("ES256", "EC"):
            guard let x = key["x"].string.flatMap({ Data(base64URL: $0) }), let y = key["y"].string.flatMap({ Data(base64URL: $0) }),
                  let publicKey = try? P256.Signing.PublicKey(rawRepresentation: x + y), let s = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
            return publicKey.isValidSignature(s, for: data)
        default: return false
        }
    }
    private static func integer(_ bytes: Data) -> Data {
        let trimmed = Data(bytes.drop { $0 == 0 })
        return (trimmed.first ?? 0) & 0x80 != 0 ? Data([0]) + trimmed : trimmed
    }
    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        var length = Data()
        if content.count < 128 { length.append(UInt8(content.count)) } else {
            var n = content.count, bytes: [UInt8] = []
            while n > 0 { bytes.insert(UInt8(n & 255), at: 0); n >>= 8 }
            length.append(0x80 | UInt8(bytes.count)); length.append(contentsOf: bytes)
        }
        return Data([tag]) + length + content
    }
}
