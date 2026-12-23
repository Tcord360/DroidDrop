import AppKit
import SwiftUI

/// Alarms that ring on the phone, at the top right of the screen. Looks like a notification, but it's a window of our
/// own: macOS hides two buttons behind Options, takes a notification away after a few seconds, and always shows the
/// icon of the app that posts it.
@MainActor
final class AlarmPanel {
    private let alarms: PhoneAlarms
    private let stack = AlarmStack()
    private let banners = NativeBanners()
    private var panel: NSPanel?
    private var scrolling: Any?
    private var scrolled: CGFloat = 0
    private static let width: CGFloat = 384

    init(_ alarms: PhoneAlarms) { self.alarms = alarms }

    /// Shows it, for as long as the person chose from now on.
    func show(_ alarm: RingingAlarm) {
        let isNew = !stack.shown.contains { $0.key == alarm.key }
        if !isNew { change(alarm) } else {
            open()
            withAnimation(.spring(response: 0.3, dampingFraction: 1)) { stack.shown.append(alarm) } // as macOS's own come in
        }
        stack.start(alarm.key, alarms.stay)
        fit()
        if isNew { alarms.signals.start() }
    }

    /// Only when it's still on the screen.
    func change(_ alarm: RingingAlarm) {
        guard let i = stack.shown.firstIndex(where: { $0.key == alarm.key }) else { return }
        stack.shown[i] = alarm
        fit()
    }

    func hide(_ key: String) {
        guard stack.shown.contains(where: { $0.key == key }) else { return }
        stack.stop(key)
        withAnimation(.easeIn(duration: 0.25)) { stack.shown.removeAll { $0.key == key } }
        if stack.shown.isEmpty { alarms.signals.stop() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.fit() }
    }

    /// Without an answer.
    private func leave(_ key: String) {
        hide(key)
        alarms.left(key)
    }

    private func open() {
        guard panel == nil else { return }
        stack.onTimeUp = { [weak self] in self?.leave($0) }
        let p = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false // the cards have their own; the window's would show its old shape while they move
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.contentView = FirstClickView(rootView: AlarmStackView(stack: stack, alarms: alarms) { [weak self] in self?.leave($0) }
            .frame(width: Self.width))
        panel = p
        banners.changed = { [weak self] in self?.fit(moving: true) }
        banners.start()
        // Swiping it away with two fingers, like a notification.
        scrolling = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            MainActor.assumeIsolated { self?.scroll(e) }
            return e
        }
    }

    private func scroll(_ e: NSEvent) {
        guard let panel, e.window === panel, e.hasPreciseScrollingDeltas, e.momentumPhase.isEmpty else { return }
        if e.phase.contains(.began) { scrolled = 0 }
        // To the right, whichever way the person has scrolling set.
        scrolled += e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX
        if scrolled > 60, let key = stack.hovered { scrolled = 0; leave(key) }
    }

    /// As big as what's in it, under the menu bar and below macOS's own notifications.
    private func fit(moving: Bool = false) {
        guard let panel, let view = panel.contentView else { return }
        guard !stack.shown.isEmpty else {
            banners.stop()
            panel.orderOut(nil)
            if let scrolling { NSEvent.removeMonitor(scrolling) }
            scrolling = nil
            self.panel = nil
            return
        }
        view.layoutSubtreeIfNeeded()
        let height = view.fittingSize.height
        guard let screen = (panel.isVisible ? panel.screen : nil) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        var frame = NSRect(x: area.maxX - Self.width, y: area.maxY - height, width: Self.width, height: height)
        if let bottom = banners.bottom, let main = NSScreen.screens.first {
            let down = bottom - (main.frame.maxY - area.maxY)
            if down > area.height * 0.6 { frame.origin.x -= 360 } // Notification Center is open: next to it
            else if down > 0 { frame.origin.y -= down - 5 } // 7 between two, and 12 is already in the window
        }
        if moving {
            // With them: they come in with this spring and leave in a quarter of a second.
            NSAnimationContext.runAnimationGroup { c in
                c.duration = banners.bottom == nil ? 0.25 : 0.45
                c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                panel.animator().setFrame(frame, display: true)
            }
        } else { panel.setFrame(frame, display: true) }
        panel.orderFrontRegardless()
    }
}

/// The first click counts, also when another app is in front.
private final class FirstClickView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Which alarms are on the screen, and for how long.
@MainActor
final class AlarmStack: ObservableObject {
    @Published var shown: [RingingAlarm] = []
    var onTimeUp: ((String) -> Void)?
    private var left: [String: TimeInterval] = [:]
    private var timer: Timer?
    /// The one under the pointer. It stays for as long as that's there.
    var hovered: String?

    /// 0 seconds: until it stops.
    func start(_ key: String, _ seconds: Int) {
        left[key] = seconds > 0 ? TimeInterval(seconds) : nil
        guard timer == nil, !left.isEmpty else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop(_ key: String) {
        left[key] = nil
        if hovered == key { hovered = nil }
    }

    private func tick() {
        for key in left.keys where key != hovered { left[key]! -= 0.25 }
        for key in left.filter({ $0.value <= 0 }).keys { left[key] = nil; onTimeUp?(key) }
        if left.isEmpty { timer?.invalidate(); timer = nil }
    }
}

struct AlarmStackView: View {
    @ObservedObject var stack: AlarmStack
    @ObservedObject var alarms: PhoneAlarms
    let close: (String) -> Void

    var body: some View {
        VStack(spacing: 7) {
            ForEach(stack.shown, id: \.key) { alarm in
                AlarmCard(alarm: alarm, icon: alarms.icon(for: alarm), glass: alarms.glass, clock: alarms.clock,
                          dismiss: { alarms.dismiss(alarm.id, on: alarm.phoneID) },
                          snooze: { alarms.snooze(alarm.id, on: alarm.phoneID) },
                          close: { close(alarm.key) })
                    .onHover { if $0 { stack.hovered = alarm.key } else if stack.hovered == alarm.key { stack.hovered = nil } }
                    .transition(.offset(x: 376).combined(with: .opacity))
            }
        }
        .padding(.init(top: 12, leading: 24, bottom: 30, trailing: 16)) // where macOS puts its own, with room for the shadow
    }
}

struct AlarmCard: View {
    let alarm: RingingAlarm
    let icon: NSImage?
    var glass = GlassKind.regular
    var clock = AlarmTime.system
    let dismiss: () -> Void
    let snooze: () -> Void
    let close: () -> Void
    @State private var hovering = false
    @State private var moved: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 13) { // the same places and sizes as in macOS's own notifications
                Group {
                    if let icon { Image(nsImage: icon).resizable().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) }
                    else { Image(systemName: "alarm").font(.system(size: 24)).opacity(0.85) }
                }
                .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(alarm.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Text(alarm.text(clock)).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
                .onGlass(glass)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                button("Dismiss", dismiss)
                button("Snooze", snooze)
            }
            .allowsHitTesting(alarm.asked == nil)
        }
        .padding(13)
        .glassCard(glass, radius: 20)
        .overlay(alignment: .topLeading) {
            if hovering {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).frame(width: 20, height: 20)
                        .glassCloseButton()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .offset(x: -6, y: -4)
            }
        }
        .onHover { hovering = $0 }
        .offset(x: moved)
        .gesture(DragGesture(minimumDistance: 8)
            .onChanged { moved = max(0, $0.translation.width) }
            .onEnded { if $0.translation.width > 80 { close() } else { withAnimation(.spring()) { moved = 0 } } })
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .medium)).onGlass(glass).frame(maxWidth: .infinity).frame(height: 28)
                .glassCardButton(glass)
        }
        .buttonStyle(.plain)
        .opacity(alarm.asked == nil ? 1 : 0.65)
    }
}
