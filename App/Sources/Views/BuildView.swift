import SwiftUI

/// Turns the project into an IPA, APK or EXE on GitHub's machines.
struct BuildView: View {
    let builder: Builder
    let session: ChatSession
    let revision: Int
    /// Shows the conversation, after a request went to Codex.
    let showChat: () -> Void
    @Environment(Workbench.self) private var bench
    @State private var creating = false
    @State private var settings = false
    @State private var confirm = false
    @State private var problem: String?

    var body: some View {
        @Bindable var builder = builder
        Group {
            if !builder.loaded { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else { list }
        }
        .frame(maxWidth: .infinity).background(Theme.canvas)
        .task(id: revision) { await builder.refresh() }
        .sheet(isPresented: $creating) { NewRepository(builder: builder) }
        .sheet(isPresented: $settings, onDismiss: { Task { await builder.refresh() } }) { SettingsView() }
        .confirmationDialog("Änderungen senden und bauen?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Senden und bauen") { builder.build() }
        } message: { Text("\(builder.changed) geänderte Dateien werden als Commit „Stand für den Build“ festgehalten und an \(builder.repository?.path ?? "GitHub") gesendet.") }
        .problem($builder.problem)
        .problem($problem)
    }

    private var list: some View {
        List {
            if builder.workflows.isEmpty { choose } else {
                if !builder.hasAccess { access } else if builder.repository == nil { connect } else { build }
                if let run = builder.latest { state(run) }
                results
                if builder.runs.count > 1 { history }
            }
        }
        .themedList().refreshable { await builder.refresh() }
    }

    // MARK: Steps before the first build

    private var choose: some View {
        Section {
            ForEach(AppKind.allCases) { kind in
                Button {
                    if builder.canUseTemplate { builder.use(kind) } else { ask(Templates.setUp(kind)) }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: kind.symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 30)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kind.title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                            Text(builder.canUseTemplate ? kind.detail : "Codex richtet den Build als \(kind.result) ein.").font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        Text(kind.result).font(.caption.monospaced().weight(.bold)).foregroundStyle(Theme.muted)
                    }.padding(.vertical, 6).contentShape(Rectangle())
                }.disabled(builder.busy != nil).accessibilityIdentifier("kind-\(kind.rawValue)")
            }
        } header: { Text("Was soll entstehen?").textCase(nil) } footer: {
            Text("Gebaut wird auf GitHub, denn iOS erlaubt keine Compiler. " + (builder.canUseTemplate ? "Du bekommst ein kleines, lauffähiges Projekt, das Codex weiterentwickelt." : "Dieses Projekt hat schon Dateien. Codex passt es an und fragt vorher."))
        }
    }

    private var access: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("GitHub verbinden").font(.headline).foregroundStyle(Theme.ink)
                Text("Zum Bauen braucht CodexDEV ein Zugriffstoken von GitHub. Welche Rechte es haben muss, steht in den Einstellungen unter „Git: Zugang“.").font(.subheadline).foregroundStyle(Theme.muted)
                Button("Einstellungen öffnen") { settings = true }.buttonStyle(PrimaryButton())
            }.padding(.vertical, 6)
        }
    }

    private var connect: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                if let remote = builder.remote {
                    Text("Kein GitHub-Repository").font(.headline).foregroundStyle(Theme.ink)
                    Text("Dieses Projekt gehört zu \(remote). Bauen kann CodexDEV nur auf \(GitHub.host).").font(.subheadline).foregroundStyle(Theme.muted)
                } else {
                    Text("Repository anlegen").font(.headline).foregroundStyle(Theme.ink)
                    Text("Der Code braucht einen Platz auf GitHub. Dort wird er gebaut.").font(.subheadline).foregroundStyle(Theme.muted)
                    Button("Repository anlegen") { creating = true }.buttonStyle(PrimaryButton()).disabled(builder.busy != nil).accessibilityIdentifier("newRepository")
                }
                busy
            }.padding(.vertical, 6)
        }
    }

    private var build: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                if builder.workflows.count > 1 {
                    Picker("Ablauf", selection: Binding(get: { builder.workflow }, set: { builder.workflow = $0; Task { await builder.refresh() } })) { ForEach(builder.workflows, id: \.self) { Text($0).tag($0) } }
                }
                if builder.latest?.active == true, builder.busy == nil {
                    Button { builder.cancel() } label: { Label("Build abbrechen", systemImage: "stop.fill") }.buttonStyle(QuietButton(tint: Theme.danger))
                } else {
                    Button { if builder.changed > 0 { confirm = true } else { builder.build() } } label: { Label("Bauen", systemImage: "hammer.fill") }
                        .buttonStyle(PrimaryButton()).disabled(builder.busy != nil || session.running).accessibilityIdentifier("build")
                }
                busy
                if session.running { Text("Codex arbeitet noch an diesem Projekt.").font(.footnote).foregroundStyle(Theme.muted) }
                if let repo = builder.repository, let url = URL(string: GitHub.web.absoluteString + "/" + repo.path) {
                    Link(destination: url) { Text("\(repo.path) · \(builder.branch)").font(.caption.monospaced()).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle) }
                }
            }.padding(.vertical, 6)
        }
    }

    @ViewBuilder private var busy: some View {
        if let text = builder.busy { HStack(spacing: 8) { LiveDot(); Text(text).font(.footnote).foregroundStyle(Theme.muted) } }
    }

    // MARK: Builds

    private func state(_ run: BuildRun) -> some View {
        Section {
            ForEach(builder.jobs) { job in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        mark(job.status == "completed" ? job.conclusion : nil)
                        Text(job.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    }
                    Text(job.now).font(.footnote).foregroundStyle(job.conclusion == "failure" ? Theme.danger : Theme.muted)
                    if job.status == "in_progress" { ProgressView(value: job.progress).tint(Theme.accent) }
                }.padding(.vertical, 4)
            }
            if builder.jobs.isEmpty { HStack(spacing: 10) { mark(run.active ? nil : run.conclusion); Text(run.active ? "Wartet auf GitHub" : words(run)).foregroundStyle(Theme.muted) } }
            if run.conclusion == "failure" {
                Button { attempt($problem) { let text = try await builder.repairRequest(); ask(text) } } label: { Label("Codex beheben lassen", systemImage: "wrench.and.screwdriver.fill") }
                    .buttonStyle(PrimaryButton()).disabled(builder.busy != nil || session.running).padding(.vertical, 6).accessibilityIdentifier("repair")
            }
            ForEach(builder.files) { file in
                Button { builder.fetch(file) } label: {
                    HStack { Label(file.name, systemImage: "arrow.down.circle.fill"); Spacer(); Text(Int64(file.size), format: .byteCount(style: .file)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }.foregroundStyle(Theme.accent)
                }.disabled(builder.busy != nil).accessibilityIdentifier("fetch")
            }
            if let page = run.page { Link("Auf GitHub ansehen", destination: page).font(.subheadline).foregroundStyle(Theme.accent) }
        } header: { Text("Build \(run.number) · \(run.created.formatted(.relative(presentation: .named)))").textCase(nil) }
    }

    @ViewBuilder private var results: some View {
        if !builder.results.isEmpty {
            Section {
                ForEach(builder.results, id: \.self) { url in
                    ShareLink(item: url) {
                        HStack { Image(systemName: "shippingbox.fill").foregroundStyle(Theme.accent); Text(url.lastPathComponent).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle); Spacer(); Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.accent) }
                    }.accessibilityIdentifier("result-\(url.lastPathComponent)")
                }
            } header: { Text("Fertige Dateien").textCase(nil) } footer: { Text("Im Projektordner „Ergebnisse“. Eine IPA muss vor der Installation signiert werden, zum Beispiel mit AltStore oder Sideloadly.") }
        }
    }

    private var history: some View {
        Section("Frühere Builds") {
            ForEach(builder.runs.dropFirst()) { run in
                let row = HStack(spacing: 10) {
                    mark(run.active ? nil : run.conclusion)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(run.commit.isEmpty ? "Build \(run.number)" : run.commit).font(.subheadline).foregroundStyle(Theme.ink).lineLimit(1)
                        Text("Nr. \(run.number) · \(run.created.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                if let page = run.page { Link(destination: page) { row } } else { row }
            }
        }
    }

    @ViewBuilder private func mark(_ conclusion: String?) -> some View {
        switch conclusion {
        case nil: LiveDot().frame(width: 20)
        case "success": Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.added).frame(width: 20).accessibilityLabel("Erfolgreich")
        case "cancelled", "skipped": Image(systemName: "minus.circle").foregroundStyle(Theme.muted).frame(width: 20).accessibilityLabel("Abgebrochen")
        default: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger).frame(width: 20).accessibilityLabel("Fehlgeschlagen")
        }
    }
    private func words(_ run: BuildRun) -> String { run.succeeded ? "Erfolgreich" : run.conclusion == "cancelled" ? "Abgebrochen" : "Fehlgeschlagen" }

    private func ask(_ text: String) {
        attempt($problem) { showChat(); try await bench.send(text, files: [], to: session) }
    }
}

private struct NewRepository: View {
    let builder: Builder
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var owner = Settings.shared.buildOwner
    @State private var isPrivate = true
    var body: some View {
        NavigationStack {
            List {
                Section { TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("repositoryName") } header: { Text("Name").textCase(nil) }
                Section { TextField("Dein eigenes Konto", text: $owner).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("owner") } header: { Text("Organisation").textCase(nil) } footer: { Text("Leer heißt: in deinem eigenen Konto. Die Vorgabe änderst du in den Einstellungen.") }
                Section { Toggle("Privat", isOn: $isPrivate) } footer: {
                    Text(isPrivate ? "Nur du siehst den Code. Private Builds verbrauchen dein monatliches Freikontingent bei GitHub, Mac-Builds für iPhone-Apps am schnellsten." : "Jeder kann den Code sehen. Dafür sind die Builds kostenlos.")
                }
            }
            .themedList().navigationTitle("Neues Repository").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Anlegen") { builder.createRepository(name, owner: owner, isPrivate: isPrivate); dismiss() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("createRepository")
                }
            }
            .onAppear { if name.isEmpty { name = Repository.name(for: builder.project.name) } }
        }.presentationDetents([.medium, .large])
    }
}
