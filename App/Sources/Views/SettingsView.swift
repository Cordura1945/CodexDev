import SwiftUI

struct SettingsView: View {
    @Environment(Workbench.self) private var bench
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var signOut = false
    @State private var name = ""
    @State private var email = ""
    @State private var token = ""
    @State private var agents = false
    @State private var log: Log?
    struct Log: Identifiable { let id = UUID(); let text: String }

    var body: some View {
        @Bindable var settings = bench.settings
        NavigationStack {
            List {
                Section {
                    if bench.account.status == .signedIn {
                        LabeledContent("Angemeldet als", value: bench.account.identity?.email ?? bench.account.identity?.name ?? "ChatGPT")
                        Link("Nutzung deines Plans ansehen", destination: URL(string: ChatSession.usageLink)!)
                        Button("Abmelden", role: .destructive) { signOut = true }
                        if let message = bench.account.message { Text(message).font(.footnote).foregroundStyle(Theme.warning) }
                    } else { SignInButton().padding(.vertical, 6) }
                } header: { Text("ChatGPT") }

                Section {
                    Button { agents = true } label: { HStack { Text("Anweisungen für alle Projekte").foregroundStyle(Theme.ink); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted) } }
                    Picker("Bestätigungen", selection: $settings.mode) { ForEach(ApprovalMode.allCases) { Text($0.title).tag($0) } }
                } header: { Text("Codex") } footer: { Text(settings.mode.detail + " Gilt für neue Sitzungen.") }

                Section {
                    TextField("Name", text: $name).textContentType(.name)
                    TextField("E-Mail", text: $email).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Sichern") { attempt($problem) { _ = try await Git.call(Folders.documents, "identity", ["name": name, "email": email]) } }.disabled(name.isEmpty || email.isEmpty)
                } header: { Text("Git: wer committet") } footer: { Text("Name und E-Mail stehen öffentlich lesbar in jedem Commit.") }

                Section {
                    TextField("Server", text: $settings.gitHost).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField(settings.hasGitToken ? "Neues Token (eines ist gespeichert)" : "Zugriffstoken", text: $token)
                    Button("Token sichern") { do { try settings.setGitToken(token); token = "" } catch { problem = error.localizedDescription } }.disabled(token.isEmpty)
                    if settings.hasGitToken {
                        Button("Token löschen", role: .destructive) { do { try settings.setGitToken(nil) } catch { problem = error.localizedDescription } }
                        Toggle("Auch Codex und Terminal dürfen es nutzen", isOn: $settings.commandsMayPush)
                    }
                    TextField("Organisation für neue Apps (freiwillig)", text: $settings.buildOwner).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Link("Token bei GitHub anlegen", destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
                } header: { Text("Git: Zugang") } footer: { Text("Lege ein „Fine-grained token“ an. Zum Holen und Senden reicht „Contents“. Zum Bauen braucht es bei „Repository permissions“ auch „Actions“, „Workflows“ und „Administration“ (zum Anlegen neuer Repositorys), jeweils „Read and write“. Bei „Resource owner“ wählst du die Organisation, bei „Repository access“ dann „All repositories“. Das Token liegt im Schlüsselbund dieses iPhones, Codex bekommt es nie zu sehen.") }

                Section("Darstellung") {
                    Picker("Farben", selection: $settings.appearance) { Text("Wie iOS").tag("system"); Text("Hell").tag("light"); Text("Dunkel").tag("dark") }.pickerStyle(.segmented)
                }

                Section {
                    LabeledContent("CodexDEV", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("Codex", value: bench.server.state == .ready ? bench.server.version : state)
                    Button("Codex neu starten") { Task { await bench.restart() } }.disabled(bench.open.contains(where: \.running))
                    Button("Protokoll ansehen") { log = Log(text: (try? String(contentsOf: Folders.log, encoding: .utf8)) ?? "Noch leer.") }
                    NavigationLink("Lizenzen") { LicenseList() }
                    Link("Quelltext", destination: URL(string: "https://github.com/Cordura1945/CodexDev")!)
                } header: { Text("Über") } footer: { Text("Unabhängiges Open-Source-Projekt unter GPL-3.0-or-later, keine App von OpenAI.") }
            }
            .themedList().navigationTitle("Einstellungen").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .task { if let who = try? await Git.call(Folders.documents, "identity") { name = who["name"].string ?? ""; email = who["email"].string ?? "" } }
            .confirmationDialog("Von ChatGPT abmelden?", isPresented: $signOut, titleVisibility: .visible) {
                Button("Abmelden", role: .destructive) { Task { await bench.account.signOut() } }
            } message: { Text("Projekte und Sitzungen bleiben auf dem iPhone.") }
            .sheet(isPresented: $agents) {
                AgentsEditor(url: Folders.codexHome.appendingPathComponent("AGENTS.md"), title: "Für alle Projekte", note: "Zum Beispiel deine bevorzugte Sprache oder dein Stil. Codex liest das zusätzlich zur AGENTS.md eines Projekts, ab der nächsten neuen Sitzung.")
            }
            .sheet(item: $log) { TextSheet(title: "Protokoll", text: $0.text) }
            .problem($problem)
        }
        .preferredColorScheme(settings.colorScheme)
    }
    private var state: String {
        switch bench.server.state { case .failed: "nicht gestartet"; case .starting: "startet"; default: "bereit, sobald nötig" }
    }
}

struct LicenseList: View {
    private var files: [URL] {
        let folder = Bundle.main.bundleURL.appendingPathComponent("Licenses")
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    var body: some View {
        List(files, id: \.self) { url in
            NavigationLink(url.deletingPathExtension().lastPathComponent) {
                ReadOnlyText(text: (try? String(contentsOf: url, encoding: .utf8)) ?? "").background(Theme.canvas).navigationTitle(url.deletingPathExtension().lastPathComponent).navigationBarTitleDisplayMode(.inline)
            }
        }
        .themedList().navigationTitle("Lizenzen")
    }
}
