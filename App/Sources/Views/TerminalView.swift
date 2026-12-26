import SwiftUI

struct TerminalView: View {
    let terminal: Terminal
    let codexWorks: Bool
    @FocusState private var focused: Bool
    @State private var back = 0
    private let keys = ["|", "/", "-", "~", "*", "\"", "'", ">", "&", ";", "$"]

    var body: some View {
        @Bindable var terminal = terminal
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if terminal.runs.isEmpty {
                        EmptyHint(symbol: "terminal", title: "Terminal", text: "Dieselbe Shell und dieselben Befehle, die auch Codex benutzt: git, rg, sed, awk, node, curl und viele mehr.") {}.frame(maxWidth: .infinity)
                    }
                    ForEach(terminal.runs) { run in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(run.folder == "." ? "›" : run.folder + " ›").foregroundStyle(Theme.accent).fontWeight(.bold)
                                Text(run.line).foregroundStyle(Theme.ink)
                                Spacer(minLength: 0)
                                if run.status == nil { LiveDot() } else if let s = run.status, s != 0 { Text("\(s)").foregroundStyle(Theme.danger).accessibilityLabel("Status \(s)") }
                            }
                            if !run.output.isEmpty {
                                Text(String(run.output.suffix(12_000)).trimmingCharacters(in: .newlines)).foregroundStyle(Theme.muted).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .font(.system(size: 13, design: .monospaced))
                        .contextMenu {
                            Button { UIPasteboard.general.string = run.output } label: { Label("Ausgabe kopieren", systemImage: "doc.on.doc") }
                            Button { terminal.input = run.line; focused = true } label: { Label("Noch einmal", systemImage: "arrow.clockwise") }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: terminal.runs.last?.output) { scroll.scrollTo("end", anchor: .bottom) }
            .onChange(of: terminal.runs.count) { scroll.scrollTo("end", anchor: .bottom) }
        }
        .background(Theme.canvas)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if codexWorks, terminal.running { Text("Codex arbeitet gerade. Befehle laufen nacheinander.").font(.caption).foregroundStyle(Theme.muted) }
                if focused {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            key("chevron.up", "Vorheriger Befehl") { recall(1) }
                            key("chevron.down", "Nächster Befehl") { recall(-1) }
                            ForEach(keys, id: \.self) { k in
                                Button(k) { terminal.input += k }.font(.system(size: 16, design: .monospaced)).foregroundStyle(Theme.ink).frame(width: 38, height: 36).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    Text("›").font(.system(size: 18, weight: .bold, design: .monospaced)).foregroundStyle(Theme.accent)
                    TextField("Befehl", text: $terminal.input).font(.system(size: 15, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable).submitLabel(.go)
                        .focused($focused).onSubmit { run() }.accessibilityIdentifier("command")
                    if terminal.running {
                        Button { terminal.stop() } label: { Image(systemName: "stop.fill").foregroundStyle(Theme.danger).frame(width: 40, height: 40) }.accessibilityLabel("Anhalten")
                    } else if !terminal.runs.isEmpty, terminal.input.isEmpty {
                        Button { terminal.clear() } label: { Image(systemName: "eraser").foregroundStyle(Theme.muted).frame(width: 40, height: 40) }.accessibilityLabel("Leeren")
                    } else {
                        Button { run() } label: { Image(systemName: "return").foregroundStyle(Theme.accent).frame(width: 40, height: 40) }.accessibilityLabel("Ausführen").disabled(terminal.input.isEmpty)
                    }
                }
                .padding(.leading, 12).padding(.trailing, 4).frame(minHeight: 48)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            }
            .padding(12).background(Theme.canvas)
        }
    }
    private func run() { back = 0; terminal.submit(); DispatchQueue.main.async { focused = true } }
    private func recall(_ step: Int) {
        back = min(terminal.history.count, max(0, back + step))
        terminal.input = back == 0 ? "" : terminal.history[terminal.history.count - back]
    }
    private func key(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).foregroundStyle(Theme.ink).frame(width: 38, height: 36).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8)) }.accessibilityLabel(label)
    }
}
