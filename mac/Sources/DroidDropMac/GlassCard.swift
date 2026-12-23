import AppKit
import SwiftUI

/// A window whose glass is drawn as in the app that's in front. DroidDrop never is, and macOS makes glass flat and
/// frosted in the others. Without these two (they're Apple's own names) that's all that changes.
final class GlassPanel: NSPanel {
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
}

/// Which of macOS's own two kinds of glass.
enum GlassKind: String, CaseIterable {
    /// Blurs what's behind it, like macOS's notifications.
    case regular
    /// Hardly blurs, so what's behind it shows.
    case clear
}

extension View {
    /// A card of macOS's own Liquid Glass. A blurred one before macOS 26.
    @ViewBuilder
    func glassCard(_ kind: GlassKind, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if kind == .clear {
                self
                    .foregroundStyle(.white)
                    // Clear glass hardly dims what's behind it. This also makes the whole card take clicks and swipes.
                    .background(shape.fill(Color.black.opacity(0.12)))
                    .glassEffect(.clear, in: shape)
                    .contentShape(shape)
                    .environment(\.colorScheme, .dark)
                    .environment(\.controlActiveState, .key)
            } else {
                self
                    .background(shape.fill(Color.primary.opacity(0.02))) // for clicks and swipes
                    .glassEffect(.regular, in: shape)
                    .contentShape(shape)
                    .environment(\.controlActiveState, .key)
            }
        } else { self.blurredCard(shape) }
        #else
        self.blurredCard(shape)
        #endif
    }

    private func blurredCard(_ shape: RoundedRectangle) -> some View {
        self.background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
            .shadow(color: .black.opacity(0.22), radius: 9, y: 3)
    }

    /// For text on clear glass, so it stands out from whatever is behind it.
    func onGlass(_ kind: GlassKind) -> some View {
        let on = LiquidGlass.isAvailable && kind == .clear
        return self.shadow(color: .black.opacity(on ? 0.5 : 0), radius: 1, y: 0.5)
            .shadow(color: .black.opacity(on ? 0.35 : 0), radius: 5, y: 1)
    }

    /// The look of a button on such a card: glass that reacts to the pointer and to a click.
    @ViewBuilder
    func glassCardButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.background(Capsule().fill(Color.primary.opacity(0.12))).glassEffect(.clear.interactive(), in: Capsule()).contentShape(Capsule())
        } else { self.filledButton() }
        #else
        self.filledButton()
        #endif
    }

    private func filledButton() -> some View {
        self.background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous)).contentShape(Rectangle())
    }
}
