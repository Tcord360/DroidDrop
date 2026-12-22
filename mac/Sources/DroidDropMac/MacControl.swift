import AppKit
import Carbon.HIToolbox
import IOKit.pwr_mgt
import SwiftUI

/// The phone as this Mac's trackpad and keyboard: turns its messages into mouse and key events.
/// The phone's side is control/MacControl.kt; README.md lists the messages.
@MainActor
final class MacControl: ObservableObject {
    /// The person's choice in Settings.
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "phoneControlsMac")
            if isOn { for id in active { start(id) } } else { for id in active { letGo(); answer(id, allowed: false) } }
        }
    }
    /// A phone wants to control this Mac, but macOS doesn't let us post events.
    @Published private(set) var needsPermission = false

    /// Where events go; tests look at them instead.
    var post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    /// Whether macOS lets events through. Asking it isn't reliable since macOS 27.3, so this tries it.
    var probe: (@escaping (Bool) -> Void) -> Void = MacControl.tryMoving

    private let send: ([String: Any], String) -> Void
    private let isPreview: Bool
    private let source = CGEventSource(stateID: .hidSystemState)
    /// Phones with their trackpad open.
    private var active: Set<String> = []
    private var checking: Timer?
    private var panel: NSPanel?

    /// The display the phone is looking at, where its taps go.
    var shownDisplay: CGDirectDisplayID?

    private var position = CGPoint.zero
    private var movedAt = Date.distantPast
    /// Where the phone last put the pointer.
    private var placed: CGPoint?
    private var buttons: Set<String> = []
    private var clickAt = Date.distantPast
    private var clickPosition = CGPoint.zero
    private var clicks: Int64 = 1
    private var scrollRest = CGPoint.zero
    private var glide: Timer?
    private var wokeAt = Date.distantPast

    init(preview: Bool, send: @escaping ([String: Any], String) -> Void) {
        isPreview = preview
        self.send = send
        AppDefaults.store.register(defaults: ["phoneControlsMac": true])
        isOn = AppDefaults.store.bool(forKey: "phoneControlsMac")
    }

    // MARK: Start and stop

    func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        switch m.type {
        case "control-start":
            active.insert(phone.id)
            start(phone.id)
        case "control-stop": stop(phone.id)
        default:
            guard isOn, active.contains(phone.id) else { return }
            input(m.header)
        }
    }

    func onlineChanged(_ ids: Set<String>) {
        for id in active where !ids.contains(id) { stop(id) }
    }

    private func start(_ id: String) {
        guard isOn else { return answer(id, allowed: false) }
        wake()
        probe { [weak self] works in
            guard let self, self.active.contains(id) else { return }
            self.answer(id, allowed: works)
            if works { self.granted() } else { self.askForPermission() }
        }
    }

    private func stop(_ id: String) {
        guard active.remove(id) != nil else { return }
        letGo()
        if active.isEmpty { checking?.invalidate(); checking = nil }
    }

    /// A phone that's gone mustn't leave a button pressed.
    private func letGo() {
        glide?.invalidate()
        glide = nil
        for name in buttons { button(name, false) }
    }

    private func answer(_ id: String, allowed: Bool) {
        send(["t": "control", "on": isOn, "allowed": allowed], id)
    }

    // MARK: Permission

    /// Moves the pointer by a point and looks whether it's there. Someone may be moving it at the same time;
    /// then neither answer is certain, so it tries again for a moment.
    private static func tryMoving(_ done: @escaping (Bool) -> Void) { tryMoving(12, done) }

    private static func tryMoving(_ tries: Int, _ done: @escaping (Bool) -> Void) {
        guard let start = CGEvent(source: nil)?.location else { return done(false) }
        let there = CGPoint(x: start.x > 1 ? start.x - 1 : start.x + 1, y: start.y)
        func move(_ p: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 0.6 && abs(a.y - b.y) < 0.6 }
        // Looks often, to see it arrive before a hand moves it on.
        func arrives(_ from: CGPoint, _ to: CGPoint, looks: Int = 60, then: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) {
                guard let now = CGEvent(source: nil)?.location else { return done(false) }
                if near(now, to) { return then() }
                if near(now, from) { return looks > 1 ? arrives(from, to, looks: looks - 1, then: then) : done(false) }
                if tries > 1 { tryMoving(tries - 1, done) } else { done(false) }
            }
        }
        // There and back: a hand that happens to go the same way doesn't return at once.
        move(there)
        arrives(start, there) {
            move(start)
            arrives(there, start) { done(true) }
        }
    }

    private func askForPermission() {
        needsPermission = true
        CGRequestPostEventAccess() // puts the app on the list in System Settings
        showSteps()
        guard checking == nil else { return }
        // macOS doesn't tell when it's allowed.
        checking = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.probe { works in
                    guard works, self.needsPermission else { return }
                    self.granted()
                    for id in self.active { self.answer(id, allowed: true) }
                }
            }
        }
    }

    private func granted() {
        needsPermission = false
        checking?.invalidate()
        checking = nil
        panel?.close()
        panel = nil
    }

    func showSteps() {
        guard !isPreview else { return }
        if let panel, panel.isVisible { return panel.orderFrontRegardless() }
        let host = NSHostingController(rootView: ControlSteps(openSettings: Self.openSettings))
        let p = NSPanel(contentViewController: host)
        p.styleMask = [.titled, .closable]
        p.title = "Allow the Phone to Control This Mac"
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.setContentSize(host.view.fittingSize)
        p.center()
        p.orderFrontRegardless()
        panel = p
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The app macOS lists: ours, or MacMod's when this runs inside it.
    static var appName: String { AppDefaults.embedded ? "MacMod's" : "DroidDrop" }

    /// A name in System Settings, which is in the Mac's language while this app is in English.
    static func setting(_ english: String, dutch: String) -> String {
        Locale.preferredLanguages.first?.hasPrefix("nl") == true ? "\(dutch) (\(english))" : english
    }
    static var privacy: String { setting("Privacy & Security", dutch: "Privacy en beveiliging") }

    static var steps: [String] {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.majorVersion > 27 || (v.majorVersion == 27 && v.minorVersion >= 3) {
            return ["Open \(privacy) › \(setting("System & App Protection Override", dutch: "Opheffing systeem- en appbeveiliging")).",
                    "Click + and choose \(appName).",
                    "Choose Override System Protections, click OK next to each item, and then Allow."]
        }
        return ["Open \(privacy) › \(v.majorVersion == 27 ? "Device Control and Data Access" : setting("Accessibility", dutch: "Toegankelijkheid")).",
                "Turn on \(appName). If it isn't in the list, add it with +."]
    }

    /// A sleeping display would swallow the first moves.
    private func wake() {
        guard Date().timeIntervalSince(wokeAt) > 10 else { return }
        wokeAt = Date()
        var id = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("DroidDrop trackpad" as CFString, kIOPMUserActiveLocal, &id)
    }

    // MARK: Input

    private func input(_ m: [String: Any]) {
        func number(_ key: String) -> CGFloat {
            let v = (m[key] as? NSNumber)?.doubleValue ?? 0
            return v.isFinite ? CGFloat(min(max(v, -20_000), 20_000)) : 0
        }
        wake()
        switch m["k"] as? String {
        case "move": move(number("x"), number("y"))
        case "to":
            let d = CGDisplayBounds(shownDisplay ?? CGMainDisplayID())
            place(CGPoint(x: d.minX + min(max(number("x"), 0), 1) * (d.width - 1), y: d.minY + min(max(number("y"), 0), 1) * (d.height - 1)), from: here())
        case "button":
            guard let name = m["b"] as? String, ["left", "right"].contains(name) else { return }
            button(name, m["on"] as? Bool ?? false, drags: m["drag"] as? Bool ?? false)
        case "scroll": scroll(m["p"] as? String ?? "", number("x"), number("y"))
        case "text": type(String((m["s"] as? String ?? "").prefix(5_000)))
        case "key": key(m["key"] as? String ?? "", m["mods"] as? [String] ?? [])
        default: break
        }
    }

    private func here() -> CGPoint {
        // Right after a move, macOS may still give the place before it.
        if Date().timeIntervalSince(movedAt) > 0.3, let p = CGEvent(source: nil)?.location { position = p }
        return position
    }

    /// The pointer is at `p`: is that the phone's doing? Right after a move, macOS may still give the place before it.
    func isFromPhone(_ p: CGPoint) -> Bool {
        if Date().timeIntervalSince(movedAt) < 0.3 { return true }
        guard let placed else { return false }
        return abs(p.x - placed.x) < 1.5 && abs(p.y - placed.y) < 1.5
    }

    private func move(_ dx: CGFloat, _ dy: CGFloat) {
        let from = here()
        place(Self.onScreen(CGPoint(x: from.x + dx, y: from.y + dy), from: from, displays: Self.displays()), from: from)
    }

    private func place(_ to: CGPoint, from: CGPoint) {
        position = to
        placed = to
        movedAt = Date()
        let type: CGEventType = buttons.contains("left") ? .leftMouseDragged : buttons.contains("right") ? .rightMouseDragged : .mouseMoved
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: to,
                              mouseButton: type == .rightMouseDragged ? .right : .left) else { return }
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64((to.x - from.x).rounded()))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64((to.y - from.y).rounded()))
        if type != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: clicks) }
        post(e)
    }

    private static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// Keeps the pointer on a display, and lets it cross to one next to it.
    nonisolated static func onScreen(_ p: CGPoint, from: CGPoint, displays: [CGRect]) -> CGPoint {
        if displays.isEmpty || displays.contains(where: { $0.contains(p) }) { return p }
        let d = displays.first { $0.contains(from) } ?? displays[0]
        return CGPoint(x: min(max(p.x, d.minX), d.maxX - 1), y: min(max(p.y, d.minY), d.maxY - 1))
    }

    /// `drags`: it's the start of a drag, so never the second half of a double click, which would zoom a window or open a file.
    private func button(_ name: String, _ down: Bool, drags: Bool = false) {
        guard buttons.contains(name) != down else { return }
        let at = here()
        if down {
            buttons.insert(name)
            let again = !drags && Date().timeIntervalSince(clickAt) < NSEvent.doubleClickInterval
                && abs(at.x - clickPosition.x) < 5 && abs(at.y - clickPosition.y) < 5
            clicks = again ? min(clicks + 1, 3) : 1
            clickAt = Date()
            clickPosition = at
        } else {
            buttons.remove(name)
        }
        let right = name == "right"
        let type: CGEventType = right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .leftMouseDown : .leftMouseUp)
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: right ? .right : .left) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: clicks)
        post(e)
    }

    // MARK: Scrolling

    /// The values macOS uses for the phases of a scroll, and of its momentum.
    private enum Phase: Int64 { case none = 0, began = 1, changed = 2, ended = 4 }
    private enum Momentum: Int64 { case none = 0, began = 1, changed = 2, ended = 3 }

    private func scroll(_ phase: String, _ x: CGFloat, _ y: CGFloat) {
        let scale: CGFloat = 1.8
        switch phase {
        case "begin":
            glide?.invalidate()
            glide = nil
            scrollRest = .zero
            wheel(0, 0, .began)
        case "move": wheel(x * scale, y * scale, .changed)
        case "end":
            wheel(0, 0, .ended)
            startGliding(x * scale, y * scale)
        default: break
        }
    }

    /// Rolls on after the fingers left, slowing down, like a trackpad does.
    private func startGliding(_ vx: CGFloat, _ vy: CGFloat) {
        glide?.invalidate()
        guard hypot(vx, vy) > 120 else { return }
        var speed = CGPoint(x: min(max(vx, -6_000), 6_000), y: min(max(vy, -6_000), 6_000))
        var first = true
        glide = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                speed.x *= 0.955
                speed.y *= 0.955
                if hypot(speed.x, speed.y) < 25 {
                    timer.invalidate()
                    self.glide = nil
                    return self.wheel(0, 0, .none, .ended)
                }
                self.wheel(speed.x / 60, speed.y / 60, .none, first ? .began : .changed)
                first = false
            }
        }
    }

    /// Whether content follows the fingers. macOS applies this to real trackpads before we'd see it.
    private var natural: Bool {
        CFPreferencesCopyValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication,
                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool ?? true
    }

    private func wheel(_ x: CGFloat, _ y: CGFloat, _ phase: Phase, _ momentum: Momentum = .none) {
        let sign: CGFloat = natural ? 1 : -1
        scrollRest.x += x * sign
        scrollRest.y += y * sign
        let whole = CGPoint(x: scrollRest.x.rounded(.towardZero), y: scrollRest.y.rounded(.towardZero))
        scrollRest.x -= whole.x
        scrollRest.y -= whole.y
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: Int32(whole.y), wheel2: Int32(whole.x), wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        post(e)
    }

    // MARK: Keys

    private static let codes: [String: Int] = [
        "return": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape, "delete": kVK_Delete, "space": kVK_Space,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
    ]
    private static let modifiers: [(name: String, code: Int, flag: CGEventFlags)] = [
        ("ctrl", kVK_Control, .maskControl), ("alt", kVK_Option, .maskAlternate),
        ("shift", kVK_Shift, .maskShift), ("cmd", kVK_Command, .maskCommand),
    ]

    private func type(_ text: String) {
        var piece: [UniChar] = []
        func flush() {
            guard !piece.isEmpty else { return }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
                post(e)
            }
            piece = []
        }
        for c in text {
            if c == "\n" || c == "\r\n" { flush(); key("return", []); continue }
            if c == "\t" { flush(); key("tab", []); continue }
            let units = Array(String(c).utf16)
            // One event holds about 20 of these.
            if piece.count + units.count > 18 { flush() }
            piece += units
        }
        flush()
    }

    private func key(_ name: String, _ mods: [String]) {
        guard !name.isEmpty else { return }
        let held = Self.modifiers.filter { mods.contains($0.name) }
        guard let code = Self.codes[name] ?? KeyboardLayout.code(for: name.lowercased()) else {
            if held.isEmpty { type(name) }
            return
        }
        var flags: CGEventFlags = []
        for m in held { flags.insert(m.flag); press(m.code, true, flags) }
        // macOS only knows its own shortcuts with arrow keys when they look like they came from a real keyboard.
        let arrow = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(code)
        let extra: CGEventFlags = arrow ? [.maskSecondaryFn, .maskNumericPad] : []
        press(code, true, flags.union(extra))
        press(code, false, flags.union(extra))
        for m in held.reversed() { flags.remove(m.flag); press(m.code, false, flags) }
    }

    private func press(_ code: Int, _ down: Bool, _ flags: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { return }
        e.flags = flags
        post(e)
    }

    func loadPreviewData() { needsPermission = false }
}

/// Which key makes a character on the current keyboard, for shortcuts like ⌘C.
enum KeyboardLayout {
    static func code(for character: String) -> Int? {
        guard let input = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> Int? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                if status == noErr, length > 0, String(utf16CodeUnits: characters, count: length) == character { return code }
            }
            return nil
        }
    }
}

/// How to allow it, in a small window.
private struct ControlSteps: View {
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your phone wants to be this Mac's trackpad and keyboard").font(.headline)
            Text("macOS only lets apps move the pointer and type after you allow it:")
            ForEach(Array(MacControl.steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step)
                }
            }
            Text("macOS warns that such an app could see and change everything on this Mac. \(MacControl.appName) only uses it to move, click, scroll and type for your paired phone. This window closes by itself once it works. If it doesn't, quit \(MacControl.appName) and open it again.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Open System Settings…", action: openSettings).buttonStyle(.borderedProminent)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 420)
    }
}
