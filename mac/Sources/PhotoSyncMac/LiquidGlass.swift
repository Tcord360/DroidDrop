import SwiftUI

// Liquid Glass for the menu panel. On macOS 26 and later the panel's cards, badges and
// buttons use the system's Liquid Glass material; on older macOS they keep the previous
// softly filled look. The `#if compiler` guards let the code still build with older Xcodes.

enum LiquidGlass {
    /// True when the running macOS draws Liquid Glass.
    static var isAvailable: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    /// Corner radius for cards: rounder with glass, to match macOS 26's controls.
    static var cardRadius: CGFloat { isAvailable ? 16 : 10 }
}

extension View {
    /// Puts the view on a Liquid Glass surface in `shape`, optionally tinted.
    /// Falls back to a light fill with a hairline border before macOS 26.
    @ViewBuilder
    func glassSurface<S: InsettableShape>(_ shape: S, tint: Color? = nil,
                                          fallbackFill: Color = Color.primary.opacity(0.045),
                                          fallbackStroke: Color? = Color.primary.opacity(0.07)) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(Glass.regular.tint(tint), in: shape)
        } else {
            self.legacySurface(shape, fill: fallbackFill, stroke: fallbackStroke)
        }
        #else
        self.legacySurface(shape, fill: fallbackFill, stroke: fallbackStroke)
        #endif
    }

    @ViewBuilder
    fileprivate func legacySurface<S: InsettableShape>(_ shape: S, fill: Color, stroke: Color?) -> some View {
        let filled = self.background(shape.fill(fill))
        if let stroke {
            filled.overlay(shape.strokeBorder(stroke))
        } else {
            filled
        }
    }

    /// Glass button style on macOS 26; `prominent` is the tinted, filled variant.
    /// `circle` makes a round icon button. Before macOS 26: the bordered-prominent style, or the default style.
    @ViewBuilder
    func glassButton(prominent: Bool = false, circle: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else if circle {
                self.buttonStyle(.glass).buttonBorderShape(.circle)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            self.legacyButton(prominent: prominent)
        }
        #else
        self.legacyButton(prominent: prominent)
        #endif
    }

    @ViewBuilder
    fileprivate func legacyButton(prominent: Bool) -> some View {
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self
        }
    }
}

/// Groups nearby glass shapes so they share one glass layer and blend into each other
/// when closer than `spacing` (macOS 26). Before macOS 26 it just shows its content.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder var content: Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
