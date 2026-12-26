import CodexCore
import Foundation

/// One command line in the app's shell: the same runner that Codex uses for its tool calls.
/// Commands of the app and of Codex share one queue, since all of them run inside this process.
final class ShellCommand: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var cancelled = false

    /// `output` is called on a background thread, with text as it arrives.
    func run(_ line: String, in folder: URL, output: @escaping @Sendable (String) -> Void) async -> Int32 {
        await withCheckedContinuation { done in
            let thread = Thread { done.resume(returning: self.runBlocking(line, folder, output)) }
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if let handle { codex_ios_tool_cancel(handle) }
    }

    private func runBlocking(_ line: String, _ folder: URL, _ output: @escaping @Sendable (String) -> Void) -> Int32 {
        var pipes: [Int32] = [0, 0]
        guard pipe(&pipes) == 0 else { return 126 }
        let null = open("/dev/null", O_RDONLY)
        let environment = Folders.environment.map { "\($0)=\($1)" }
        lock.lock()
        if cancelled { lock.unlock(); close(pipes[0]); close(pipes[1]); close(null); return 130 }
        let error = withCStrings(["/bin/sh", "-c", line]) { argv in
            withCStrings(environment) { codex_ios_tool_start(folder.path, argv, $0, null, pipes[1], pipes[1], &handle) }
        }
        lock.unlock()
        close(null)
        close(pipes[1])
        guard error == 0 else { close(pipes[0]); output(String(cString: strerror(error)) + "\n"); return 126 }
        var buffer = [UInt8](repeating: 0, count: 16384), pending = Data()
        while true {
            let n = read(pipes[0], &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            pending.append(contentsOf: buffer[0..<n])
            // Not in the middle of a character.
            var whole = pending.count
            while whole > max(0, pending.count - 4), String(data: pending.prefix(whole), encoding: .utf8) == nil { whole -= 1 }
            if String(data: pending.prefix(whole), encoding: .utf8) == nil { whole = pending.count }
            if whole > 0 { output(String(decoding: pending.prefix(whole), as: UTF8.self)); pending = Data(pending.dropFirst(whole)) }
        }
        if !pending.isEmpty { output(String(decoding: pending, as: UTF8.self)) }
        close(pipes[0])
        var status: Int32 = 0
        let failure = codex_ios_tool_wait(handle!, &status)
        lock.lock()
        codex_ios_tool_release(&handle)
        lock.unlock()
        return failure == 0 ? status : 126
    }
}
