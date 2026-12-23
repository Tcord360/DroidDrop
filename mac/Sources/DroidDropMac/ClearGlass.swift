import AppKit
import SwiftUI

// See-through Liquid Glass, as in MacMod's Desktop Widgets. On macOS 27 Apple's own regular and clear styles both
// blur what's behind them, and any glass turns flat and frosted in an app that isn't in front. DroidDrop never is.

private typealias SetInt = @convention(c) (AnyObject, Selector, Int) -> Void

#if compiler(>=6.2)
@available(macOS 26.0, *)
private final class ClearGlassView: NSGlassEffectView {
    /// These don't blur on macOS 27, the first ones for sure. The numbers can move with a macOS update,
    /// so the glass is looked at once it's on the screen, and the next one is tried when it's foggy.
    private static let candidates = [14, 11] + (0...23).filter { $0 != 14 && $0 != 11 }
    private static var candidate = 0
    private static var isNew: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    /// macOS sets this when the app isn't in front.
    @objc func set_subduedState(_ value: Int) {
        let sel = NSSelectorFromString("set_subduedState:")
        guard NSGlassEffectView.instancesRespond(to: sel), let imp = class_getMethodImplementation(NSGlassEffectView.self, sel) else { return }
        unsafeBitCast(imp, to: SetInt.self)(self, sel, 0)
    }

    /// Clicks and swipes are for what's on the glass.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setUp() {
        style = .clear
        if Self.isNew { setPrivate("_variant", Self.candidates[Self.candidate]) }
        setPrivate("_subduedState", 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { check() }
    }

    private func check() {
        guard Self.isNew else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.window != nil, let layer = self.layer, Self.isFoggy(layer),
                  Self.candidate < Self.candidates.count - 1 else { return }
            Self.candidate += 1
            self.setUp()
            self.check()
        }
    }

    /// Whether it blurs or recolors what's behind it.
    private static func isFoggy(_ layer: CALayer) -> Bool {
        for case let f as NSObject in layer.filters ?? [] where "\(f)" == "glassBackground" {
            let blur = (f.value(forKey: "inputBlurRadius") as? NSNumber)?.doubleValue ?? 0
            let face = (f.value(forKey: "inputFaceOpacity") as? NSNumber)?.doubleValue ?? 0
            if blur > 0.5 || face > 0.05 { return true }
        }
        return (layer.sublayers ?? []).contains(where: isFoggy)
    }

    /// Only when this macOS has it.
    private func setPrivate(_ name: String, _ value: Int) {
        let sel = NSSelectorFromString("set\(name):")
        guard responds(to: sel), let imp = method(for: sel) else { return }
        unsafeBitCast(imp, to: SetInt.self)(self, sel, value)
    }
}

@available(macOS 26.0, *)
private struct ClearGlass: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> ClearGlassView {
        let v = ClearGlassView()
        v.cornerRadius = radius
        v.contentView = NSView()
        v.setUp()
        return v
    }

    func updateNSView(_ v: ClearGlassView, context: Context) { v.cornerRadius = radius }
}
#endif

/// A window that counts as active for how its glass is drawn.
final class GlassPanel: NSPanel {
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
}

extension View {
    /// A card of see-through glass with white text on it, and a blurred one before macOS 26.
    @ViewBuilder
    func clearGlassCard(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .foregroundStyle(.white)
                // The glass doesn't dim what's behind it, so the text has to stand out by itself.
                .shadow(color: .black.opacity(0.5), radius: 1, y: 0.5)
                .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
                .background(shape.fill(Color.black.opacity(0.16)))
                .background(ClearGlass(radius: radius))
                .overlay(shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
                .contentShape(shape)
                .environment(\.colorScheme, .dark)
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
}
