import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @State private var bench: Workbench
    @Environment(\.scenePhase) private var phase
    @AppStorage("welcomed") private var welcomed = false
    init(bench: Workbench) { _bench = State(initialValue: bench) }
    var body: some View {
        Group { if welcomed || bench.account.status == .signedIn { HomeView() } else { WelcomeView { welcomed = true } } }
            .environment(bench).tint(Theme.accent).preferredColorScheme(bench.settings.colorScheme)
            .onChange(of: phase) { _, now in if now == .active { bench.account.becameActive(); bench.reloadProjects() } }
            .onChange(of: bench.account.status) { _, now in if now == .signedIn { welcomed = true } }
    }
}

struct WelcomeView: View {
    let skip: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                PromptMark(size: 104, blinking: true).padding(.top, 48)
                VStack(alignment: .leading, spacing: 10) {
                    Text("CodexDEV").font(Theme.title(40)).foregroundStyle(Theme.ink)
                    Text("Der Coding-Agent Codex, direkt auf deinem iPhone.").font(.title3).foregroundStyle(Theme.muted)
                }
                VStack(alignment: .leading, spacing: 16) {
                    point("folder", "Deine Projekte liegen auf dem Gerät. Codex liest und ändert sie hier.")
                    point("hand.raised", "Vor Befehlen und Änderungen fragt Codex dich, bis du es anders einstellst.")
                    point("arrow.triangle.branch", "Diffs, Terminal und Git sind eingebaut.")
                }
                SignInButton()
                Button("Erst einmal umsehen", action: skip).buttonStyle(QuietButton()).accessibilityIdentifier("skip")
                Text("Unabhängiges Open-Source-Projekt, keine App von OpenAI.").font(.footnote).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 26).padding(.bottom, 30).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
    }
    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 24)
            Text(text).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SignInButton: View {
    @Environment(Workbench.self) private var bench
    var body: some View {
        let account = bench.account
        VStack(alignment: .leading, spacing: 10) {
            if account.status == .signingIn {
                HStack { ProgressView(); Text("Anmeldung läuft im Browser").foregroundStyle(Theme.muted); Spacer(); Button("Abbrechen") { account.cancelSignIn() } }.frame(minHeight: 50)
            } else {
                Button("Mit ChatGPT anmelden") { Task { await account.signIn() } }.buttonStyle(PrimaryButton()).accessibilityIdentifier("signIn")
            }
            Text("Codex nutzt das Kontingent deines ChatGPT-Plans. CodexDEV sieht dein Passwort nicht und rechnet nie über einen API-Schlüssel ab.").font(.footnote).foregroundStyle(Theme.muted)
            if let message = account.message { Label(message, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.danger) }
        }
    }
}

struct Place: Hashable {
    let project: Project
    let session: ChatSession
    static func == (a: Place, b: Place) -> Bool { a.project.id == b.project.id && a.session === b.session }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(session)) }
}

struct HomeView: View {
    /// The project that was open last. The app starts in its chat.
    @AppStorage("lastProject") private var last = ""
    @State private var started = false
    @Environment(Workbench.self) private var bench
    @State private var path: [Place] = []
    @State private var settings = false
    @State private var allSessions = false
    @State private var creating = false
    @State private var cloning = false
    @State private var importing = false
    @State private var renaming: Project?
    @State private var deleting: Project?
    @State private var name = ""
    @State private var problem: String?
    @State private var busy: String?

    var body: some View {
        @Bindable var bench = bench
        NavigationStack(path: $path) {
            List {
                if bench.account.status != .signedIn {
                    Section { VStack(alignment: .leading, spacing: 12) { Text("Für Codex brauchst du die Anmeldung").font(.headline).foregroundStyle(Theme.ink); SignInButton() }.padding(.vertical, 6) }.listRowBackground(Theme.surface)
                }
                if let busy { Section { HStack(spacing: 10) { LiveDot(); Text(busy).foregroundStyle(Theme.muted) } }.listRowBackground(Theme.surface) }
                Section("Projekte") {
                    ForEach(bench.projects) { project in
                        Button { enter(project) } label: { row(project) }
                            .contextMenu {
                                Button { name = project.name; renaming = project } label: { Label("Umbenennen", systemImage: "pencil") }
                                Button(role: .destructive) { deleting = project } label: { Label("Löschen", systemImage: "trash") }
                            }
                            .swipeActions { Button { deleting = project } label: { Label("Löschen", systemImage: "trash") }.tint(Theme.danger) }
                            .accessibilityIdentifier("project-\(project.name)")
                    }
                    if bench.projects.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Lege ein Projekt an oder hole eines von GitHub. Du findest die Ordner auch in der Dateien-App unter „CodexDEV“.").font(.subheadline).foregroundStyle(Theme.muted)
                            Button("Neues Projekt") { creating = true }.buttonStyle(QuietButton())
                            Button("Von GitHub klonen") { cloning = true }.buttonStyle(QuietButton())
                        }.padding(.vertical, 6)
                    }
                }.listRowBackground(Theme.surface)
                if !bench.history.isEmpty {
                    Section("Zuletzt") {
                        ForEach(bench.history.prefix(5)) { info in Button { open(info) } label: { SessionRow(info: info, showProject: true) } }
                        if bench.history.count > 5 { Button("Alle Sitzungen") { allSessions = true }.foregroundStyle(Theme.accent) }
                    }.listRowBackground(Theme.surface)
                }
            }
            .themedList()
            .navigationTitle("CodexDEV")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Einstellungen").accessibilityIdentifier("settings") }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { creating = true } label: { Label("Neues Projekt", systemImage: "folder.badge.plus") }
                        Button { cloning = true } label: { Label("Von GitHub oder per https klonen", systemImage: "arrow.down.circle") }
                        Button { importing = true } label: { Label("Ordner importieren", systemImage: "square.and.arrow.down") }
                    } label: { Image(systemName: "plus") }.accessibilityLabel("Projekt hinzufügen").accessibilityIdentifier("add")
                }
            }
            .navigationDestination(for: Place.self) { place in
                ProjectView(project: place.project, session: place.session)
            }
            .refreshable { bench.reloadProjects(); await bench.loadHistory() }
        }
        .task {
            bench.reloadProjects()
            if !started, path.isEmpty, let project = bench.projects.first(where: { $0.name == last }) { enter(project) }
            started = true
            await bench.loadHistory()
        }
        .onChange(of: path) { last = path.first?.project.name ?? ""; if path.isEmpty { bench.reloadProjects(); Task { await bench.loadHistory() } } }
        .sheet(isPresented: $settings) { SettingsView() }
        .sheet(isPresented: $creating) { NewProject { enter($0) } }
        .sheet(isPresented: $cloning) { CloneProject { enter($0) } }
        .sheet(isPresented: $allSessions) { SessionList(project: nil) { show($0) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            attempt($problem) {
                busy = "Ordner wird kopiert"
                defer { busy = nil }
                let new = try await Projects.importFolder(try result.get())
                bench.reloadProjects()
                enter(new)
            }
        }
        .alert("Projekt umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { project in
            TextField("Name", text: $name)
            Button("OK") { let new = name; attempt($problem) { _ = try Projects.rename(project, to: new); bench.forget(project: project) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in Text("Bisherige Sitzungen dieses Projekts bleiben gespeichert, gehören aber zum alten Namen.") }
        .confirmationDialog("„\(deleting?.name ?? "")“ löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { project in
            Button("Projekt löschen", role: .destructive) { attempt($problem) { bench.forget(project: project); try Projects.delete(project); bench.reloadProjects() } }
        } message: { _ in Text("Der Ordner mit allen Dateien wird endgültig gelöscht, auch Commits, die du nicht gesendet hast.") }
        .problem($problem)
        .problem($bench.problem)
    }

    private func row(_ project: Project) -> some View {
        let live = bench.open.filter { $0.project == project.folder }
        return HStack(spacing: 14) {
            Text(String(project.name.prefix(1)).uppercased()).font(.headline.monospaced()).foregroundStyle(Theme.accent)
                .frame(width: 40, height: 40).background(Theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name).font(.body.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text([project.isRepository ? "Git" : nil, project.changed?.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
            if live.contains(where: \.waiting) { Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warning).accessibilityLabel("Wartet auf dich") } else if live.contains(where: \.running) { LiveDot() }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
    private func open(_ info: SessionInfo) { do { show(try bench.session(info)) } catch { problem = error.localizedDescription } }
    private func show(_ session: ChatSession) {
        guard let project = bench.projects.first(where: { $0.folder == session.project }) else { return }
        path = [Place(project: project, session: session)]
    }
    private func enter(_ project: Project) { path = [Place(project: project, session: bench.currentSession(in: project))] }
}

struct NewProject: View {
    let done: (Project) -> Void
    @Environment(Workbench.self) private var bench
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var git = true
    @State private var problem: String?
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            List {
                Section { TextField("Name", text: $name).focused($focused).autocorrectionDisabled().accessibilityIdentifier("name") }
                Section { Toggle("Git-Repository anlegen", isOn: $git) } footer: { Text("Empfohlen: So kannst du Änderungen von Codex ansehen und zurücknehmen.") }
            }
            .themedList().navigationTitle("Neues Projekt").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Anlegen") { attempt($problem) { let new = try await Projects.create(name, git: git); bench.reloadProjects(); dismiss(); done(new) } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("create")
                }
            }
            .problem($problem).onAppear { focused = true }
        }.presentationDetents([.medium])
    }
}

struct CloneProject: View {
    let done: (Project) -> Void
    @Environment(Workbench.self) private var bench
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?
    var body: some View {
        NavigationStack {
            List {
                Section { TextField("name/projekt oder https-Adresse", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).accessibilityIdentifier("address") }
                footer: { Text(bench.settings.hasGitToken ? "Dein Zugang für \(bench.settings.gitHost) wird benutzt." : "Für private Repositorys trägst du in den Einstellungen unter Git einen Zugang ein.") }
                Section { TextField("Ordnername (freiwillig)", text: $name).autocorrectionDisabled() }
                if busy { HStack(spacing: 10) { ProgressView(); Text("Wird geklont").foregroundStyle(Theme.muted) } }
            }
            .themedList().navigationTitle("Repository klonen").navigationBarTitleDisplayMode(.inline).interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Klonen") {
                        busy = true
                        attempt($problem) { defer { busy = false }; let new = try await Projects.clone(address, name: name); bench.reloadProjects(); dismiss(); done(new) }
                    }.disabled(busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .problem($problem)
        }.presentationDetents([.medium, .large])
    }
}
