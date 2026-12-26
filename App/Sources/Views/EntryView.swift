import SwiftUI

/// One entry of the conversation.
struct EntryView: View, Equatable {
    let entry: ChatEntry
    let project: URL
    static func == (a: EntryView, b: EntryView) -> Bool { a.entry == b.entry && a.project == b.project }

    var body: some View {
        switch entry.kind {
        case .user(let text, let attachments): UserBubble(text: text, attachments: attachments)
        case .agent(let text):
            MarkdownView(text: text, streaming: entry.phase == .running).foregroundStyle(Theme.ink)
                .contextMenu {
                    Button { UIPasteboard.general.string = text } label: { Label("Antwort kopieren", systemImage: "doc.on.doc") }
                    ShareLink(item: text) { Label("Teilen", systemImage: "square.and.arrow.up") }
                }
        case .reasoning(let text): if !text.isEmpty { ReasoningView(text: text, running: entry.phase == .running) }
        case .command(let line, let cwd, let output, let exit, let seconds):
            CommandView(line: line, folder: Projects.shown(cwd, in: project) == "." ? nil : Projects.shown(cwd, in: project), output: output, exit: exit, seconds: seconds, phase: entry.phase)
        case .files(let edits): EditsView(edits: edits, phase: entry.phase, project: project)
        case .tool(let name, let detail, let symbol):
            StepRow(symbol: symbol, title: name, detail: detail, phase: entry.phase)
        case .notice(let text, let isError):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(isError ? Theme.danger : Theme.muted)
                Text(Markdown.inline(text, size: 14)).font(.subheadline).foregroundStyle(isError ? Theme.ink : Theme.muted).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(isError ? Theme.danger.opacity(0.1) : Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

struct UserBubble: View {
    let text: String
    let attachments: [String]
    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(attachments, id: \.self) { path in
                AttachmentTile(url: URL(fileURLWithPath: path))
            }
            if !text.isEmpty {
                Text(text).font(.system(size: 16)).foregroundStyle(Theme.ink).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.accent.opacity(0.14), in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 4, topTrailingRadius: 16, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 44)
    }
}

struct AttachmentTile: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().frame(width: 120, height: 90).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Bild \(name)")
            } else {
                Chip(text: name, symbol: "doc")
            }
        }
        .task(id: url) {
            guard Attachment.images.contains(url.pathExtension.lowercased()) else { return }
            let path = url.path
            image = await Task.detached { UIImage(contentsOfFile: path)?.preparingThumbnail(of: CGSize(width: 480, height: 360)) }.value
        }
    }
    /// Without the id that keeps copies apart.
    private var name: String { let n = url.lastPathComponent; return n.count > 9 && Array(n)[8] == "-" && url.path.hasPrefix(Folders.attachments.path) ? String(n.dropFirst(9)) : n }
}

struct ReasoningView: View {
    let text: String
    let running: Bool
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    if running { LiveDot() } else { Image(systemName: "brain").imageScale(.small) }
                    Text(headline).lineLimit(1)
                    Image(systemName: open ? "chevron.up" : "chevron.down").imageScale(.small)
                }
                .font(.subheadline).foregroundStyle(Theme.muted).frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(open ? "Überlegungen ausblenden" : "Überlegungen zeigen")
            if open { Text(Markdown.inline(text, size: 14)).font(.subheadline).foregroundStyle(Theme.muted).textSelection(.enabled) }
        }
    }
    /// Codex starts each part of its summary with a bold title.
    private var headline: String {
        let title = text.components(separatedBy: "\n\n").last { $0.hasPrefix("**") } ?? ""
        let words = title.components(separatedBy: "**")
        return words.count > 1 && !words[1].isEmpty ? words[1] : running ? "Denkt nach" : "Überlegungen"
    }
}

struct PhaseMark: View {
    let phase: ChatEntry.Phase
    var body: some View {
        switch phase {
        case .running: LiveDot()
        case .done: Image(systemName: "checkmark").foregroundStyle(Theme.added).accessibilityLabel("Fertig")
        case .failed: Image(systemName: "xmark").foregroundStyle(Theme.danger).accessibilityLabel("Fehlgeschlagen")
        case .declined: Image(systemName: "hand.raised").foregroundStyle(Theme.warning).accessibilityLabel("Abgelehnt")
        }
    }
}

struct StepRow: View {
    let symbol: String
    let title: String
    let detail: String
    let phase: ChatEntry.Phase
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 20)
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
            Text(detail).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
            Spacer(minLength: 0)
            PhaseMark(phase: phase).font(.caption.weight(.bold))
        }
        .card(12)
    }
}

/// A command with its output, folded while it is short news and open while it runs.
struct CommandView: View {
    let line: String
    let folder: String?
    let output: String
    let exit: Int?
    let seconds: Double?
    let phase: ChatEntry.Phase
    @State private var open: Bool?
    var body: some View {
        let shown = open ?? (phase == .running || phase == .failed)
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { open = !shown } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("›").font(.system(size: 16, weight: .bold, design: .monospaced)).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line).font(Theme.mono).foregroundStyle(Theme.ink).lineLimit(shown ? 12 : 2).multilineTextAlignment(.leading)
                        if let folder { Text("in \(folder)").font(.caption).foregroundStyle(Theme.muted) }
                    }
                    Spacer(minLength: 6)
                    if let exit, exit != 0 { Text("\(exit)").font(.caption.monospacedDigit()).foregroundStyle(Theme.danger).accessibilityLabel("Status \(exit)") }
                    if let seconds, seconds >= 1 { Text(String(format: "%.0f s", seconds)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }
                    PhaseMark(phase: phase).font(.caption.weight(.bold))
                }
                .padding(12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { Button { UIPasteboard.general.string = line } label: { Label("Befehl kopieren", systemImage: "doc.on.doc") } }
            if shown, !output.isEmpty {
                Rectangle().fill(Theme.line).frame(height: 1)
                OutputText(text: output, following: phase == .running)
            }
        }
        .background(Theme.code, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

struct OutputText: View {
    let text: String
    let following: Bool
    @State private var full = false
    var body: some View {
        let tail = String(text.suffix(6000))
        ScrollView {
            Text(tail.trimmingCharacters(in: .newlines)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.muted)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .defaultScrollAnchor(following ? .bottom : .top)
        .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .topTrailing) {
            Button { full = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption).foregroundStyle(Theme.muted).frame(width: 36, height: 36) }
                .accessibilityLabel("Ganze Ausgabe zeigen")
        }
        .sheet(isPresented: $full) { TextSheet(title: "Ausgabe", text: text) }
    }
}

/// Long text to read, copy or share.
struct TextSheet: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ReadOnlyText(text: text).background(Theme.canvas)
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { ShareLink(item: text) }
                    ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                }
        }
    }
}

/// UITextView: a SwiftUI Text with a megabyte of output would block the app.
struct ReadOnlyText: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isFindInteractionEnabled = true
        view.backgroundColor = .clear
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = UIColor(Theme.ink)
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 10)
        view.text = text
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) { if view.text != text { view.text = text } }
}

struct EditsView: View {
    let edits: [ChatEntry.FileEdit]
    let phase: ChatEntry.Phase
    let project: URL
    @State private var shown = false
    var body: some View {
        Button { shown = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "pencil.line").foregroundStyle(Theme.accent)
                    Text(phase == .declined ? "Änderung abgelehnt" : phase == .failed ? "Änderung nicht möglich" : phase == .running ? "Ändert Dateien" : edits.count == 1 ? "Datei geändert" : "\(edits.count) Dateien geändert")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                    Spacer()
                    PhaseMark(phase: phase).font(.caption.weight(.bold))
                }
                ForEach(edits.prefix(6)) { edit in
                    HStack(spacing: 8) {
                        Text(Projects.shown(edit.path, in: project)).font(Theme.mono).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        LineCount(added: edit.added, removed: edit.removed)
                    }
                }
                if edits.count > 6 { Text("und \(edits.count - 6) weitere").font(.caption).foregroundStyle(Theme.muted) }
            }
            .card(12).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("Zeigt die Unterschiede")
        .sheet(isPresented: $shown) { DiffSheet(title: "Änderungen", files: edits.map { PatchFile($0, in: project) }) }
    }
}
