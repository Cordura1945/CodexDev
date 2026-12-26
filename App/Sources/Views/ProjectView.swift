import SwiftUI

struct ProjectView: View {
    enum Tab: String, CaseIterable { case codex = "Codex", files = "Dateien", git = "Git", build = "Bauen", terminal = "Terminal"
        var symbol: String { switch self { case .codex: "chevron.right"; case .files: "folder"; case .git: "arrow.triangle.branch"; case .build: "hammer"; case .terminal: "terminal" } }
    }
    let project: Project
    @State var session: ChatSession
    @Environment(Workbench.self) private var bench
    @State private var tab = Tab.codex
    @State private var history = false
    @State private var agents = false
    @State private var revision = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Tab.allCases, id: \.self) { one in
                    Button { tab = one } label: {
                        VStack(spacing: 6) {
                            HStack(spacing: 5) {
                                Text(one.rawValue).font(.subheadline.weight(tab == one ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.75)
                                if one == .codex, session.running, tab != .codex { LiveDot() }
                                if one == .codex, session.waiting, tab != .codex { Image(systemName: "hand.raised.fill").imageScale(.small).foregroundStyle(Theme.warning) }
                            }
                            .foregroundStyle(tab == one ? Theme.ink : Theme.muted)
                            Capsule().fill(tab == one ? Theme.accent : .clear).frame(height: 3).padding(.horizontal, 10)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .bottom).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(tab == one ? .isSelected : []).accessibilityIdentifier("tab-\(one.rawValue)")
                }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            switch tab {
            case .codex: ChatView(session: session, project: project) { agents = true }.id(session.id)
            case .files: FilesView(project: project, revision: revision)
            case .git: GitView(project: project, revision: revision)
            case .build: BuildView(builder: bench.builder(project), session: session, revision: revision) { tab = .codex }
            case .terminal: TerminalView(terminal: bench.terminal(project), codexWorks: bench.open.contains(where: \.running))
            }
        }
        .background(Theme.canvas)
        .navigationTitle(tab == .codex && !session.title.isEmpty ? session.title : project.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { session = bench.newSession(in: project); tab = .codex } label: { Image(systemName: "square.and.pencil") }.accessibilityLabel("Neue Sitzung")
                Menu {
                    Button { history = true } label: { Label("Sitzungen", systemImage: "clock.arrow.circlepath") }
                    Button { agents = true } label: { Label("AGENTS.md", systemImage: "doc.badge.gearshape") }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Mehr").accessibilityIdentifier("more")
            }
        }
        // Codex or the terminal has done something: files and Git look again.
        .onChange(of: session.entries.filter { $0.phase != .running }.count) { revision += 1 }
        .onChange(of: session.running) { revision += 1 }
        .onChange(of: bench.terminal(project).running) { revision += 1 }
        .sheet(isPresented: $history) { SessionList(project: project) { session = $0; tab = .codex } }
        .sheet(isPresented: $agents, onDismiss: { revision += 1 }) {
            AgentsEditor(url: project.agentsFile, title: "AGENTS.md", note: "Hinweise für Codex in diesem Projekt: Aufbau, Stil, Befehle, Grenzen. Codex liest sie zu Beginn jeder Sitzung.")
        }
    }
}

struct SessionList: View {
    let project: Project?
    let open: (ChatSession) -> Void
    @Environment(Workbench.self) private var bench
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var problem: String?
    @State private var renaming: SessionInfo?
    @State private var name = ""
    @State private var deleting: SessionInfo?
    @State private var loading = true

    var body: some View {
        let shown = bench.history.filter { (project == nil || $0.project == project?.name) && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
        NavigationStack {
            List {
                ForEach(shown) { info in
                    Button { do { open(try bench.session(info)); dismiss() } catch { problem = error.localizedDescription } } label: { SessionRow(info: info, showProject: project == nil) }
                        .swipeActions {
                            Button { deleting = info } label: { Label("Löschen", systemImage: "trash") }.tint(Theme.danger)
                            Button { name = info.title; renaming = info } label: { Label("Umbenennen", systemImage: "pencil") }.tint(Theme.accent)
                        }
                        .contextMenu {
                            Button { name = info.title; renaming = info } label: { Label("Umbenennen", systemImage: "pencil") }
                            Button(role: .destructive) { deleting = info } label: { Label("Löschen", systemImage: "trash") }
                        }
                }
                if shown.isEmpty { Text(loading ? "Sitzungen werden geladen" : search.isEmpty ? "Noch keine Sitzungen." : "Nichts gefunden.").foregroundStyle(Theme.muted) }
            }
            .themedList().searchable(text: $search, prompt: "Sitzung suchen")
            .navigationTitle("Sitzungen").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .task { await bench.loadHistory(); loading = false }
            .refreshable { await bench.loadHistory() }
            .alert("Sitzung umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { info in
                TextField("Titel", text: $name)
                Button("OK") { let title = name; attempt($problem) { try await bench.rename(info.id, to: title) } }
                Button("Abbrechen", role: .cancel) {}
            }
            .confirmationDialog("Sitzung löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { info in
                Button("Löschen", role: .destructive) { attempt($problem) { try await bench.delete(info.id) } }
            } message: { Text("„\($0.title)“ wird endgültig gelöscht. Dateien im Projekt bleiben.") }
            .problem($problem)
        }
    }
}

struct SessionRow: View {
    let info: SessionInfo
    let showProject: Bool
    @Environment(Workbench.self) private var bench
    var body: some View {
        let live = bench.open.first { $0.threadID == info.id }
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(info.title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                Text([showProject ? info.project ?? "Projekt fehlt" : nil, info.updated.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            if live?.waiting == true { Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warning).accessibilityLabel("Wartet auf dich") } else if live?.running == true { LiveDot() }
        }
        .contentShape(Rectangle())
    }
}
