import SwiftUI

struct ChatView: View {
    let session: ChatSession
    let project: Project
    var editAgents: () -> Void
    @Environment(Workbench.self) private var bench
    @State private var problem: String?
    @State private var atEnd = true
    @State private var loading = false

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if session.entries.isEmpty {
                        if loading { ProgressView("Sitzung wird geladen").frame(maxWidth: .infinity).padding(.top, 80) } else { start }
                    }
                    ForEach(session.entries) { EntryView(entry: $0, project: session.project).equatable() }
                    if session.running, session.entries.last?.phase != .running || session.retrying != nil { working }
                    Color.clear.frame(height: 1).id("end")
                        .onAppear { atEnd = true }.onDisappear { atEnd = false }
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(session.entries.isEmpty ? .top : .bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.entries.last) { if atEnd { scroll.scrollTo("end", anchor: .bottom) } }
            .onChange(of: session.entries.count) { old, new in if atEnd || new == old + 1 && session.sending { withAnimation(.snappy(duration: 0.2)) { scroll.scrollTo("end", anchor: .bottom) } } }
            .overlay(alignment: .bottomTrailing) {
                if !atEnd, !session.entries.isEmpty {
                    Button { withAnimation { scroll.scrollTo("end", anchor: .bottom) } } label: {
                        Image(systemName: "arrow.down").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 44, height: 44)
                            .background(Theme.surface, in: Circle()).overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
                    }
                    .padding(14).accessibilityLabel("Zum Ende")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if !session.plan.isEmpty, session.running { PlanView(steps: session.plan) }
                if let approval = session.approvals.first { ApprovalCard(approval: approval, more: session.approvals.count - 1, session: session).id(approval.id) }
                if let question = session.questions.first { QuestionCard(question: question, session: session).id(question.id) }
                Composer(session: session, project: project)
            }
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
            .frame(maxWidth: 784).frame(maxWidth: .infinity)
            .background(Theme.canvas.shadow(.drop(color: .black.opacity(0.08), radius: 8, y: -2)))
        }
        .background(Theme.canvas)
        .sensoryFeedback(.warning, trigger: session.waiting) { _, now in now }
        .sensoryFeedback(.success, trigger: session.running) { _, now in !now }
        .problem($problem)
        .task(id: session.id) {
            guard session.threadID != nil, !session.attached else { return }
            loading = true
            await bench.attach(session)
            loading = false
        }
    }

    private var working: some View {
        HStack(spacing: 8) {
            LiveDot()
            Text(session.stopping ? "Hält an" : session.waiting ? "Wartet auf dich" : session.retrying.map { "Neuer Versuch: \($0)" } ?? "Arbeitet").font(.subheadline).foregroundStyle(Theme.muted)
        }
        .frame(minHeight: 32)
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 16) {
            PromptMark(size: 40).padding(.top, 24)
            Text("Was soll Codex in „\(project.name)“ tun?").font(.title2.weight(.bold)).foregroundStyle(Theme.ink)
            VStack(spacing: 10) {
                suggestion("Projekt erklären", "text.magnifyingglass", "Lies dieses Projekt und erkläre mir kurz Aufbau, Zweck und die wichtigsten Dateien.")
                suggestion("Fehler suchen", "ladybug", "Suche in diesem Projekt nach echten Fehlern. Nenne mir die wichtigsten mit Datei und Zeile, ohne etwas zu ändern.")
                if FileManager.default.fileExists(atPath: project.agentsFile.path) {
                    card("AGENTS.md bearbeiten", "Diese Hinweise liest Codex bei jeder Sitzung.", "doc.badge.gearshape", editAgents)
                } else {
                    suggestion("AGENTS.md anlegen", "doc.badge.plus", Instructions.writeAgents)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func suggestion(_ title: String, _ symbol: String, _ prompt: String) -> some View {
        card(title, prompt, symbol) { attempt($problem) { try await bench.send(prompt, files: [], to: session) } }
    }
    private func card(_ title: String, _ detail: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text(detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .card(12).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(session.running)
    }
}

struct PlanView: View {
    let steps: [PlanStep]
    @State private var open = false
    var body: some View {
        let done = steps.filter { $0.status == "completed" }.count
        let current = steps.first { $0.status == "inProgress" } ?? steps.first { $0.status != "completed" } ?? steps[steps.count - 1]
        Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("\(done)/\(steps.count)").font(.footnote.monospacedDigit().weight(.bold)).foregroundStyle(Theme.accent)
                    Text(open ? "Plan" : current.text).font(.subheadline).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.down" : "chevron.up").font(.caption.weight(.bold)).foregroundStyle(Theme.muted)
                }
                if open {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: step.status == "completed" ? "checkmark.circle.fill" : step.status == "inProgress" ? "circle.dotted.circle" : "circle")
                                .foregroundStyle(step.status == "completed" ? Theme.added : step.status == "inProgress" ? Theme.accent : Theme.muted).imageScale(.small)
                            Text(step.text).font(.footnote).foregroundStyle(step.status == "completed" ? Theme.muted : Theme.ink).multilineTextAlignment(.leading)
                        }
                    }
                }
            }
            .card(12).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Plan, \(done) von \(steps.count) erledigt. \(current.text)")
    }
}

/// What Codex wants to do, before it does it.
struct ApprovalCard: View {
    let approval: Approval
    let more: Int
    let session: ChatSession
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Theme.warning)
                Text(title).font(.headline).foregroundStyle(Theme.ink)
                Spacer()
                if more > 0 { Text("noch \(more)").font(.caption).foregroundStyle(Theme.muted) }
            }
            if let reason = approval.reason, !reason.isEmpty { Text(reason).font(.subheadline).foregroundStyle(Theme.muted) }
            content
            ForEach(warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.footnote.weight(.medium)).foregroundStyle(Theme.warning)
            }
            Button("Erlauben") { session.answer(approval, "accept") }.buttonStyle(PrimaryButton()).accessibilityIdentifier("approve")
            HStack(spacing: 8) {
                Button("Ablehnen") { session.answer(approval, "decline") }.buttonStyle(QuietButton(tint: Theme.danger))
                // Not offered where one yes should not stand for the next time.
                if warnings.isEmpty { Button("Für diese Sitzung") { session.answer(approval, "acceptForSession") }.buttonStyle(QuietButton()) }
            }
        }
        .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.warning.opacity(0.6), lineWidth: 1.5))
        .sheet(isPresented: $details) { if case .files(let edits) = approval.kind { DiffSheet(title: "Geplante Änderung", files: edits.map { PatchFile($0, in: session.project) }) } }
    }

    private var symbol: String { switch approval.kind { case .command: "terminal"; case .files: "pencil.line"; case .permission: "lock.open" } }
    private var title: String { switch approval.kind { case .command: "Befehl ausführen?"; case .files: "Dateien ändern?"; case .permission: "Mehr Zugriff erlauben?" } }

    @ViewBuilder private var content: some View {
        switch approval.kind {
        case .command(let line, let cwd):
            ScrollView {
                Text(line).font(Theme.mono).foregroundStyle(Theme.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(maxHeight: 150).fixedSize(horizontal: false, vertical: true)
            .background(Theme.code, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if Projects.shown(cwd, in: session.project) != "." { Text("in \(Projects.shown(cwd, in: session.project))").font(.caption).foregroundStyle(Theme.muted) }
        case .files(let edits):
            Button { details = true } label: {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(edits.prefix(5)) { edit in
                        HStack(spacing: 8) {
                            Text(Projects.shown(edit.path, in: session.project)).font(Theme.mono).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                            Text(edit.kind == .add ? "neu" : edit.kind == .delete ? "löschen" : "").font(.caption).foregroundStyle(Theme.muted)
                            Spacer(minLength: 4)
                            LineCount(added: edit.added, removed: edit.removed)
                        }
                    }
                    Text(edits.count > 5 ? "und \(edits.count - 5) weitere, alles ansehen" : "Änderungen ansehen").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.code, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .permission(let text):
            ScrollView { Text(text).font(Theme.mono).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 140).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var warnings: [String] {
        switch approval.kind {
        case .command(let line, _): return Caution.about(line)
        case .files(let edits):
            return edits.contains { !Projects.isInside($0.path, session.project) || $0.movedTo.map { !Projects.isInside($0, session.project) } == true } ? ["Betrifft Dateien außerhalb dieses Projekts."] : []
        case .permission: return []
        }
    }
}

struct QuestionCard: View {
    let question: Question
    let session: ChatSession
    @State private var answers: [String: String] = [:]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(question.items) { item in
                VStack(alignment: .leading, spacing: 8) {
                    if !item.header.isEmpty { Text(item.header).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted) }
                    Text(item.text).font(.headline).foregroundStyle(Theme.ink)
                    ForEach(item.options, id: \.label) { option in
                        Button { answers[item.id] = option.label } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: answers[item.id] == option.label ? "largecircle.fill.circle" : "circle").foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                                    if !option.detail.isEmpty { Text(option.detail).font(.footnote).foregroundStyle(Theme.muted) }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: 40).multilineTextAlignment(.leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    let own = Binding(get: { item.options.contains { $0.label == answers[item.id] } ? "" : answers[item.id] ?? "" }, set: { if !$0.isEmpty || !item.options.contains(where: { $0.label == answers[item.id] }) { answers[item.id] = $0 } })
                    Group { if item.secret { SecureField("Antwort", text: own) } else { TextField(item.options.isEmpty ? "Antwort" : "Eigene Antwort", text: own) } }
                        .padding(10).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            Button("Antworten") { session.answer(question, answers) }.buttonStyle(PrimaryButton())
                .disabled(question.items.contains { (answers[$0.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty })
        }
        .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.accent.opacity(0.6), lineWidth: 1.5))
    }
}
