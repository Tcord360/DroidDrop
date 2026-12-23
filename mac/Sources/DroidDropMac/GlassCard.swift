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

/// Only around the card, because it would show through the glass.
private struct CardShadow: View {
    let shape: RoundedRectangle

    var body: some View {
        ZStack {
            shape.fill(.black).shadow(color: .black.opacity(0.17), radius: 12, y: 4)
            shape.fill(.black).blendMode(.destinationOut)
        }
        .compositingGroup()
        .allowsHitTesting(false)
    }
}

extension View {
    /// The round close button at a card's corner.
    @ViewBuilder
    func glassCloseButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { self.glassEffect(.regular, in: Circle()).contentShape(Circle()) } else { self.materialCircle() }
        #else
        self.materialCircle()
        #endif
    }

    private func materialCircle() -> some View {
        self.background(.regularMaterial, in: Circle()).overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
    }

    /// A card of macOS's own Liquid Glass. A blurred one before macOS 26.
    @ViewBuilder
    func glassCard(_ kind: GlassKind, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if kind == .clear {
                self
                    .foregroundStyle(.white)
                    // Clear glass hardly dims what's behind it, so white text on a white page needs this. It also makes the whole card take clicks and swipes.
                    .background(shape.fill(Color.black.opacity(0.35)))
                    .glassEffect(.clear, in: shape)
                    .contentShape(shape)
                    .environment(\.colorScheme, .dark)
                    .environment(\.controlActiveState, .key)
            } else {
                self
                    .background(shape.fill(Color.primary.opacity(0.02))) // for clicks and swipes
                    .glassEffect(.regular, in: shape)
                    .background(CardShadow(shape: shape))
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

    /// The look of a button on such a card. Flat on regular glass, like the ones in macOS's notifications.
    @ViewBuilder
    func glassCardButton(_ kind: GlassKind) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if kind == .regular {
                self.background(Color.primary.opacity(0.14), in: Capsule()).contentShape(Capsule())
            } else { self.background(Capsule().fill(Color.primary.opacity(0.12))).glassEffect(.clear.interactive(), in: Capsule()).contentShape(Capsule()) }
        } else { self.filledButton() }
        #else
        self.filledButton()
        #endif
    }

    private func filledButton() -> some View {
        self.background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous)).contentShape(Rectangle())
    }
}
