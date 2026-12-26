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

/// CodexDEV's look: warm dark brown and paper, cream for text, and copper for what can be tapped.
enum Theme {
    static let canvas = Color.adaptive(light: 0xF7F2EB, dark: 0x1D1B19)
    static let surface = Color.adaptive(light: 0xFFFDF9, dark: 0x282523)
    static let raised = Color.adaptive(light: 0xECE4D9, dark: 0x35312E)
    static let code = Color.adaptive(light: 0xF2EBE1, dark: 0x171513)
    static let line = Color.adaptive(light: 0xDFD5C7, dark: 0x413C38)
    static let ink = Color.adaptive(light: 0x2A201A, dark: 0xF5EEE5)
    static let muted = Color.adaptive(light: 0x6F6358, dark: 0xA89F96)
    static let accent = Color.adaptive(light: 0x94501F, dark: 0xE5A273)
    static let onAccent = Color.adaptive(light: 0xFFFAF4, dark: 0x2B170A)
    /// The ring of the mark.
    static let beige = Color.adaptive(light: 0xB89572, dark: 0xE7CDB2)
    /// Something is running right now.
    static let live = Color.adaptive(light: 0xC06A2C, dark: 0xF0AE7C)
    static let warning = Color.adaptive(light: 0x8A5A00, dark: 0xF2C66D)
    static let danger = Color.adaptive(light: 0xB3312C, dark: 0xFF9087)
    static let added = Color.adaptive(light: 0x3F7332, dark: 0x9BCF86)

    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .serif) }
    static let mono = Font.system(.footnote, design: .monospaced)
}

extension View {
    func card(_ padding: CGFloat = 14) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// The outline of eight overlapping circles, as in the app icon (scripts/make_icon.py).
struct WaveRing: Shape {
    /// The distance from the centre, for a ring of size 1.
    private static func radius(_ angle: Double) -> Double {
        let distance = 0.64, circle = 0.36
        let part: Double = 2 * Double.pi / 8
        let a: Double = (angle + part / 2).truncatingRemainder(dividingBy: part) - part / 2
        let across: Double = distance * sin(a)
        return distance * cos(a) + (circle * circle - across * across).squareRoot()
    }
    func path(in rect: CGRect) -> Path {
        let size: Double = Double(min(rect.width, rect.height)) / 2
        let points: [CGPoint] = (0..<360).map { (i: Int) -> CGPoint in
            let angle: Double = Double(i) * Double.pi / 180
            let turned: Double = angle + 11 * Double.pi / 180
            let radius: Double = Self.radius(angle) * size
            return CGPoint(x: Double(rect.midX) + radius * cos(turned), y: Double(rect.midY) + radius * sin(turned))
        }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }
}

/// The mark from the app icon, drawn so that it stays sharp and follows light and dark.
struct PromptMark: View {
    var size: CGFloat = 28
    var blinking = false
    @State private var off = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let copper = LinearGradient(colors: [Color(uiColor: UIColor(hex: 0xEDA873)), Color(uiColor: UIColor(hex: 0xA95F32))], startPoint: .top, endPoint: .bottom)
        let beige = LinearGradient(colors: [Theme.beige, Theme.beige.opacity(0.82)], startPoint: .topLeading, endPoint: .bottomTrailing)
        ZStack {
            WaveRing().stroke(beige, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round, lineJoin: .round)).padding(size * 0.04)
            Path { p in
                p.move(to: CGPoint(x: size * 0.345, y: size * 0.36))
                p.addLine(to: CGPoint(x: size * 0.475, y: size * 0.5))
                p.addLine(to: CGPoint(x: size * 0.345, y: size * 0.64))
            }.stroke(copper, style: StrokeStyle(lineWidth: size * 0.08, lineCap: .round, lineJoin: .round))
            Capsule().fill(copper).frame(width: size * 0.21, height: size * 0.07).position(x: size * 0.645, y: size * 0.625).opacity(off ? 0.2 : 1)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: size * 0.03, y: size * 0.025)
        .onAppear {
            guard blinking, !still else { return }
            withAnimation(.easeInOut(duration: 0.6).repeatForever()) { off = true }
        }
        .accessibilityHidden(true)
    }
}
