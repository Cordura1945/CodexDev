import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

extension Color {
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

/// CodexDEV's look: cool graphite, cobalt for what can be tapped, and lime only for what is running right now.
enum Theme {
    static let canvas = Color.adaptive(light: 0xF5F7FB, dark: 0x0D1017)
    static let surface = Color.adaptive(light: 0xFFFFFF, dark: 0x161B25)
    static let raised = Color.adaptive(light: 0xE9EDF5, dark: 0x212836)
    static let code = Color.adaptive(light: 0xF0F3F9, dark: 0x11151E)
    static let line = Color.adaptive(light: 0xDCE2EC, dark: 0x2A3242)
    static let ink = Color.adaptive(light: 0x121722, dark: 0xEAF0FA)
    static let muted = Color.adaptive(light: 0x5B6577, dark: 0x97A3B8)
    static let accent = Color.adaptive(light: 0x2B55E0, dark: 0x8AABFF)
    static let onAccent = Color.adaptive(light: 0xFFFFFF, dark: 0x0B1330)
    /// The cursor in the app icon.
    static let live = Color.adaptive(light: 0x5F9A00, dark: 0xC4F34A)
    static let warning = Color.adaptive(light: 0x9A5B00, dark: 0xFFC46B)
    static let danger = Color.adaptive(light: 0xC4293A, dark: 0xFF8089)
    static let added = Color.adaptive(light: 0x14783F, dark: 0x67D98F)

    static let mono = Font.system(.footnote, design: .monospaced)
}

extension View {
    func card(_ padding: CGFloat = 14) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// The prompt mark from the app icon, drawn so that it stays sharp and follows light and dark.
struct PromptMark: View {
    var size: CGFloat = 28
    var blinking = false
    @State private var off = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        HStack(alignment: .bottom, spacing: size * 0.1) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: size * 0.42, y: size * 0.4))
                p.addLine(to: CGPoint(x: 0, y: size * 0.8))
            }
            .stroke(Theme.accent, style: StrokeStyle(lineWidth: size * 0.17, lineCap: .round, lineJoin: .round))
            .frame(width: size * 0.42, height: size * 0.8)
            Capsule().fill(Theme.live).frame(width: size * 0.42, height: size * 0.17).opacity(off ? 0.15 : 1)
        }
        .padding(size * 0.09)
        .onAppear {
            guard blinking, !still else { return }
            withAnimation(.easeInOut(duration: 0.6).repeatForever()) { off = true }
        }
        .accessibilityHidden(true)
    }
}
