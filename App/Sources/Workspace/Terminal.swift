import Foundation
import Observation

/// The terminal of one project. Each line runs as a command of its own; the folder carries over, variables do not.
@MainActor @Observable
final class Terminal {
    struct Run: Identifiable { let id = UUID(); let line: String; let folder: String; var output = ""; var status: Int32? }
    let project: URL
    private(set) var folder: URL
    private(set) var runs: [Run] = []
    private(set) var history: [String] = []
    private(set) var running = false
    var input = ""
    @ObservationIgnored private var current: ShellCommand?
    /// Output arrives in many small pieces; the view gets them bundled.
    @ObservationIgnored private var pending = ""
    @ObservationIgnored private var flushing = false

    init(project: URL) { self.project = project; folder = project }

    func clear() { runs.removeAll { $0.status != nil } }
    func stop() { current?.cancel() }

    func submit() {
        let line = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !running else { return }
        input = ""
        if history.last != line { history.append(line) }
        if line == "clear" { return clear() }
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-\(UUID().uuidString)")
        runs.append(Run(line: line, folder: Projects.shown(folder.path, in: project)))
        if runs.count > 200 { runs.removeFirst(runs.count - 200) }
        running = true
        let command = ShellCommand(), id = runs[runs.count - 1].id, start = folder
        current = command
        Task {
            // Afterwards the shell says where it is, so that `cd` lasts.
            let status = await command.run("\(line)\n__s=$?; pwd > '\(place.path)'; exit $__s", in: start) { text in
                Task { @MainActor [weak self] in self?.receive(text, id) }
            }
            await Task.yield()
            flush(id)
            if let text = try? String(contentsOf: place, encoding: .utf8).trimmingCharacters(in: .newlines), FileManager.default.fileExists(atPath: text) { folder = URL(fileURLWithPath: Projects.plain(text), isDirectory: true) }
            try? FileManager.default.removeItem(at: place)
            if let i = runs.firstIndex(where: { $0.id == id }) { runs[i].status = status }
            running = false
            current = nil
        }
    }

    private func receive(_ text: String, _ id: UUID) {
        pending += text
        guard !flushing else { return }
        flushing = true
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            flushing = false
            flush(id)
        }
    }
    private func flush(_ id: UUID) {
        guard !pending.isEmpty, let i = runs.firstIndex(where: { $0.id == id }) else { return }
        runs[i].output = String((runs[i].output + Self.plain(pending)).suffix(200_000))
        pending = ""
    }
    /// Without colour codes, which a few programs send all the same.
    nonisolated static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression).replacingOccurrences(of: "\r\n", with: "\n")
    }
}
