import AppKit
import Carbon.HIToolbox
import SwiftUI

/// This Mac's trackpad and keyboard on the phone. While its window is in front and has caught the pointer,
/// everything goes to the phone. The phone's side is control/PhoneControlService.kt.
@MainActor
final class PhoneControl: NSObject, ObservableObject, NSWindowDelegate {
    enum State: Equatable {
        case off
        /// Waiting for the phone to say it's ready.
        case asking
        /// Android doesn't allow it yet; the phone says when it does.
        case notAllowed
        /// The phone is ready, but the pointer is still the Mac's.
        case ready
        case controlling
        case lost
        /// The phone app doesn't know this yet.
        case tooOld
    }

    @Published private(set) var state = State.off
    @Published private(set) var phone: LinkedPhone?
    /// Whether the phone's Android version can take text.
    @Published private(set) var canType = true
    @Published var speed: Double {
        didSet { if !isPreview { AppDefaults.store.set(speed, forKey: "phonePointerSpeed") } }
    }

    private let send: ([String: Any], String) -> Void
    private let isPreview: Bool
    private var panel: NSPanel?
    private let typist = Typist()
    private var monitor: Any?
    private var keyWatch: Timer?
    private(set) var pressed = false
    private var screenChanged: ((Bool) -> Void)?
    private var scrolling = false
    private var quiet = false
    private var endScroll: DispatchWorkItem?

    init(preview: Bool, send: @escaping ([String: Any], String) -> Void) {
        isPreview = preview
        self.send = send
        AppDefaults.store.register(defaults: ["phonePointerSpeed": 1.0])
        speed = AppDefaults.store.double(forKey: "phonePointerSpeed")
        super.init()
        typist.onText = { [weak self] in self?.touch(["k": "text", "s": $0]) }
    }

    // MARK: Start and stop

    /// For the window with the phone's screen: control without catching the pointer. `changed` hears whether it works.
    /// `quiet`: the phone doesn't ask to be allowed, if it isn't yet.
    func attach(_ phone: LinkedPhone, quiet: Bool = false, changed: @escaping (Bool) -> Void) {
        if state != .off { stop() }
        self.phone = phone
        screenChanged = changed
        self.quiet = quiet
        ask()
    }

    func start(_ phone: LinkedPhone) {
        if self.phone?.id != phone.id || screenChanged != nil { stop() }
        self.phone = phone
        ask()
        show()
    }

    private func ask() {
        guard let phone else { return }
        state = .asking
        var question: [String: Any] = ["t": "touch-start", "screen": screenChanged != nil]
        if quiet && screenChanged != nil { question["quiet"] = true }
        send(question, phone.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.state == .asking { self?.state = .tooOld }
        }
    }

    func stop() {
        letGo()
        if let phone { send(["t": "touch-stop"], phone.id) }
        phone = nil
        state = .off
        pressed = false
        scrolling = false
        screenChanged = nil
        let p = panel
        panel = nil
        p?.delegate = nil
        p?.close()
    }

    func heard(_ m: LinkMessage, from phone: LinkedPhone) {
        guard phone.id == self.phone?.id else { return }
        canType = m.header["typing"] as? Bool ?? true
        if m.header["on"] as? Bool == true {
            guard state != .controlling else { return }
            state = .ready
            screenChanged?(true)
            catchPointer()
        } else {
            letGo()
            state = .notAllowed
            screenChanged?(false)
        }
    }

    func onlineChanged(_ ids: Set<String>) {
        guard let phone else { return }
        if !ids.contains(phone.id) { letGo(); state = .lost } else if state == .lost { ask() }
    }

    // MARK: The pointer

    /// Only while our window really gets the keys: otherwise nobody could give the pointer back.
    func catchPointer() {
        guard state == .ready, let panel else { return }
        guard panel.isKeyWindow, NSApp.isActive else {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            return // windowDidBecomeKey goes on from here
        }
        state = .controlling
        let frame = panel.frame
        // Core Graphics counts from the top of the main display.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: frame.midX, y: top - frame.midY))
        CGAssociateMouseAndMouseCursorPosition(0)
        NSCursor.hide()
        panel.makeFirstResponder(typist)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
        ]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
        keyWatch = PointerKeys.watch { [weak self] in self?.letGo() }
    }

    /// Gives the pointer back to the Mac. The phone stays ready.
    func letGo() {
        guard state == .controlling else { return }
        state = .ready
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        keyWatch?.invalidate()
        keyWatch = nil
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        if pressed { button(false) }
        finishScroll()
    }

    func windowDidBecomeKey(_ notification: Notification) { DispatchQueue.main.async { self.catchPointer() } }
    func windowDidResignKey(_ notification: Notification) { letGo() }
    func windowWillClose(_ notification: Notification) { DispatchQueue.main.async { self.stop() } }

    // MARK: Events

    func touch(_ m: [String: Any]) {
        guard let phone else { return }
        send(m.merging(["t": "touch"]) { a, _ in a }, phone.id)
    }

    func action(_ name: String) { touch(["k": "do", "do": name]) }

    func button(_ on: Bool) {
        pressed = on
        touch(["k": "button", "b": "left", "on": on])
    }

    /// Returns whether the event was for the phone.
    func handle(_ e: NSEvent) -> Bool {
        guard state == .controlling else { return false }
        if PointerKeys.match(e) { letGo(); return true }
        switch e.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if e.deltaX != 0 || e.deltaY != 0 { touch(["k": "move", "x": round(e.deltaX), "y": round(e.deltaY)]) }
        case .leftMouseDown: finishScroll(); button(true)
        case .leftMouseUp: if pressed { button(false) }
        case .rightMouseDown: action("back")
        case .otherMouseDown: action("home")
        case .scrollWheel: scroll(e)
        case .keyDown: key(e)
        default: break
        }
        return true
    }

    private func round(_ v: CGFloat) -> Double { (Double(v) * speed * 100).rounded() / 100 }

    func scroll(_ e: NSEvent) {
        guard e.momentumPhase.isEmpty else { return } // Android rolls on by itself
        let wheel = e.phase.isEmpty // a mouse, which doesn't say when it starts or stops
        let scale: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 24
        if e.phase.contains(.began) || (!scrolling && (wheel || e.phase.contains(.changed))) {
            scrolling = true
            touch(["k": "scroll", "p": "begin"])
        }
        if scrolling, e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0 {
            touch(["k": "scroll", "p": "move", "x": Double(e.scrollingDeltaX * scale), "y": Double(e.scrollingDeltaY * scale)])
        }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) { finishScroll() }
        if wheel {
            endScroll?.cancel()
            let end = DispatchWorkItem { [weak self] in self?.finishScroll() }
            endScroll = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: end)
        }
    }

    func finishScroll() {
        endScroll?.cancel()
        endScroll = nil
        guard scrolling else { return }
        scrolling = false
        touch(["k": "scroll", "p": "end"])
    }

    private static let keys: [Int: String] = [
        kVK_Return: "return", kVK_ANSI_KeypadEnter: "return", kVK_Tab: "tab", kVK_Delete: "delete", kVK_ForwardDelete: "forward-delete",
        kVK_LeftArrow: "left", kVK_RightArrow: "right", kVK_UpArrow: "up", kVK_DownArrow: "down",
        kVK_Home: "home", kVK_End: "end", kVK_PageUp: "page-up", kVK_PageDown: "page-down",
    ]
    static let shortcuts: [String: String] = [
        "h": "home", "r": "recents", "n": "notifications", "l": "lock",
        "c": "copy", "x": "cut", "v": "paste", "a": "all", "z": "undo",
    ]

    func key(_ e: NSEvent, typist: Typist? = nil) {
        let typist = typist ?? self.typist
        if e.modifierFlags.contains(.command) {
            if !e.isARepeat, let name = Self.shortcuts[e.charactersIgnoringModifiers?.lowercased() ?? ""] { action(name) }
            return
        }
        if Int(e.keyCode) == kVK_Escape { if !e.isARepeat { action("back") }; return }
        if let name = Self.keys[Int(e.keyCode)] {
            touch(["k": "key", "key": name, "shift": e.modifierFlags.contains(.shift)])
            return
        }
        typist.interpretKeyEvents([e])
    }

    // MARK: The window

    private func show() {
        guard !isPreview else { return }
        if panel == nil {
            // Holding a key repeats it, instead of offering accents in a menu nobody can see.
            UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
            let host = NSHostingView(rootView: PhoneControlView(control: self))
            let size = NSSize(width: 340, height: 300)
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            let content = NSView(frame: NSRect(origin: .zero, size: size))
            for v in [typist, host] as [NSView] {
                v.frame = content.bounds
                v.autoresizingMask = [.width, .height]
                content.addSubview(v)
            }
            p.contentView = content
            p.level = .floating
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.acceptsMouseMovedEvents = true
            p.delegate = self
            p.center()
            panel = p
        }
        panel?.title = "Control \(phone?.name ?? "Phone")"
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func loadPreviewData(_ phone: LinkedPhone, _ state: State) { self.phone = phone; self.state = state }
}

/// Turns keys into text the way any text field does, so accents and other keyboards work.
final class Typist: NSView, NSTextInputClient {
    var onText: ((String) -> Void)?
    private var marked = ""

    override var acceptsFirstResponder: Bool { true }

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !text.isEmpty { onText?(text) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    }

    func unmarkText() { marked = "" }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: marked.utf16.count, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { window?.frame ?? .zero }
    override func doCommand(by selector: Selector) {} // no beep for keys that mean nothing here
}

struct PhoneControlView: View {
    @ObservedObject var control: PhoneControl

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(control.state == .controlling ? Color.accentColor : .secondary)
            Text(title).font(.headline).multilineTextAlignment(.center)
            switch control.state {
            case .controlling:
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    line("Click", "Tap; hold for a long press")
                    line("Esc or right-click", "Back")
                    line("⌘H  ⌘R  ⌘N", "Home, recent apps, notifications")
                    line("⌘C  ⌘V", "Copy and paste on the phone")
                }
                .font(.callout)
                if !control.canType { note("Typing needs Android 13 or newer.") }
                Text("Press \(PointerKeys.current.label), or ⌃ and ⌘ together, to get your pointer back").font(.callout.weight(.semibold)).multilineTextAlignment(.center)
            case .ready:
                note("Your trackpad and keyboard go to the phone until you press \(PointerKeys.current.label), or ⌃ and ⌘ together.")
                Button("Control Phone") { control.catchPointer() }.buttonStyle(.borderedProminent)
            case .notAllowed:
                note("On the phone, tap the notification from DroidDrop, open Installed apps and turn on “DroidDrop: control from your Mac”. This goes on by itself after that.")
            case .lost: note("It goes on when the phone is back.")
            case .tooOld: note("Update DroidDrop on the phone, or unlock the phone and try again.")
            case .asking, .off: ProgressView().controlSize(.small)
            }
        }
        .padding(20)
        .frame(width: 340, height: 300)
    }

    private var name: String { control.phone?.name ?? "the phone" }

    private var symbol: String {
        switch control.state {
        case .notAllowed: return "hand.raised"
        case .lost, .tooOld: return "wifi.exclamationmark"
        default: return "cursorarrow.rays"
        }
    }

    private var title: String {
        switch control.state {
        case .controlling: return "You're controlling \(name)"
        case .ready: return "\(name) is ready"
        case .notAllowed: return "Allow this on \(name)"
        case .lost: return "\(name) isn't connected right now"
        case .tooOld: return "\(name) didn't answer"
        case .asking, .off: return "Asking \(name)…"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ key: String, _ what: String) -> some View {
        GridRow {
            Text(key).foregroundStyle(.secondary)
            Text(what)
        }
    }
}
