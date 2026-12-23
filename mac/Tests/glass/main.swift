import AppKit
import SwiftUI
// The alarm card with different buttons, over whatever is on the screen.
struct Card: View {
    let kind: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "alarm.fill").font(.system(size: 24)).frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(kind). Wake up").font(.system(size: 13, weight: .semibold))
                    Text("7:00 · Ringing on Samsung").font(.system(size: 12)).opacity(0.85)
                }.onClearGlass()
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) { button("Dismiss"); button("Snooze") }
        }
        .padding(12).clearGlassCard(radius: 20)
    }
    @ViewBuilder func button(_ t: String) -> some View {
        let label = Text(t).font(.system(size: 13, weight: .medium)).onClearGlass().frame(maxWidth: .infinity)
        switch kind {
        case 1: Button {} label: { label.frame(height: 30).clearGlassButton() }.buttonStyle(.plain)
        case 2: Button {} label: { label.frame(height: 22) }.buttonStyle(.glass)
        case 3: Button {} label: { label.frame(height: 22) }.buttonStyle(.glass(.clear))
        default: Button {} label: { label.frame(height: 30).background(Capsule().fill(.white.opacity(0.22))) }.buttonStyle(.plain)
        }
    }
}
setvbuf(stdout, nil, _IOLBF, 0)
MainActor.assumeIsolated {
    let app = NSApplication.shared; app.setActivationPolicy(.accessory)
    let area = NSScreen.main!.visibleFrame
    let p = GlassPanel(contentRect: NSRect(x: area.maxX - 380, y: area.maxY - 540, width: 380, height: 540), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.hidesOnDeactivate = false
    p.contentView = NSHostingView(rootView: VStack(spacing: 14) { ForEach(1..<5) { Card(kind: $0) }; Spacer() }.padding(12))
    p.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { print("LOOK") }
    DispatchQueue.main.asyncAfter(deadline: .now() + 45) { exit(0) }
    app.run()
}
