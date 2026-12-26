import SwiftUI

/// One file of a patch.
struct PatchFile: Identifiable, Equatable {
    var path: String
    var note: String = ""
    var lines: [PatchLine]
    var id: String { path }
    var added: Int { lines.filter { $0.kind == .added }.count }
    var removed: Int { lines.filter { $0.kind == .removed }.count }

    init(path: String, note: String = "", lines: [PatchLine]) { self.path = path; self.note = note; self.lines = lines }
    init(_ edit: ChatEntry.FileEdit, in project: URL) {
        path = Projects.shown(edit.path, in: project)
        note = edit.kind == .add ? "neu" : edit.kind == .delete ? "gelöscht" : edit.movedTo.map { "→ " + Projects.shown($0, in: project) } ?? ""
        lines = edit.lines
    }

    /// Splits the output of `git diff`.
    static func parse(_ patch: String) -> [PatchFile] {
        var files: [PatchFile] = [], current: [String] = []
        func finish() {
            guard let first = current.first else { return }
            var path = first.components(separatedBy: " b/").last ?? first, note = ""
            for line in current.prefix(while: { !$0.hasPrefix("@@") }) {
                if line.hasPrefix("+++ b/") { path = String(line.dropFirst(6)) }
                if line.hasPrefix("new file") { note = "neu" }
                if line.hasPrefix("deleted file") { note = "gelöscht" }
                if line.hasPrefix("rename from ") { note = "vorher " + line.dropFirst(12) }
                if line.hasPrefix("Binary files") { note = "Binärdatei" }
            }
            files.append(PatchFile(path: path.trimmingCharacters(in: CharacterSet(charactersIn: "\t")), note: note, lines: PatchLine.parse(current.joined(separator: "\n"))))
        }
        for line in patch.components(separatedBy: "\n") {
            if line.hasPrefix("diff --git ") { finish(); current = [] }
            if !current.isEmpty || line.hasPrefix("diff --git ") { current.append(line) }
        }
        finish()
        return files
    }
}

/// The lines of one file: numbers stay in view while long lines scroll sideways.
struct PatchLines: View {
    let lines: [PatchLine]
    var limit = 600
    @State private var all = false
    var body: some View {
        let shown = all ? lines : Array(lines.prefix(limit))
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                        Text(line.kind == .gap ? "⋯" : "\(line.new ?? line.old ?? 0)")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                            .frame(height: 19).frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 6)
                            .background(Self.back(line.kind))
                    }
                }
                .fixedSize(horizontal: true, vertical: false).accessibilityHidden(true)
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                            (Text(line.kind == .added ? "+ " : line.kind == .removed ? "− " : "  ").foregroundStyle(line.kind == .added ? Theme.added : Theme.danger)
                             + Text(line.text.isEmpty ? " " : String(line.text.prefix(2000))).foregroundStyle(Theme.ink))
                                .font(.system(size: 12.5, design: .monospaced)).lineLimit(1).fixedSize()
                                .frame(height: 19).padding(.trailing, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Self.back(line.kind))
                        }
                    }
                    .frame(minWidth: 320, alignment: .leading)
                }
            }
            if lines.count > shown.count {
                Button("Alle \(lines.count) Zeilen zeigen") { all = true }.buttonStyle(QuietButton()).padding(8)
            }
        }
        .background(Theme.code)
    }
    static func back(_ kind: PatchLine.Kind) -> Color {
        switch kind {
        case .added: return Theme.added.opacity(0.14)
        case .removed: return Theme.danger.opacity(0.13)
        case .gap: return Theme.raised
        case .same: return .clear
        }
    }
}

struct PatchFileView: View {
    let file: PatchFile
    @State var open = true
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.muted).frame(width: 14)
                    Text(file.path).font(Theme.mono.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                    if !file.note.isEmpty { Text(file.note).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                    Spacer(minLength: 4)
                    LineCount(added: file.added, removed: file.removed)
                }
                .padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open, !file.lines.isEmpty { PatchLines(lines: file.lines) }
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

struct DiffSheet: View {
    let title: String
    let files: [PatchFile]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if files.isEmpty { EmptyHint(symbol: "equal.circle", title: "Keine Unterschiede", text: "Es gibt hier nichts anzuzeigen.") {} }
                    ForEach(files) { PatchFileView(file: $0) }
                }
                .padding(12)
            }
            .background(Theme.canvas)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
    }
}
