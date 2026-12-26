import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct FilesView: View {
    let project: Project
    /// Changes whenever Codex or the terminal may have changed files.
    let revision: Int
    @State private var folder: URL
    @State private var items: [FileItem] = []
    @State private var hidden = false
    @State private var opened: FileItem?
    @State private var quickLook: URL?
    @State private var problem: String?
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: FileItem?
    @State private var importing = false

    enum Naming: Identifiable { case file, folder, rename(FileItem)
        var id: String { switch self { case .file: "file"; case .folder: "folder"; case .rename(let f): f.id } }
        var title: String { switch self { case .file: "Neue Datei"; case .folder: "Neuer Ordner"; case .rename: "Umbenennen" } }
    }

    init(project: Project, revision: Int) { self.project = project; self.revision = revision; _folder = State(initialValue: project.folder) }

    var body: some View {
        List {
            Section {
                if folder != project.folder {
                    Button { folder = folder.deletingLastPathComponent() } label: { Label("Übergeordneter Ordner", systemImage: "arrow.turn.left.up").foregroundStyle(Theme.accent) }
                }
                ForEach(items) { item in row(item) }
                if items.isEmpty { Text("Dieser Ordner ist leer.").foregroundStyle(Theme.muted) }
            } header: {
                Text(folder == project.folder ? project.name : project.name + "/" + Projects.shown(folder.path, in: project.folder)).textCase(nil).font(Theme.mono)
            }
            .listRowBackground(Theme.surface)
        }
        .themedList()
        .refreshable { reload() }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button { name = ""; naming = .file } label: { Label("Datei", systemImage: "doc.badge.plus") }.buttonStyle(QuietButton())
                Button { name = ""; naming = .folder } label: { Label("Ordner", systemImage: "folder.badge.plus") }.buttonStyle(QuietButton())
                Menu {
                    Button { importing = true } label: { Label("Dateien importieren", systemImage: "square.and.arrow.down") }
                    Toggle("Versteckte Dateien zeigen", isOn: $hidden)
                } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.accent).frame(width: 48, height: 44).background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
                    .accessibilityLabel("Weitere Aktionen")
            }
            .padding(12).background(Theme.canvas)
        }
        .onAppear(perform: reload).onChange(of: folder) { reload() }.onChange(of: hidden) { reload() }.onChange(of: revision) { reload() }
        .sheet(item: $opened, onDismiss: reload) { FileView(url: $0.url, project: project.folder) }
        .quickLookPreview($quickLook)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            let to = folder
            attempt($problem) { let urls = try result.get(); try await Task.detached { try FileStore.importFiles(urls, into: to) }.value; reload() }
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { what in
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("OK") { finish(what) }
            Button("Abbrechen", role: .cancel) {}
        }
        .confirmationDialog("„\(deleting?.name ?? "")“ löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
            Button("Löschen", role: .destructive) { attempt($problem) { try FileStore.delete(item.url); reload() } }
        } message: { Text($0.isFolder ? "Der Ordner und alles darin werden endgültig gelöscht." : "Die Datei wird endgültig gelöscht.") }
        .problem($problem)
    }

    private func row(_ item: FileItem) -> some View {
        Button { if item.isFolder { folder = item.url } else { open(item) } } label: {
            HStack(spacing: 12) {
                Image(systemName: Self.symbol(item)).foregroundStyle(item.isFolder ? Theme.accent : Theme.muted).frame(width: 24)
                Text(item.name).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if item.isFolder { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted) }
                else { Text(Int64(item.size), format: .byteCount(style: .file)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }
            }
            .contentShape(Rectangle())
        }
        .contextMenu {
            if !item.isFolder { ShareLink(item: item.url) { Label("Teilen", systemImage: "square.and.arrow.up") } }
            Button { name = item.name; naming = .rename(item) } label: { Label("Umbenennen", systemImage: "pencil") }
            Button { attempt($problem) { try FileStore.duplicate(item.url); reload() } } label: { Label("Duplizieren", systemImage: "plus.square.on.square") }
            Button { UIPasteboard.general.string = Projects.shown(item.url.path, in: project.folder) } label: { Label("Pfad kopieren", systemImage: "doc.on.doc") }
            Button(role: .destructive) { deleting = item } label: { Label("Löschen", systemImage: "trash") }
        }
        .swipeActions { Button { deleting = item } label: { Label("Löschen", systemImage: "trash") }.tint(Theme.danger) }
    }

    private func reload() {
        // Codex may have removed the folder that is open here.
        var at = folder
        while at != project.folder, !FileManager.default.fileExists(atPath: at.path) { at = at.deletingLastPathComponent() }
        if at != folder { folder = at }
        items = FileStore.list(at, hidden: hidden).map { FileItem(url: at.appendingPathComponent($0.name, isDirectory: $0.isFolder), isFolder: $0.isFolder, size: $0.size, changed: $0.changed) }
    }
    private func open(_ item: FileItem) { if FileStore.read(item.url) == .other { quickLook = item.url } else { opened = item } }
    private func finish(_ what: Naming) {
        let name = name
        attempt($problem) {
            switch what {
            case .file: let url = try FileStore.createFile(name, in: folder); reload(); opened = FileItem(url: url, isFolder: false, size: 0, changed: nil)
            case .folder: try FileStore.createFolder(name, in: folder); reload()
            case .rename(let item): try FileStore.rename(item.url, to: name); reload()
            }
        }
    }
    static func symbol(_ item: FileItem) -> String {
        if item.isFolder { return "folder.fill" }
        switch item.url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico": return "photo"
        case "md", "txt", "rtf": return "doc.text"
        case "pdf": return "doc.richtext"
        case "zip", "gz", "tar", "ipa": return "doc.zipper"
        case "json", "yml", "yaml", "toml", "plist", "xml", "ini": return "gearshape"
        case "sh", "bash", "zsh": return "terminal"
        default: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// One file: text to edit, Markdown also as it reads, pictures to look at.
struct FileView: View {
    let url: URL
    let project: URL
    @Environment(\.dismiss) private var dismiss
    @State private var content = FileStore.Content.text("")
    @State private var text = ""
    @State private var saved = ""
    @State private var reading = false
    @State private var cursor = (line: 1, column: 1)
    @State private var goTo: Int?
    @State private var find = false
    @State private var problem: String?
    @State private var leaving = false
    @State private var conflict = false
    @State private var loaded = false
    @State private var quickLook: URL?

    private var isText: Bool { if case .text = content { return true }; return false }
    private var isMarkdown: Bool { ["md", "markdown"].contains(url.pathExtension.lowercased()) }
    private var changed: Bool { isText && text != saved }

    var body: some View {
        NavigationStack {
            Group {
                if !loaded { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if case .image = content { ImagePreview(url: url) }
                else if case .other = content { EmptyHint(symbol: "doc", title: "Keine Vorschau", text: "Diese Datei ist kein Text oder größer als 2 MB.") {} .frame(maxHeight: .infinity) }
                else if reading { ScrollView { MarkdownView(text: text).foregroundStyle(Theme.ink).padding(16).frame(maxWidth: 760).frame(maxWidth: .infinity) } }
                else {
                    CodeEditorView(text: $text, language: Self.language(url), cursor: $cursor, goToLine: $goTo, showFind: $find)
                        .safeAreaInset(edge: .bottom) { Text("Zeile \(cursor.line), Spalte \(cursor.column)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).padding(6) }
                }
            }
            .background(Theme.canvas)
            .navigationTitle(url.lastPathComponent).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { if changed { leaving = true } else { dismiss() } } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if isMarkdown { Button { reading.toggle() } label: { Image(systemName: reading ? "pencil" : "book") }.accessibilityLabel(reading ? "Bearbeiten" : "Lesen") }
                    else if ["html", "htm", "svg"].contains(url.pathExtension.lowercased()) { Button { if !changed || write() { quickLook = url } } label: { Image(systemName: "eye") }.accessibilityLabel("Vorschau") }
                    if isText { Button("Sichern") { save() }.disabled(!changed).fontWeight(.semibold) }
                }
            }
            .interactiveDismissDisabled(changed)
            .quickLookPreview($quickLook)
            .confirmationDialog("Änderungen sichern?", isPresented: $leaving, titleVisibility: .visible) {
                Button("Sichern") { if save() { dismiss() } }
                Button("Verwerfen", role: .destructive) { dismiss() }
            }
            .confirmationDialog("Die Datei wurde inzwischen geändert", isPresented: $conflict, titleVisibility: .visible) {
                Button("Mit meiner Fassung überschreiben", role: .destructive) { write() }
                Button("Neue Fassung laden", role: .destructive) { load() }
            } message: { Text("Codex oder ein Befehl hat diese Datei geändert, seit du sie geöffnet hast.") }
            .problem($problem)
        }
        .task { if !loaded { load(); reading = isMarkdown && !saved.isEmpty; loaded = true } }
    }

    private func load() {
        content = FileStore.read(url)
        if case .text(let now) = content { text = now; saved = now }
    }
    @discardableResult private func save() -> Bool {
        if let now = try? String(contentsOf: url, encoding: .utf8), now != saved { conflict = true; return false }
        return write()
    }
    @discardableResult private func write() -> Bool {
        do { try Data(text.utf8).write(to: url); saved = text; return true } catch { problem = error.localizedDescription; return false }
    }
    static func language(_ url: URL) -> String { url.pathExtension.isEmpty ? url.lastPathComponent.lowercased() : url.pathExtension.lowercased() }
}

struct ImagePreview: View {
    let url: URL
    @State private var zoom: CGFloat = 1
    @State private var base: CGFloat = 1
    var body: some View {
        if let image = UIImage(contentsOfFile: url.path) {
            VStack(spacing: 10) {
                Image(uiImage: image).resizable().scaledToFit().scaleEffect(zoom)
                    .gesture(MagnifyGesture().onChanged { zoom = min(8, max(1, base * $0.magnification)) }.onEnded { _ in base = zoom })
                    .onTapGesture(count: 2) { withAnimation { zoom = zoom > 1 ? 1 : 2; base = zoom } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                Text("\(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale))").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).padding(.bottom, 10)
            }
        } else { EmptyHint(symbol: "photo", title: "Bild nicht lesbar", text: url.lastPathComponent) {}.frame(maxHeight: .infinity) }
    }
}

/// Codex reads this file at the start of a session: per project, or for all of them.
struct AgentsEditor: View {
    let url: URL
    let title: String
    let note: String
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(note).font(.footnote).foregroundStyle(Theme.muted).padding(.horizontal, 16).padding(.top, 8)
                TextEditor(text: $text).font(.system(size: 14, design: .monospaced)).scrollContentBackground(.hidden)
                    .padding(8).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(12)
                    .accessibilityIdentifier("agents")
            }
            .background(Theme.canvas).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        do {
                            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) } }
                            else { try Data(text.utf8).write(to: url) }
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }
            }
            .problem($problem)
        }
        .onAppear { text = (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    }
}
