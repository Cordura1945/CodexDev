import SwiftUI

extension View {
    /// Shows `text` as an alert while it is set.
    func problem(_ text: Binding<String?>, title: String = "Das hat nicht geklappt") -> some View {
        alert(title, isPresented: Binding(get: { text.wrappedValue != nil }, set: { if !$0 { text.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(text.wrappedValue ?? "") }
    }

    /// Plain lists on the app's own background.
    func themedList() -> some View { scrollContentBackground(.hidden).background(Theme.canvas) }
}

/// Runs `work` and puts its error into `problem`.
@MainActor
func attempt(_ problem: Binding<String?>, _ work: @escaping @MainActor () async throws -> Void) {
    Task { @MainActor in
        do { try await work() } catch is CancellationError {} catch { problem.wrappedValue = error.localizedDescription }
    }
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: 50).padding(.horizontal, 16)
            .background(Theme.accent.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct QuietButton: ButtonStyle {
    var tint = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 12)
            .background(Theme.raised.opacity(configuration.isPressed ? 0.6 : 1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A small label with a symbol, for settings that can be changed on the spot.
struct Chip: View {
    let text: String
    var symbol: String?
    var tint = Theme.muted
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.footnote.weight(.medium)).foregroundStyle(tint)
        .padding(.horizontal, 10).frame(minHeight: 32)
        .background(Theme.raised, in: Capsule())
        .contentShape(Capsule())
    }
}

/// The lime cursor: something is running.
struct LiveDot: View {
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Capsule().fill(Theme.live).frame(width: 14, height: 5).opacity(dim ? 0.25 : 1)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 0.7).repeatForever()) { dim = true } } }
            .accessibilityLabel("Läuft")
    }
}

struct EmptyHint<Actions: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accent)
            Text(title).font(.headline).foregroundStyle(Theme.ink)
            Text(text).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            actions.padding(.top, 6)
        }
        .padding(28).frame(maxWidth: 420)
    }
}

/// Lines added and removed, as numbers.
struct LineCount: View {
    let added: Int
    let removed: Int
    var body: some View {
        HStack(spacing: 6) {
            if added > 0 { Text("+\(added)").foregroundStyle(Theme.added) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(Theme.danger) }
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) Zeilen neu, \(removed) entfernt")
    }
}
