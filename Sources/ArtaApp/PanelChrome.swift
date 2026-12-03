import SwiftUI

// MARK: - Shared panel chrome
//
// The controls the RTA introduced, shared so FR and IR look and behave the
// same: pill buttons, menus and toggles along the top bar, and a rail of icon
// buttons down the right for the main actions.

/// The rounded pill every top-bar control sits in. Teal edge when `active`.
struct Pill: ViewModifier {
    var active = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(active ? Theme.teal.opacity(0.14) : RTAStyle.chromeRaised))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(active ? Theme.teal.opacity(0.55) : RTAStyle.hairline, lineWidth: 1))
    }
}

/// "Title: value ⌄": a menu of choices in a pill.
struct PillMenu<V: Hashable, Options: View>: View {
    @Environment(\.rtaOffscreen) private var offscreen
    let title: String
    let value: String
    @Binding var selection: V
    @ViewBuilder let options: () -> Options

    var body: some View {
        if offscreen {
            // ImageRenderer can't draw AppKit menus: a drawn stand-in for previews.
            HStack(spacing: 6) {
                Text("\(title): \(value)")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(RTAStyle.small)
            .foregroundColor(RTAStyle.text)
            .fixedSize()
            .modifier(Pill())
        } else {
            menu
        }
    }

    private var menu: some View {
        Menu {
            Picker(title, selection: $selection) { options() }
                .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Text("\(title): \(value)")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(RTAStyle.small)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .modifier(Pill())
    }
}

/// An on/off pill: teal text and edge when on.
struct PillToggle: View {
    let title: String
    var icon: String? = nil
    @Binding var isOn: Bool
    var enabled = true

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                Text(title)
            }
            .font(RTAStyle.small)
            .foregroundColor(isOn ? Theme.tealSoft : RTAStyle.text)
            .modifier(Pill(active: isOn))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// A one-shot action in a pill.
struct PillButton: View {
    let title: String
    var icon: String? = nil
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                if !title.isEmpty { Text(title) }
            }
            .font(RTAStyle.small)
            .foregroundColor(RTAStyle.text)
            .modifier(Pill())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// Small-caps label for a group of controls ("TRIAL DELAY", "GAIN").
struct BarLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .semibold))
            .tracking(1.0)
            .foregroundColor(RTAStyle.dim)
    }
}

/// A big icon button for the right-hand rail.
struct RailButton: View {
    let icon: String
    let label: String
    let active: Bool
    var enabled = true
    var shortcut: KeyEquivalent? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let button = Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 16, weight: .regular))
                Text(label).font(.system(size: 9, weight: .medium)).lineLimit(1)
            }
            .foregroundColor(active ? Theme.tealSoft : (enabled ? RTAStyle.text : RTAStyle.dim.opacity(0.6)))
            .frame(width: 54, height: 46)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(active ? Theme.teal.opacity(0.12)
                      : (hovering && enabled ? Color.white.opacity(0.06) : .clear)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(active ? Theme.teal.opacity(0.40) : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }

        if let shortcut {
            button.keyboardShortcut(shortcut, modifiers: [])
        } else {
            button
        }
    }
}

/// The rail container: icon buttons top to bottom on the panel colour.
struct IconRail<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 4) { content() }
            .padding(.top, 10)
            .padding(.bottom, 10)
            .frame(width: 64)
            .frame(maxHeight: .infinity)
            .background(RTAStyle.chrome)
    }
}

/// One-pixel separators in the panel's hairline colour.
struct HairlineH: View {
    var body: some View { Rectangle().fill(RTAStyle.hairline).frame(height: 1) }
}
struct HairlineV: View {
    var body: some View { Rectangle().fill(RTAStyle.hairline).frame(width: 1) }
}
