import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Composer: View {
    let session: ChatSession
    let project: Project
    @Environment(Workbench.self) private var bench
    @State private var files: [URL] = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickPhotos = false
    @State private var pickFiles = false
    @State private var pickProject = false
    @State private var options = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 6) {
            if !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(files, id: \.self) { url in
                            AttachmentTile(url: url).overlay(alignment: .topTrailing) {
                                Button { files.removeAll { $0 == url } } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(Theme.canvas, Theme.ink).font(.title3).padding(4) }
                                    .accessibilityLabel("Anhang entfernen")
                            }
                        }
                    }
                }
            }
            TextField(session.running ? "Codex etwas ergänzen" : "Schreib CodexDEV eine Nachricht …", text: $session.draft, axis: .vertical)
                .lineLimit(1...8).font(.system(size: 17)).focused($focused).padding(.horizontal, 4).padding(.top, 6)
                .accessibilityIdentifier("composer")
            HStack(spacing: 8) {
                Menu {
                    Button { pickPhotos = true } label: { Label("Fotos", systemImage: "photo") }
                    Button { pickFiles = true } label: { Label("Dateien", systemImage: "folder") }
                    Button { pickProject = true } label: { Label("Datei aus dem Projekt nennen", systemImage: "at") }
                } label: { Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.ink).frame(width: 40, height: 40).overlay(Circle().strokeBorder(Theme.line, lineWidth: 1)) }
                    .accessibilityLabel("Anhang hinzufügen")
                Button { options = true } label: { Chip(text: session.mode == .ask ? "Fragt" : "Selbstständig", symbol: session.mode == .ask ? "hand.raised" : "bolt", tint: session.mode == .ask ? Theme.muted : Theme.warning) }
                Spacer(minLength: 0)
                Button { options = true } label: {
                    HStack(spacing: 5) { Text(bench.modelName(session)).lineLimit(1); Image(systemName: "chevron.down").imageScale(.small) }.font(.subheadline).foregroundStyle(Theme.muted).frame(minHeight: 40).contentShape(Rectangle())
                }.accessibilityLabel("Modell: \(bench.modelName(session))").accessibilityIdentifier("options")
                if session.running, session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, files.isEmpty {
                    Button { Task { await session.stop() } } label: { round("stop.fill", Theme.danger) }.disabled(session.stopping || session.turnID == nil).accessibilityLabel("Anhalten")
                } else {
                    Button(action: send) { round("arrow.up", Theme.accent) }.disabled(!canSend).opacity(canSend ? 1 : 0.4).accessibilityLabel("Senden").accessibilityIdentifier("send")
                }
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(focused ? Theme.accent.opacity(0.6) : Theme.line, lineWidth: 1))
        .photosPicker(isPresented: $pickPhotos, selection: $photos, maxSelectionCount: 6, matching: .images)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            attempt($problem) { for item in items { if let data = try await item.loadTransferable(type: Data.self) { files.append(try await AttachmentStore.picture(data, name: "Foto")) } } }
        }
        .fileImporter(isPresented: $pickFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            attempt($problem) { for url in try result.get() { files.append(try await AttachmentStore.copy(url)) } }
        }
        .sheet(isPresented: $pickProject) { ProjectFilePicker(project: project) { session.draft += (session.draft.isEmpty || session.draft.hasSuffix(" ") ? "" : " ") + "`\($0)` "; focused = true } }
        .sheet(isPresented: $options) { SessionOptions(session: session) }
        .problem($problem)
    }

    private func round(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.body.weight(.bold)).foregroundStyle(Theme.onAccent).frame(width: 40, height: 40).background(color, in: Circle())
    }
    private var canSend: Bool { !session.sending && !session.stopping && (!session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty) }

    private func send() {
        let text = session.draft.trimmingCharacters(in: .whitespacesAndNewlines), attached = files
        session.draft = ""; files = []
        attempt($problem) {
            do { try await bench.send(text, files: attached, to: session) } catch {
                // Nothing typed gets lost.
                if session.draft.isEmpty { session.draft = text; files = attached }
                throw error
            }
        }
    }
}

struct SessionOptions: View {
    let session: ChatSession
    @Environment(Workbench.self) private var bench
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var confirm = false
    var body: some View {
        let settings = bench.settings
        NavigationStack {
            List {
                Section("Modell") {
                    if bench.usableModels.isEmpty { HStack { ProgressView(); Text("Modelle werden geladen").foregroundStyle(Theme.muted) } }
                    ForEach(bench.usableModels) { model in
                        Button {
                            session.model = model.id; settings.model = model.id
                            if !model.efforts.contains(session.effort) { session.effort = model.defaultEffort; settings.effort = model.defaultEffort }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.name).foregroundStyle(Theme.ink)
                                    if !model.detail.isEmpty { Text(model.detail).font(.footnote).foregroundStyle(Theme.muted) }
                                }
                                Spacer()
                                if session.model == model.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                }
                if let model = bench.models.first(where: { $0.id == session.model }), model.efforts.count > 1 {
                    Section { Picker("Gründlichkeit", selection: Binding(get: { session.effort }, set: { session.effort = $0; settings.effort = $0 })) {
                        ForEach(model.efforts, id: \.self) { Text(Self.effort($0)).tag($0) }
                    } } footer: { Text("Gründlicher heißt: Codex denkt länger nach und verbraucht mehr von deinem Kontingent.") }
                }
                Section {
                    ForEach(ApprovalMode.allCases) { mode in
                        Button { if mode == .never, session.mode != .never { confirm = true } else { set(mode) } } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) { Text(mode.title).foregroundStyle(Theme.ink); Text(mode.detail).font(.footnote).foregroundStyle(Theme.muted) }
                                Spacer()
                                if session.mode == mode { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                } header: { Text("Bestätigungen") } footer: { Text("Gilt ab der nächsten Nachricht.") }
                Section("Sitzung") {
                    if let window = session.contextWindow, window > 0 {
                        LabeledContent("Kontext belegt", value: "\(min(100, session.tokens * 100 / window)) %")
                    }
                    Button("Verlauf zusammenfassen") { run { try await session.compact() } }.disabled(session.running || session.threadID == nil)
                    Button("Offene Änderungen prüfen lassen") { run { try await session.review() } }.disabled(session.running)
                }
            }
            .themedList().navigationTitle("Codex").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .task { if bench.models.isEmpty { do { try await bench.ready() } catch { problem = error.localizedDescription } } }
            .problem($problem)
            .confirmationDialog("Ohne Rückfragen arbeiten?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Ohne Rückfragen", role: .destructive) { set(.never) }
            } message: { Text(ApprovalMode.never.detail) }
        }
        .presentationDetents([.medium, .large])
    }
    private func set(_ mode: ApprovalMode) { session.mode = mode; bench.settings.mode = mode }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        attempt($problem) { try await bench.account.validToken(); try await bench.ready(); try await work(); dismiss() }
    }
    static func effort(_ id: String) -> String {
        ["none": "Aus", "minimal": "Minimal", "low": "Schnell", "medium": "Ausgewogen", "high": "Gründlich", "xhigh": "Sehr gründlich", "max": "Maximal"][id] ?? id.capitalized
    }
}

/// Copies of what goes with a message. They stay with the conversation, since Codex reads them again when it is resumed.
enum AttachmentStore {
    static func copy(_ source: URL) async throws -> URL {
        try await Task.detached {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            if UTType(filenameExtension: source.pathExtension)?.conforms(to: .image) == true, source.pathExtension.lowercased() != "svg", let data = try? Data(contentsOf: source) {
                return try save(data, source.deletingPathExtension().lastPathComponent)
            }
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 50_000_000 else { throw ProjectError(message: "„\(source.lastPathComponent)“ ist größer als 50 MB.") }
            let target = place(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: target)
            return target
        }.value
    }
    static func picture(_ data: Data, name: String) async throws -> URL { try await Task.detached { try save(data, name) }.value }

    private static func place(_ name: String) -> URL {
        let clean = name.replacingOccurrences(of: "/", with: "-").suffix(100)
        return Folders.attachments.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(clean)")
    }
    /// As a JPEG no larger than the models look at; that also drops the place where a photo was taken.
    private static func save(_ data: Data, _ name: String) throws -> URL {
        guard let image = UIImage(data: data) else { throw ProjectError(message: "Dieses Bild lässt sich nicht lesen.") }
        let scale = min(1, 2048 / max(image.size.width * image.scale, image.size.height * image.scale))
        let size = CGSize(width: image.size.width * image.scale * scale, height: image.size.height * image.scale * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        let target = place(name + ".jpg")
        try jpeg.write(to: target)
        return target
    }
}

struct ProjectFilePicker: View {
    let project: Project
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var all: [String] = []
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List(all.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }.prefix(300), id: \.self) { path in
                Button { pick(path); dismiss() } label: { Text(path).font(Theme.mono).foregroundStyle(Theme.ink) }
            }
            .themedList().searchable(text: $search, prompt: "Datei suchen")
            .navigationTitle("Projektdatei").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
            .task { let folder = project.folder; all = await Task.detached { FileStore.allFiles(folder) }.value }
        }
    }
}
