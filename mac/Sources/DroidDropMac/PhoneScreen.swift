import AppKit
import AVFoundation
import SwiftUI

/// The phone's screen in a window. Clicks are taps, and what's typed goes to the phone.
/// The phone's side is control/PhoneScreen.kt.
@MainActor
final class PhoneScreen: NSObject, ObservableObject, NSWindowDelegate {
    enum State: Equatable { case off, asking, showing, refused, ended, lost }

    @Published private(set) var state = State.off
    /// Whether clicks and keys work; without it the window only shows.
    @Published private(set) var canControl = false
    @Published private(set) var phone: LinkedPhone?
    /// How many pictures came in, for the tests.
    private(set) var pictures = 0
    private(set) var size = CGSize(width: 1080, height: 2340)

    private weak var server: LinkServer?
    private let control: PhoneControl
    private var window: NSWindow?
    private var view: PhoneScreenView?
    private var feed: Feed?
    private var id = ""
    private var online: Set<String> = []
    /// The notification to open there once the screen shows.
    private var note: NoteLink?

    init(server: LinkServer?, control: PhoneControl) {
        self.server = server
        self.control = control
    }

    func start(_ phone: LinkedPhone, opening note: NoteLink? = nil) {
        if self.phone?.id == phone.id, state == .showing {
            if let note { server?.send(["t": "note-open", "key": note.key, "pkg": note.package], to: phone.id) }
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            return
        }
        hangUp()
        self.phone = phone
        self.note = note
        show()
        ask()
    }

    func ask() {
        guard let phone, let server else { return }
        hangUp()
        guard online.contains(phone.id) else { state = .lost; return }
        id = UUID().uuidString
        state = .asking
        let feed = Feed()
        self.feed = feed
        let mine = id
        feed.onFormat = { [weak self] size in MainActor.assumeIsolated { self?.formatChanged(size, mine) } }
        feed.onPicture = { [weak self] sample in MainActor.assumeIsolated { self?.show(sample, mine) } }
        feed.onEnd = { [weak self] in MainActor.assumeIsolated { self?.ended(mine) } }
        server.expect(feed, id: id, from: phone.id)
        var question: [String: Any] = ["t": "screen-ask", "id": id]
        if let note { question["note"] = note.key; question["pkg"] = note.package }
        server.send(question, to: phone.id)
        control.attach(phone) { [weak self] works in self?.canControl = works }
    }

    private func hangUp() {
        guard !id.isEmpty else { return }
        server?.stopAwaiting(id)
        if let phone { server?.send(["t": "screen-stop"], to: phone.id) }
        feed?.close()
        feed = nil
        id = ""
    }

    func stop() {
        hangUp()
        control.stop()
        canControl = false
        state = .off
        phone = nil
        note = nil
        let w = window
        window = nil
        view = nil
        w?.delegate = nil
        w?.close()
    }

    func refused(_ m: LinkMessage, from phone: LinkedPhone) {
        guard phone.id == self.phone?.id, m.header["id"] as? String == id else { return }
        if state == .asking { state = .refused }
    }

    func onlineChanged(_ ids: Set<String>) {
        online = ids
        guard let phone, state != .off else { return }
        if !ids.contains(phone.id) { state = .lost }
        // Clicked while the phone was away for a moment.
        else if state == .lost, note != nil { ask() }
    }

    private func ended(_ which: String) {
        guard which == id, state == .showing else { return }
        state = .ended
        view?.clear()
    }

    private func formatChanged(_ size: CGSize, _ which: String) {
        guard which == id else { return }
        state = .showing
        note = nil
        guard size != self.size || pictures == 0 else { return }
        self.size = size
        fit()
    }

    private func show(_ sample: CMSampleBuffer, _ which: String) {
        guard which == id else { return }
        pictures += 1
        if view?.show(sample) == false { feed?.askKeyFrame() }
    }

    // MARK: The window

    private func show() {
        if window == nil {
            let content = PhoneScreenView(control: control, screen: self)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.contentView = content
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.backgroundColor = .black
            w.minSize = NSSize(width: 200, height: 200)
            window = w
            view = content
            fit()
            w.center()
        }
        window?.title = phone?.name ?? "Phone"
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(view)
    }

    /// The window gets the phone's shape, also after it turned.
    private func fit() {
        guard let window else { return }
        let room = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let scale = min(room.height * 0.82 / size.height, room.width * 0.82 / size.width, 1)
        window.contentAspectRatio = size
        let top = window.frame.maxY
        window.setContentSize(NSSize(width: size.width * scale, height: size.height * scale))
        window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
    }

    func windowWillClose(_ notification: Notification) { DispatchQueue.main.async { self.stop() } }
    func windowDidResignKey(_ notification: Notification) {
        if control.pressed { control.button(false) }
        control.finishScroll()
    }

    /// The phone's end of the video.
    private final class Feed: LinkStream {
        // Called on the main queue.
        var onFormat: ((CGSize) -> Void)?
        var onPicture: ((CMSampleBuffer) -> Void)?
        var onEnd: (() -> Void)?
        private let lock = NSLock()
        private var send: ((LinkMessage, (() -> Void)?) -> Void)?
        private var hangUp: (() -> Void)?
        private var isClosed = false
        private var format: CMVideoFormatDescription?
        private var waiting = true

        func opened(send: @escaping (LinkMessage, (() -> Void)?) -> Void, close: @escaping () -> Void) {
            lock.lock()
            self.send = send
            hangUp = close
            let late = isClosed
            lock.unlock()
            if late { close() }
        }

        func received(_ m: LinkMessage) {
            switch m.type {
            case "format":
                guard let w = m.header["w"] as? Int, let h = m.header["h"] as? Int, (16...8192).contains(w), (16...8192).contains(h) else { return }
                format = VideoPacking.format(m.payload)
                waiting = true
                DispatchQueue.main.async { self.onFormat?(CGSize(width: w, height: h)) }
            case "frame":
                let key = m.header["key"] as? Bool ?? false
                guard let format, key || !waiting, let sample = VideoPacking.sample(m.payload, format: format) else { return }
                waiting = false
                DispatchQueue.main.async { self.onPicture?(sample) }
            default: break
            }
        }

        func closed() { DispatchQueue.main.async { self.onEnd?() } }

        func askKeyFrame() {
            lock.lock()
            let send = self.send
            lock.unlock()
            send?(LinkMessage(["t": "key-frame"]), nil)
        }

        func close() {
            lock.lock()
            isClosed = true
            let hangUp = self.hangUp
            lock.unlock()
            hangUp?()
        }
    }
}

/// The picture, and the mouse and keys on it.
final class PhoneScreenView: NSView {
    private let picture = AVSampleBufferDisplayLayer()
    private let control: PhoneControl
    private let screen: PhoneScreen
    private let typist = Typist()

    init(control: PhoneControl, screen: PhoneScreen) {
        self.control = control
        self.screen = screen
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        picture.videoGravity = .resizeAspect
        layer?.addSublayer(picture)
        typist.onText = { [weak control] in control?.touch(["k": "text", "s": $0]) }
        typist.frame = .zero
        addSubview(typist)
        let note = NoteHost(rootView: PhoneScreenNote(screen: screen))
        note.frame = bounds
        note.autoresizingMask = [.width, .height]
        addSubview(note)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
    }

    /// Returns false when it needs a picture that stands on its own.
    func show(_ sample: CMSampleBuffer) -> Bool {
        if picture.status == .failed { picture.flush(); return false }
        picture.enqueue(sample)
        return true
    }

    func clear() { picture.flushAndRemoveImage() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var works: Bool { screen.state == .showing && screen.canControl }

    /// Where on the phone, or nil beside the picture.
    private func point(_ e: NSEvent, clamped: Bool = false) -> (Double, Double)? {
        let size = screen.size
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        guard scale > 0 else { return nil }
        let shown = CGRect(x: bounds.midX - size.width * scale / 2, y: bounds.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
        let p = convert(e.locationInWindow, from: nil)
        guard clamped || shown.contains(p) else { return nil }
        let x = (p.x - shown.minX) / shown.width, y = 1 - (p.y - shown.minY) / shown.height
        return (Double(min(max(x, 0), 1)), Double(min(max(y, 0), 1)))
    }

    private func go(to p: (Double, Double)) { control.touch(["k": "to", "x": p.0, "y": p.1]) }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard works, let p = point(e) else { return }
        control.finishScroll()
        go(to: p)
        control.button(true)
    }
    override func mouseDragged(with e: NSEvent) { if works, control.pressed, let p = point(e, clamped: true) { go(to: p) } }
    override func mouseUp(with e: NSEvent) { if control.pressed { control.button(false) } }
    override func rightMouseDown(with e: NSEvent) { if works { control.action("back") } }
    override func otherMouseDown(with e: NSEvent) { if works { control.action("home") } }
    override func scrollWheel(with e: NSEvent) {
        guard works, let p = point(e, clamped: true) else { return }
        if e.phase.contains(.began) || e.phase.isEmpty { go(to: p) }
        control.scroll(e)
    }
    override func keyDown(with e: NSEvent) { if works { control.key(e, typist: typist) } }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // ⌘W and ⌘Q stay the Mac's; ⌘H and copying go to the phone.
        guard works, window?.isKeyWindow == true, e.modifierFlags.contains(.command),
              PhoneControl.shortcuts[e.charactersIgnoringModifiers?.lowercased() ?? ""] != nil else { return super.performKeyEquivalent(with: e) }
        control.key(e, typist: typist)
        return true
    }
}

/// Only its buttons take clicks; the rest goes to the picture below.
private final class NoteHost: NSHostingView<PhoneScreenNote> {
    override func hitTest(_ point: NSPoint) -> NSView? { rootView.screen.state == .showing ? nil : super.hitTest(point) }
}

private struct PhoneScreenNote: View {
    @ObservedObject var screen: PhoneScreen

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if screen.state == .showing {
                if !screen.canControl {
                    Text("To click and type here, turn on “DroidDrop: control from your Mac” in the phone's Accessibility settings.")
                        .font(.callout).multilineTextAlignment(.center).padding(10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10)).padding(12)
                }
            } else {
                VStack(spacing: 12) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                    if screen.state == .asking { ProgressView().controlSize(.small) }
                    if [.refused, .ended, .lost].contains(screen.state) { Button("Ask Again") { screen.ask() }.buttonStyle(.borderedProminent) }
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var title: String {
        switch screen.state {
        case .refused: return "The phone said no"
        case .ended: return "The phone stopped showing its screen"
        case .lost: return "The phone isn't connected right now"
        default: return "Look at your phone"
        }
    }

    private var detail: String {
        switch screen.state {
        case .refused: return "Android asks this every time."
        case .ended: return "That also happens when the phone is locked."
        case .lost: return "Try again when it's back."
        default: return "Unlock it, tap the notification from DroidDrop if there is one, and choose to share the screen. Android asks this every time."
        }
    }
}
