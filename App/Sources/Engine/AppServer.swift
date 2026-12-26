import CodexCore
import Foundation
import GitCore
import Observation

/// Where model requests go. The app itself only ever uses `.chatGPT`; the function test points at a stand-in.
struct ModelEndpoint: Equatable {
    var baseURL: String
    static let chatGPT = ModelEndpoint(baseURL: "https://api.openai.com/v1")
}

struct ServerError: LocalizedError {
    let message: String
    var code: Int?
    var errorDescription: String? { message }
}

/// The real Codex app-server, running in this process, and the app's connection to it.
///
/// Protocol: https://github.com/openai/codex/blob/rust-v0.160.0/codex-rs/app-server/README.md
/// One JSON message per line, over a socket that stands in for the server's stdin and stdout.
@MainActor @Observable
final class AppServer {
    enum State: Equatable { case stopped, starting, ready, failed(String) }
    private(set) var state = State.stopped
    private(set) var version = ""

    @ObservationIgnored var onNotification: (String, JSON) -> Void = { _, _ in }
    /// The server asks something, such as an approval, and waits for `respond`.
    @ObservationIgnored var onRequest: (_ id: Any, _ method: String, _ params: JSON) -> Void = { _, _, _ in }

    /// Also the name in the sign-in with ChatGPT: OpenAI asks for the same one in both places.
    static let clientName = "CodexDEV"
    @ObservationIgnored private var descriptor: Int32 = -1
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastID = 0
    @ObservationIgnored private var waiting: [Int: CheckedContinuation<JSON, Error>] = [:]
    @ObservationIgnored private let writer = DispatchQueue(label: "codex.write")
    @ObservationIgnored private var ending: CheckedContinuation<Void, Never>?
    @ObservationIgnored private static var shellPrepared = false

    static func setToken(_ token: String?) { codexdev_set_access_token(token) }

    static func prepareShell() {
        guard !shellPrepared, let list = Bundle.main.path(forResource: "commandDictionary", ofType: "plist") else { return }
        shellPrepared = true
        codexdev_prepare_shell(list)
        codexdev_git_prepare(Folders.documents.path)
    }

    /// Codex's own documented settings for signing in with a ChatGPT plan; the token itself is never among them.
    private static func overrides(_ endpoint: ModelEndpoint) -> [String] {
        let provider = "model_providers.openai_chatgpt_plan"
        return [
            "model_provider=\"openai_chatgpt_plan\"",
            "\(provider).name=\"OpenAI (ChatGPT-Plan)\"",
            "\(provider).base_url=\"\(endpoint.baseURL)\"",
            "\(provider).env_key=\"ACCESS_TOKEN\"",
            "\(provider).wire_api=\"responses\"",
            "\(provider).requires_openai_auth=false",
            "\(provider).supports_websockets=false",
            "check_for_update_on_startup=false",
        ]
    }

    func start(_ endpoint: ModelEndpoint = .chatGPT) async throws {
        guard state != .ready, state != .starting else { return }
        state = .starting
        do {
            try Folders.prepare()
            Self.prepareShell()
            generation += 1
            let mine = generation
            var fd: Int32 = -1
            let environment = Folders.environment.map { "\($0)=\($1)" }
            let status = withCStrings(environment) { environment in
                withCStrings(Self.overrides(endpoint)) { overrides in
                    codexdev_start(environment, overrides, Folders.log.path, &fd) { status in
                        Task { @MainActor [weak self] in self?.ended(mine, status) }
                    }
                }
            }
            guard status == 0 else { throw ServerError(message: "Codex lässt sich nicht starten: \(String(cString: strerror(status)))") }
            descriptor = fd
            read(from: fd, generation: mine)
            let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            let hello = try await call("initialize", [
                "clientInfo": ["name": Self.clientName, "title": "CodexDEV", "version": app],
                "capabilities": ["experimentalApi": true],
            ], timeout: 60)
            version = hello["userAgent"].string.flatMap { $0.split(separator: "/").dropFirst().first?.split(separator: " ").first.map(String.init) } ?? ""
            send(["method": "initialized"])
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
            closeConnection()
            throw error
        }
    }

    /// Ends the server and waits until it is gone, so that a new one can start.
    func stop() async {
        guard descriptor >= 0 else { state = .stopped; return }
        await withCheckedContinuation { done in
            ending = done
            closeConnection()
        }
        state = .stopped
    }

    private func closeConnection() {
        if descriptor >= 0 { shutdown(descriptor, SHUT_RDWR) } // the reader closes it
        descriptor = -1
        failAll("Die Verbindung zu Codex wurde beendet.")
    }

    private func ended(_ which: Int, _ status: Int32) {
        guard which == generation else { return }
        if descriptor >= 0 {
            closeConnection()
            state = .failed("Codex hat sich unerwartet beendet (Status \(status)).")
        }
        ending?.resume()
        ending = nil
    }

    private func failAll(_ message: String) {
        let open = waiting
        waiting = [:]
        for one in open.values { one.resume(throwing: ServerError(message: message)) }
    }

    // MARK: Messages

    @discardableResult
    func call(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 120) async throws -> JSON {
        guard descriptor >= 0 else { throw ServerError(message: "Codex läuft nicht.") }
        lastID += 1
        let id = lastID
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            send(["id": id, "method": method, "params": params])
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.waiting.removeValue(forKey: id)?.resume(throwing: ServerError(message: "Codex antwortet nicht (\(method))."))
            }
        }
    }

    func respond(_ id: Any, _ result: [String: Any]) { send(["id": id, "result": result]) }
    func refuse(_ id: Any, _ message: String) { send(["id": id, "error": ["code": -32601, "message": message]]) }

    private func send(_ message: [String: Any]) {
        let fd = descriptor
        guard fd >= 0, var data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) else { return }
        data.append(10)
        let line = data
        writer.async {
            line.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let n = write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                    if n < 0 { if errno == EINTR { continue }; return }
                    sent += n
                }
            }
        }
    }

    private func read(from fd: Int32, generation: Int) {
        let thread = Thread { [weak self] in
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { break }
                pending.append(contentsOf: buffer[0..<n])
                var messages: [JSON] = []
                var start = pending.startIndex
                while let end = pending[start...].firstIndex(of: 10) {
                    if end > start, let message = JSON(data: pending.subdata(in: start..<end)) { messages.append(message) }
                    start = end + 1
                }
                pending = Data(pending[start...])
                guard !messages.isEmpty else { continue }
                let batch = messages
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(batch, generation) } }
            }
            close(fd)
        }
        thread.name = "codex-reader"
        thread.stackSize = 1 << 20
        thread.start()
    }

    private func receive(_ messages: [JSON], _ from: Int) {
        guard from == generation else { return }
        for message in messages {
            if let method = message["method"].string {
                if let id = message["id"].raw { onRequest(id, method, message["params"]) } else { onNotification(method, message["params"]) }
            } else if let id = message["id"].int, let continuation = waiting.removeValue(forKey: id) {
                if message["error"].exists {
                    continuation.resume(throwing: ServerError(message: message["error"]["message"].string ?? message["error"].text, code: message["error"]["code"].int))
                } else {
                    continuation.resume(returning: message["result"])
                }
            }
        }
    }
}

/// Calls `body` with a NULL-terminated array of C strings.
func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
    let copies = strings.map { strdup($0) }
    defer { copies.forEach { free($0) } }
    let pointers: [UnsafePointer<CChar>?] = copies.map { $0.map { UnsafePointer($0) } } + [nil]
    return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
}
