import AppKit
import SwiftUI
typealias SetInt = @convention(c) (AnyObject, Selector, Int) -> Void
func setPrivate(_ o: NSObject, _ k: String, _ v: Int) {
    let s = NSSelectorFromString("set\(k):")
    if o.responds(to: s), let i = o.method(for: s) { unsafeBitCast(i, to: SetInt.self)(o, s, v) } else { print("no \(k)") }
}
final class Pane: NSGlassEffectView {
    @objc func set_subduedState(_ v: Int) {
        let s = NSSelectorFromString("set_subduedState:")
        guard let i = class_getMethodImplementation(NSGlassEffectView.self, s) else { return }
        unsafeBitCast(i, to: SetInt.self)(self, s, 0)
    }
}
final class Panel: NSPanel {
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
}
final class Backdrop: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        NSGradient(colors: [.systemBlue, .systemOrange, .systemTeal])!.draw(in: bounds, angle: 30)
        NSColor.white.setStroke()
        for x in stride(from: 0, to: bounds.width, by: 24) { NSBezierPath.strokeLine(from: .init(x: x, y: 0), to: .init(x: x, y: bounds.height)) }
        for y in stride(from: 0, to: bounds.height, by: 24) {
            NSBezierPath.strokeLine(from: .init(x: 0, y: y), to: .init(x: bounds.width, y: y))
            (String(repeating: "Sharp text behind glass 0123 ", count: 12) as NSString).draw(at: .init(x: 4, y: y + 4), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black])
        }
    }
}
func filters(_ l: CALayer) -> [NSObject] { (l.filters ?? []).compactMap { $0 as? NSObject } + (l.sublayers ?? []).flatMap(filters) }
func dump(_ name: String, _ v: NSView) {
    guard let l = v.layer else { return print(name, "no layer") }
    for f in filters(l) {
        let keys = (f.responds(to: NSSelectorFromString("inputKeys")) ? f.value(forKey: "inputKeys") as? [String] : nil) ?? []
        print("\(name) | \(f) | " + keys.compactMap { k in f.value(forKey: k).flatMap { $0 is NSNumber || $0 is NSValue ? "\(k.replacingOccurrences(of: "input", with: ""))=\($0)" : nil } }.joined(separator: " "))
    }
}
func tune(_ l: CALayer, _ blur: Double) {
    for case let f as NSObject in l.filters ?? [] where "\(f)" == "glassBackground" { l.setValue(blur, forKeyPath: "filters.glassBackground.inputBlurRadius") }
    (l.sublayers ?? []).forEach { tune($0, blur) }
}
struct Card: View {
    let name: String
    var body: some View {
        VStack(spacing: 6) { Text(name).bold(); HStack { Button("Dismiss") {}.buttonStyle(.glass); Button("Snooze") {}.buttonStyle(.glass) } }.frame(width: 210, height: 88)
    }
}
setvbuf(stdout, nil, _IOLBF, 0)
MainActor.assumeIsolated {
    let app = NSApplication.shared; app.setActivationPolicy(.accessory)
    let area = NSScreen.main!.visibleFrame
    let back = NSWindow(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
    back.contentView = Backdrop(); back.level = .floating; back.orderFrontRegardless()
    let p = Panel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.hidesOnDeactivate = false
    let root = NSView(frame: NSRect(origin: .zero, size: area.size)); root.wantsLayer = true; p.contentView = root
    var panes: [(String, NSView)] = []
    func add(_ name: String, _ v: NSView) { panes.append((name, v)) }
    func pane(_ name: String, _ style: NSGlassEffectView.Style, _ variant: Int?) {
        let g = Pane(); g.cornerRadius = 20; g.style = style
        if let variant { setPrivate(g, "_variant", variant) }
        setPrivate(g, "_subduedState", 0)
        let t = NSTextField(labelWithString: name); t.font = .boldSystemFont(ofSize: 15); t.alignment = .center
        g.contentView = t; add(name, g)
    }
    pane("regular", .regular, nil); pane("clear", .clear, nil)
    add("ui regular", NSHostingView(rootView: Card(name: "ui regular").glassEffect(.regular, in: .rect(cornerRadius: 20))))
    add("ui clear", NSHostingView(rootView: Card(name: "ui clear").glassEffect(.clear, in: .rect(cornerRadius: 20))))
    add("ui interactive", NSHostingView(rootView: Card(name: "ui interactive").glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))))
    pane("regular blur 2", .regular, nil); pane("clear blur 2", .clear, nil); pane("clear blur 0", .clear, nil)
    for v in 0...23 { pane("v\(v)", .clear, v) }
    let columns = max(1, Int(area.width / 230))
    for (i, x) in panes.enumerated() {
        x.1.frame = NSRect(x: 12 + CGFloat(i % columns) * 230, y: area.height - 104 - CGFloat(i / columns) * 104, width: 210, height: 88)
        root.addSubview(x.1)
    }
    p.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        for (n, v) in panes { dump(n, v) }
        for (n, v) in panes where n.contains("blur") { if let l = v.layer { tune(l, n.hasSuffix("2") ? 2 : 0) } }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { for (n, v) in panes where n.contains("blur") { dump("after tuning, " + n, v) }; print("LOOK") }
    DispatchQueue.main.asyncAfter(deadline: .now() + 40) { exit(0) }
    app.run()
}
