import SwiftUI

struct ProjectView: View {
    enum Tab: String, CaseIterable { case codex = "Codex", files = "Dateien", git = "Git", build = "Bauen", terminal = "Terminal"
        var symbol: String { switch self { case .codex: "bubble.left"; case .files: "folder"; case .git: "arrow.triangle.branch"; case .build: "hammer"; case .terminal: "terminal" } }
    }
    let project: Project
    @State var session: ChatSession
    @Environment(Workbench.self) private var bench
    @State private var tab = Tab.codex
    @State private var history = false
    @State private var agents = false
    @State private var settings = false
    @State private var options = false
    @State private var menu = false
    @State private var revision = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            switch tab {
            case .codex: ChatView(session: session, project: project).id(session.id)
            case .files: FilesView(project: project, revision: revision)
            case .git: GitView(project: project, revision: revision)
            case .build: BuildView(builder: bench.builder(project), session: session, revision: revision) { tab = .codex }
            case .terminal: TerminalView(terminal: bench.terminal(project), codexWorks: bench.open.contains(where: \.running))
            }
        }
        .background(Theme.canvas)
        .toolbar(.hidden, for: .navigationBar)
        .overlay { drawer }
        // Codex or the terminal has done something: files and Git look again.
        .onChange(of: session.entries.filter { $0.phase != .running }.count) { revision += 1 }
        .onChange(of: session.running) { revision += 1 }
        .onChange(of: bench.terminal(project).running) { revision += 1 }
        .sheet(isPresented: $history) { SessionList(project: project) { session = $0; tab = .codex } }
        .sheet(isPresented: $settings) { SettingsView() }
        .sheet(isPresented: $options) { SessionOptions(session: session) }
        .sheet(isPresented: $agents, onDismiss: { revision += 1 }) {
            AgentsEditor(url: project.agentsFile, title: "AGENTS.md", note: "Hinweise für Codex in diesem Projekt: Aufbau, Stil, Befehle, Grenzen. Codex liest sie zu Beginn jeder Sitzung.")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { show(true) } label: {
                Image(systemName: "line.3.horizontal").font(.title2).foregroundStyle(Theme.ink).frame(width: 44, height: 44).contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) { if tab != .codex, session.waiting { Circle().fill(Theme.warning).frame(width: 9, height: 9).offset(x: -6, y: 8) } }
            }.accessibilityLabel(tab != .codex && session.waiting ? "Menü, Codex wartet auf dich" : "Menü").accessibilityIdentifier("menu")
            Spacer(minLength: 0)
            if tab == .codex {
                Button { options = true } label: {
                    VStack(spacing: 1) {
                        Text(session.title.isEmpty ? project.name : session.title).font(.headline).foregroundStyle(Theme.ink)
                        HStack(spacing: 4) { Text(bench.modelName(session)); Image(systemName: "chevron.down").imageScale(.small) }.font(.subheadline).foregroundStyle(Theme.muted)
                    }.lineLimit(1).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Modell und Sitzung einstellen").accessibilityIdentifier("title")
            } else {
                VStack(spacing: 1) { Text(tab.rawValue).font(.headline).foregroundStyle(Theme.ink); Text(project.name).font(.subheadline).foregroundStyle(Theme.muted) }.lineLimit(1).accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            Button { if tab == .codex { session = bench.newSession(in: project) } else { tab = .codex } } label: {
                Image(systemName: tab == .codex ? "square.and.pencil" : "bubble.left").font(.title3).foregroundStyle(Theme.ink).frame(width: 44, height: 44).contentShape(Rectangle())
                    .overlay(alignment: .bottom) { if tab != .codex, session.running { LiveDot() } }
            }.accessibilityLabel(tab == .codex ? "Neue Sitzung" : "Zum Chat").accessibilityIdentifier("right")
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    // MARK: Menu

    private func show(_ open: Bool) {
        if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } // the keyboard would cover half the menu
        withAnimation(.snappy(duration: 0.25)) { menu = open }
    }

    private var drawer: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                if menu {
                    Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { show(false) }.transition(.opacity)
                        .accessibilityLabel("Menü schließen").accessibilityAddTraits(.isButton)
                    ProjectMenu(project: project, tab: tab, session: session,
                                pick: { tab = $0; show(false) }, open: { session = $0; tab = .codex; show(false) },
                                action: { what in
                                    show(false)
                                    switch what { case .projects: dismiss(); case .sessions: history = true; case .agents: agents = true; case .settings: settings = true }
                                })
                        .frame(width: min(340, space.size.width * 0.84)).frame(maxHeight: .infinity)
                        .background(Theme.surface.ignoresSafeArea()).transition(.move(edge: .leading))
                        .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.width < -50 { show(false) } })
                } else {
                    Color.clear.frame(width: 18).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.width > 40 { show(true) } }).accessibilityHidden(true)
                }
            }
        }
    }
}

/// What slides in from the left: the areas of the project and its conversations.
private struct ProjectMenu: View {
    enum Action { case projects, sessions, agents, settings }
    let project: Project
    let tab: ProjectView.Tab
    let session: ChatSession
    let pick: (ProjectView.Tab) -> Void
    let open: (ChatSession) -> Void
    let action: (Action) -> Void
    @Environment(Workbench.self) private var bench
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                PromptMark(size: 38)
                VStack(alignment: .leading, spacing: 1) { Text(project.name).font(Theme.title(22)).foregroundStyle(Theme.ink).lineLimit(1); Text("CodexDEV").font(.footnote).foregroundStyle(Theme.muted) }
            }.padding(.horizontal, 18).padding(.vertical, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(ProjectView.Tab.allCases, id: \.self) { one in
                        row(one.rawValue, one.symbol, chosen: tab == one) { pick(one) } trailing: {
                            if one == .codex { if session.waiting { Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warning).accessibilityLabel("Wartet auf dich") } else if session.running { LiveDot() } }
                        }.accessibilityIdentifier("tab-\(one.rawValue)")
                    }
                    row("AGENTS.md", "doc.badge.gearshape") { action(.agents) } trailing: {}.accessibilityIdentifier("agentsFile")
                    let mine = bench.history.filter { $0.project == project.name }
                    if !mine.isEmpty {
                        Text("Sitzungen").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 4)
                        ForEach(mine.prefix(8)) { info in
                            Button { do { open(try bench.session(info)) } catch { problem = error.localizedDescription } } label: {
                                SessionRow(info: info, showProject: false).padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(info.id == session.threadID && tab == .codex ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }.buttonStyle(.plain)
                        }
                        Button("Alle Sitzungen") { action(.sessions) }.font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent).padding(12)
                    }
                }.padding(.horizontal, 8)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 2) {
                row("Alle Projekte", "square.grid.2x2") { action(.projects) } trailing: {}.accessibilityIdentifier("allProjects")
                row("Einstellungen", "gearshape") { action(.settings) } trailing: {}.accessibilityIdentifier("menuSettings")
            }.padding(8)
        }
        .task { await bench.loadHistory() }
        .problem($problem)
    }

    private func row(_ title: String, _ symbol: String, chosen: Bool = false, _ tap: @escaping () -> Void, @ViewBuilder trailing: () -> some View) -> some View {
        Button(action: tap) {
            HStack(spacing: 14) {
                Image(systemName: symbol).foregroundStyle(chosen ? Theme.accent : Theme.muted).frame(width: 24)
                Text(title).font(.body.weight(chosen ? .semibold : .regular)).foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                trailing()
            }
            .padding(.horizontal, 12).frame(minHeight: 46)
            .background(chosen ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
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
