import SwiftUI

// MARK: - smARTA theme
//
// One palette for the whole app (v5 look, 3 Dec 2026). Direction from
// Highlander's references: Sonible smart:reverb 2 for the dashboard (blue-black
// panels, a teal glow on the edges, violet as the second colour, light clean
// type) and Slate Digital for the traces (a bright line with a soft glow and a
// see-through fill under it).
//
// Roles, so colour always means the same thing:
//   teal       the live / current measurement, and anything "on" or "good"
//   reference  white: a stored reference you line something up against
//   violet     the answer: the vector sum, and second-axis data
//   warn       amber: getting close to a limit, targets
//   hot        red-pink: over a limit, clipping, destructive actions
//
// `RTAStyle` and `PlotStyle` keep their names and read from here, so every tab
// follows this file.

enum Theme {
    // Surfaces, darkest to lightest. A blue-black, never neutral grey.
    static let void = Color(hex: 0x05080B)          // window background
    static let well = Color(hex: 0x080D11)          // plot wells
    static let panel = Color(hex: 0x0C1216)         // side panels, toolbars
    static let panelRaised = Color(hex: 0x131B21)   // chips, buttons, cards
    static let panelHover = Color(hex: 0x1A252C)

    // Ink
    static let ink = Color(hex: 0xE4EDF1)
    static let inkDim = Color(hex: 0x7C8B93)
    static let inkFaint = Color(hex: 0x4A5860)

    // Signal colours
    static let teal = Color(hex: 0x3FE3C4)
    static let tealSoft = Color(hex: 0x7DEFD9)      // text on dark, readouts
    static let tealDeep = Color(hex: 0x127A6B)
    static let violet = Color(hex: 0xA27DFF)
    static let reference = Color(hex: 0xF2F9FF)
    static let warn = Color(hex: 0xFFB54A)
    static let hot = Color(hex: 0xFF5270)

    // Lines
    static let hairline = teal.opacity(0.10)
    static let grid = Color(hex: 0x8FD8D0).opacity(0.065)
    static let gridStrong = Color(hex: 0x8FD8D0).opacity(0.15)
    static let edge = teal.opacity(0.16)

    /// The glowing bezel: teal on the left fading to violet on the right.
    static let bezel = LinearGradient(
        colors: [teal.opacity(0.55), teal.opacity(0.18), violet.opacity(0.40)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    // Type. SF throughout; big numbers light, labels small caps with tracking.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light).monospacedDigit()
    }
    static let label = Font.system(size: 9.5, weight: .semibold)
    static let body = Font.system(size: 11.5, weight: .regular)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - Glow

/// Slate-style glowing lines for Canvas drawing, without a blur filter: two
/// wide, faint strokes under the sharp one. Close to a real bloom on a dark
/// well, and cheap enough to run on every RTA frame.
enum Glow {
    static func stroke(_ ctx: GraphicsContext, _ path: Path, color: Color,
                       width: CGFloat = 1.5, intensity: Double = 1, dash: [CGFloat] = []) {
        let round = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash)
        var wide = round, mid = round
        wide.lineWidth = width + 7
        mid.lineWidth = width + 3
        ctx.stroke(path, with: .color(color.opacity(0.07 * intensity)), style: wide)
        ctx.stroke(path, with: .color(color.opacity(0.16 * intensity)), style: mid)
        ctx.stroke(path, with: .color(color), style: round)
    }

    /// A see-through fill under a trace: strong at the line, gone at the floor.
    static func fill(_ ctx: GraphicsContext, _ path: Path, color: Color, in rect: CGRect,
                     top: Double = 0.30, bottom: Double = 0.02) {
        ctx.fill(path, with: .linearGradient(
            Gradient(colors: [color.opacity(top), color.opacity(bottom)]),
            startPoint: CGPoint(x: rect.midX, y: rect.minY),
            endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
    }
}

// MARK: - Panels and controls

private struct SmartaFramedKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// False inside a panel that already draws the frame (FR, IR), so a plot
    /// doesn't get a second rounded edge inside the first.
    var smartaFramed: Bool {
        get { self[SmartaFramedKey.self] }
        set { self[SmartaFramedKey.self] = newValue }
    }
}

/// A dark panel with the glowing bezel edge. The glow sits on a static
/// background shape, so it isn't re-rendered when live content redraws.
struct SmartaPanel: ViewModifier {
    @Environment(\.smartaFramed) private var framed
    let radius: CGFloat
    let fill: Color
    let glow: Bool

    func body(content: Content) -> some View {
        if framed {
            content
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(fill)
                        .shadow(color: glow ? Theme.teal.opacity(0.10) : .clear, radius: 12)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Theme.bezel, lineWidth: 1)
                        .opacity(glow ? 0.9 : 0.45)
                )
        } else {
            content.background(fill)
        }
    }
}

extension View {
    func smartaPanel(radius: CGFloat = 10, fill: Color = Theme.well, glow: Bool = true) -> some View {
        modifier(SmartaPanel(radius: radius, fill: fill, glow: glow))
    }
}

/// Pill chips for toolbars: raised panel, teal edge and text when active.
struct ChipStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body)
            .foregroundColor(active ? Theme.tealSoft : Theme.ink)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(
                Capsule().fill(active ? Theme.teal.opacity(0.14)
                               : (configuration.isPressed ? Theme.panelHover : Theme.panelRaised))
            )
            .overlay(Capsule().strokeBorder(active ? Theme.teal.opacity(0.55) : Theme.edge, lineWidth: 1))
    }
}
