import SwiftUI

struct GitFile: Identifiable, Equatable {
    let path: String, from: String?, staged: String, unstaged: String, conflict: Bool
    var id: String { path }
}
struct GitCommit: Identifiable, Equatable { let id: String, summary: String, body: String, author: String, time: Date }

struct GitView: View {
    let project: Project
    let revision: Int
    @Environment(Workbench.self) private var bench
    @State private var status: JSON?
    @State private var files: [GitFile] = []
    @State private var commits: [GitCommit] = []
    @State private var missing = false
    @State private var message = ""
    @State private var busy: String?
    @State private var problem: String?
    @State private var info: String?
    @State private var diff: Shown?
    @State private var discarding: GitFile?
    @State private var branches = false
    @State private var remote = false
    @State private var address = ""

    struct Shown: Identifiable { let id = UUID(); let title: String; let files: [PatchFile] }
    private var staged: [GitFile] { files.filter { !$0.staged.isEmpty && !$0.conflict } }
    private var open: [GitFile] { files.filter { !$0.unstaged.isEmpty || $0.conflict } }

    var body: some View {
        Group {
            if missing {
                EmptyHint(symbol: "arrow.triangle.branch", title: "Noch kein Git-Repository", text: "Mit Git kannst du jeden Stand festhalten und Änderungen von Codex zurücknehmen.") {
                    Button("Repository anlegen") { act("Legt an") { _ = try await Git.call(project.folder, "init") } }.buttonStyle(PrimaryButton())
                }.frame(maxHeight: .infinity)
            } else if status == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else { list }
        }
        .frame(maxWidth: .infinity).background(Theme.canvas)
        .task(id: revision) { await reload() }
        .sheet(item: $diff) { DiffSheet(title: $0.title, files: $0.files) }
        .sheet(isPresented: $branches, onDismiss: { Task { await reload() } }) { BranchSheet(project: project) }
        .alert("Git-Server", isPresented: $remote) {
            TextField("https://github.com/name/projekt", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button("Sichern") { let url = address; act("Sichert") { _ = try await Git.call(project.folder, "remote", ["url": url.trimmingCharacters(in: .whitespaces)]) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Die https-Adresse des Repositorys. Den Zugang trägst du in den Einstellungen unter Git ein.") }
        .confirmationDialog("Änderungen verwerfen?", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible, presenting: discarding) { file in
            Button(file.unstaged == "?" ? "Datei löschen" : "Verwerfen", role: .destructive) { act("Verwirft") { _ = try await Git.call(project.folder, "discard", ["paths": [file.path]]) } }
        } message: { Text("\($0.path)\nDas lässt sich nicht rückgängig machen.") }
        .problem($problem)
        .problem($info, title: "Git")
    }

    private var list: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Button { branches = true } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.accent)
                            Text(status?["branch"].string ?? "").font(.headline.monospaced()).foregroundStyle(Theme.ink).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(Theme.muted)
                            Spacer()
                            if let ahead = status?["ahead"].int, ahead > 0 { Text("↑\(ahead)").accessibilityLabel("\(ahead) Commits noch nicht gesendet") }
                            if let behind = status?["behind"].int, behind > 0 { Text("↓\(behind)").accessibilityLabel("\(behind) Commits noch nicht geholt") }
                        }
                        .font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.accent).frame(minHeight: 36).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityHint("Branch wechseln")
                    if let url = status?["remote"].string {
                        HStack(spacing: 8) {
                            Button { pull() } label: { Label("Holen", systemImage: "arrow.down") }.buttonStyle(QuietButton())
                            Button { act("Sendet") { _ = try await Git.call(project.folder, "push"); info = "Deine Commits sind auf dem Server." } } label: { Label("Senden", systemImage: "arrow.up") }.buttonStyle(QuietButton()).disabled(commits.isEmpty)
                        }
                        Button { address = url; remote = true } label: { Text(url).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle) }.buttonStyle(.plain).accessibilityHint("Adresse ändern")
                    } else { Button { address = ""; remote = true } label: { Label("Git-Server verbinden", systemImage: "link") }.buttonStyle(QuietButton()) }
                    if let busy { HStack(spacing: 8) { LiveDot(); Text(busy).font(.footnote).foregroundStyle(Theme.muted) } }
                }
                .padding(.vertical, 4)
            }
            if status?["merging"].bool == true {
                Section { Label("Eine Zusammenführung ist offen. Löse die Konflikte, merke die Dateien vor und schließe mit einem Commit ab.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.warning) }
            }
            if files.isEmpty { Section { Label("Alles festgehalten", systemImage: "checkmark.circle").foregroundStyle(Theme.muted) } }
            if !staged.isEmpty {
                Section {
                    ForEach(staged) { file in row(file, staged: true) }
                    VStack(spacing: 10) {
                        TextField("Was hat sich geändert?", text: $message, axis: .vertical).lineLimit(1...5).accessibilityIdentifier("message")
                        Button("Commit") {
                            let text = message
                            act("Commit") { _ = try await Git.call(project.folder, "commit", ["message": text]); message = "" }
                        }.buttonStyle(PrimaryButton()).disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.padding(.vertical, 6)
                } header: { HStack { Text("Für den Commit vorgemerkt"); Spacer(); lines("stagedLines") } }
            }
            if !open.isEmpty {
                Section {
                    ForEach(open) { file in row(file, staged: false) }
                    Button("Alle vormerken") { act("Merkt vor") { _ = try await Git.call(project.folder, "stage") } }.foregroundStyle(Theme.accent).accessibilityIdentifier("stageAll")
                } header: { HStack { Text("Geändert"); Spacer(); lines("unstagedLines") } }
            }
            if !commits.isEmpty {
                Section("Verlauf") {
                    ForEach(commits) { commit in
                        Button { show(commit) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(commit.summary).foregroundStyle(Theme.ink).lineLimit(2)
                                Text("\(commit.id.prefix(7)) · \(commit.author) · \(commit.time.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.contextMenu { Button { UIPasteboard.general.string = commit.id } label: { Label("Commit-ID kopieren", systemImage: "number") } }
                    }
                }
            }
        }
        .themedList().refreshable { await reload() }
    }

    private func lines(_ key: String) -> some View {
        let n = status?[key].array.compactMap(\.int) ?? []
        return LineCount(added: n.first ?? 0, removed: n.last ?? 0)
    }

    private func row(_ file: GitFile, staged: Bool) -> some View {
        let letter = staged ? file.staged : file.conflict ? "!" : file.unstaged
        return HStack(spacing: 10) {
            Button { act(staged ? "Nimmt heraus" : "Merkt vor") { _ = try await Git.call(project.folder, staged ? "unstage" : "stage", ["paths": [file.path]]) } } label: {
                Image(systemName: staged ? "checkmark.square.fill" : "square").font(.title3).foregroundStyle(staged ? Theme.accent : Theme.muted).frame(width: 34, height: 40)
            }.buttonStyle(.plain).accessibilityLabel(staged ? "\(file.path) nicht mehr vormerken" : "\(file.path) vormerken")
            Button { show(file, staged) } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text((file.path as NSString).lastPathComponent).foregroundStyle(Theme.ink).lineLimit(1)
                        let place = (file.path as NSString).deletingLastPathComponent
                        if let from = file.from, staged { Text("vorher \(from)").font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                        else if !place.isEmpty { Text(place).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head) }
                    }
                    Spacer(minLength: 6)
                    Text(letter == "?" ? "neu" : letter == "!" ? "Konflikt" : ["A": "neu", "M": "geändert", "D": "gelöscht", "R": "umbenannt", "T": "Typ"][letter] ?? letter)
                        .font(.caption.weight(.medium)).foregroundStyle(letter == "D" || letter == "!" ? Theme.danger : letter == "M" ? Theme.warning : Theme.added)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .swipeActions { if !staged { Button { discarding = file } label: { Label("Verwerfen", systemImage: "arrow.uturn.backward") }.tint(Theme.danger) } }
    }

    private func reload() async {
        guard project.isRepository else { missing = true; return }
        missing = false
        do {
            let now = try await Git.call(project.folder, "status")
            files = now["files"].array.compactMap { f in f["path"].string.map { GitFile(path: $0, from: f["from"].string, staged: f["staged"].string ?? "", unstaged: f["unstaged"].string ?? "", conflict: f["conflict"].bool ?? false) } }
            commits = try await Git.call(project.folder, "log", ["limit": 100]).array.compactMap { c in
                c["id"].string.map { GitCommit(id: $0, summary: c["summary"].string ?? "", body: c["body"].string ?? "", author: c["author"].string ?? "", time: Date(timeIntervalSince1970: c["time"].double ?? 0)) }
            }
            status = now
        } catch { problem = error.localizedDescription; if status == nil { status = JSON([String: Any]()) } }
    }
    private func act(_ what: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = what
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
            busy = nil
            await reload()
        }
    }
    private func pull() {
        act("Holt") {
            switch try await Git.call(project.folder, "pull").string {
            case "current": info = "Du bist auf dem neuesten Stand."
            case "conflicts": info = "Geholt, aber einige Dateien haben Konflikte. Du kannst Codex bitten, sie zu lösen."
            case "merged": info = "Geholt und zusammengeführt."
            default: info = "Neue Commits geholt."
            }
        }
    }
    private func show(_ file: GitFile, _ staged: Bool) {
        attempt($problem) { let text = try await Git.call(project.folder, "diff", ["staged": staged, "paths": [file.path]]); diff = Shown(title: (file.path as NSString).lastPathComponent, files: PatchFile.parse(text.string ?? "")) }
    }
    private func show(_ commit: GitCommit) {
        attempt($problem) { let text = try await Git.call(project.folder, "show", ["id": commit.id]); diff = Shown(title: commit.summary, files: PatchFile.parse(text.string ?? "")) }
    }
}

struct BranchSheet: View {
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var all: [(name: String, remote: Bool, current: Bool)] = []
    @State private var name = ""
    @State private var problem: String?
    @State private var deleting: String?
    var body: some View {
        NavigationStack {
            List {
                Section("Neuer Branch") {
                    HStack {
                        TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Anlegen") { go(name.trimmingCharacters(in: .whitespaces), create: true) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section("Auf diesem iPhone") { ForEach(all.filter { !$0.remote }, id: \.name) { b in
                    Button { go(b.name, create: false) } label: { HStack { Text(b.name).font(.body.monospaced()).foregroundStyle(Theme.ink); Spacer(); if b.current { Image(systemName: "checkmark").foregroundStyle(Theme.accent) } } }
                        .disabled(b.current)
                        .swipeActions { if !b.current { Button { deleting = b.name } label: { Label("Löschen", systemImage: "trash") }.tint(Theme.danger) } }
                } }
                let remotes = all.filter(\.remote)
                if !remotes.isEmpty { Section("Auf dem Server") { ForEach(remotes, id: \.name) { b in Button { go(b.name, create: false) } label: { Text(b.name).font(.body.monospaced()).foregroundStyle(Theme.ink) } } } }
            }
            .themedList().navigationTitle("Branches").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .task { await reload() }
            .confirmationDialog("Branch „\(deleting ?? "")“ löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { branch in
                Button("Löschen", role: .destructive) { attempt($problem) { _ = try await Git.call(project.folder, "delete_branch", ["name": branch]); await reload() } }
            } message: { _ in Text("Commits, die es nur auf diesem Branch gibt, gehen verloren.") }
            .problem($problem)
        }
        .presentationDetents([.medium, .large])
    }
    private func reload() async {
        do { all = try await Git.call(project.folder, "branches").array.map { ($0["name"].string ?? "", $0["remote"].bool ?? false, $0["current"].bool ?? false) } } catch { problem = error.localizedDescription }
    }
    private func go(_ branch: String, create: Bool) { attempt($problem) { _ = try await Git.call(project.folder, "checkout", ["name": branch, "create": create]); dismiss() } }
}
