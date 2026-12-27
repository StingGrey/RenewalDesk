import AppKit
import SwiftUI

// Use system glass on current macOS, including the user's accessibility settings.
// The menu extra itself is an NSMenu, so no rendering graph runs in the agent.
extension View {
    @ViewBuilder func panelGlass(radius: CGFloat, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: radius))
        } else {
            self.background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(RoundedRectangle(cornerRadius: radius).fill(tint ?? .clear))
            }
        }
    }
    @ViewBuilder func glassAction(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent).tint(.blue) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
    @ViewBuilder func glassCircle() -> some View {
        if #available(macOS 26.0, *) {
            self.frame(width: 31, height: 31).contentShape(Circle()).glassEffect(
                .regular, in: .circle)
        } else {
            self.frame(width: 30, height: 30).background(.thinMaterial, in: Circle())
        }
    }
}

struct WindowTint: View {
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var solid
    var body: some View {
        let dark = scheme == .dark
        ZStack {
            if solid {
                Color(nsColor: .windowBackgroundColor)
            } else {
                (dark ? Color(red: 0.145, green: 0.161, blue: 0.196) : Color(red: 0.982, green: 0.987, blue: 0.995))
                RadialGradient(
                    colors: [Color.cyan.opacity(dark ? 0.22 : 0.23), .clear],
                    center: UnitPoint(x: 0.05, y: 0.01), startRadius: 0, endRadius: 380)
                RadialGradient(
                    colors: [Color.indigo.opacity(dark ? 0.25 : 0.18), .clear],
                    center: UnitPoint(x: 0.02, y: 0.95), startRadius: 0, endRadius: 350)
                RadialGradient(
                    colors: [Color.blue.opacity(dark ? 0.14 : 0.10), .clear],
                    center: UnitPoint(x: 0.98, y: 0.01), startRadius: 0, endRadius: 310)
            }
        }.allowsHitTesting(false)
    }
}
