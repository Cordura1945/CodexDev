import Foundation
import Network

/// Receives the browser's answer at http://127.0.0.1:<port>/auth/callback. Reachable from this device only,
/// answers this one path, and lives only while a sign-in is open.
final class LoopbackServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "codexdev.loopback")
    private var listener: NWListener?
    private var received: (([String: String]) -> Void)?
    private(set) var port: UInt16 = 0

    /// Starts listening and returns the port.
    func start(_ received: @escaping ([String: String]) -> Void) async throws -> UInt16 {
        self.received = received
        port = try await listen(on: .any)
        return port
    }

    /// iOS may take the socket away while the app is suspended, for example when the user fetches a code from Mail.
    func resume() async {
        let alive = queue.sync { if case .ready? = listener?.state { return true } else { return false } }
        guard !alive, port != 0, let same = NWEndpoint.Port(rawValue: port) else { return }
        queue.sync { listener?.cancel() }
        _ = try? await listen(on: same)
    }

    func stop() { queue.async { self.listener?.cancel(); self.listener = nil; self.received = nil; self.port = 0 } }

    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        queue.sync { self.listener = listener }
        return try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<UInt16, Error>? = continuation
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: waiting?.resume(returning: listener.port?.rawValue ?? 0); waiting = nil
                case .failed(let error), .waiting(let error): waiting?.resume(throwing: error); waiting = nil; listener.cancel()
                case .cancelled: waiting?.resume(throwing: CancellationError()); waiting = nil
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ so_far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            guard let self else { return connection.cancel() }
            let all = so_far + (data ?? Data())
            if all.range(of: Data("\r\n\r\n".utf8)) != nil { return self.answer(connection, all) }
            if complete || error != nil || all.count > 32768 { return connection.cancel() }
            self.read(connection, all)
        }
    }

    private func answer(_ connection: NWConnection, _ request: Data) {
        let line = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")[0].components(separatedBy: " ")
        let parts = line.count > 1 ? URLComponents(string: "http://127.0.0.1" + line[1]) : nil
        guard line[0] == "GET", let parts, parts.path == "/auth/callback" else { return reply(connection, "404 Not Found", "Nicht gefunden") }
        var query: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            guard query[item.name] == nil else { return reply(connection, "400 Bad Request", "Ungültige Anfrage") }
            query[item.name] = item.value?.replacingOccurrences(of: "+", with: " ")
        }
        reply(connection, "200 OK", query["error"] == nil ? "Angemeldet. Du kannst zu CodexDEV zurückkehren." : "Die Anmeldung wurde nicht abgeschlossen.")
        let received = self.received
        DispatchQueue.main.async { received?(query) }
    }

    private func reply(_ connection: NWConnection, _ status: String, _ text: String) {
        let body = """
        <!doctype html><html lang="de"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>CodexDEV</title>
        <style>body{font:17px -apple-system;display:grid;place-items:center;min-height:90vh;margin:0 24px;text-align:center;color-scheme:light dark}</style><p>\(text)</p></html>
        """
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
