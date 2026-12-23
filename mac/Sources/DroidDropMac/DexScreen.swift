import AppKit
import AVFoundation
import Network
import SwiftUI

/// Samsung DeX in a window, or on the whole screen, with this Mac's trackpad and keyboard. The phone's side is dex/DexServer.kt,
/// which this starts over adb: only that may make a display DeX starts on. So it needs USB debugging, and isn't part of the
/// connection the rest uses.
@MainActor
final class DexScreen: NSObject, ObservableObject, NSWindowDelegate {
    enum State: Equatable {
        case off
        /// adb, Android's tool for this, isn't on this Mac.
        case noTool, gettingTool
        /// Waiting for the phone to be plugged in, or for the person to allow this Mac on it.
        case plugIn, allow
        case starting, showing, ended
        case failed(String)
    }

    /// How big things are in DeX.
    enum Zoom: String, CaseIterable, Identifiable {
        case more, standard, larger
        var id: String { rawValue }
        var label: String {
            switch self {
            case .more: return "More Space"
            case .standard: return "Standard"
            case .larger: return "Larger Text"
            }
        }
        var factor: Double { self == .more ? 0.8 : self == .larger ? 1.25 : 1 }
    }

    @Published private(set) var state = State.off
    @Published private(set) var phone: LinkedPhone?
    /// The phone is locked, and DeX with it.
    @Published private(set) var isLocked = false
    @Published private(set) var isControlling = false
    @Published private(set) var problem: String?
    @Published var zoom: Zoom {
        didSet { if !isPreview, zoom != oldValue { AppDefaults.store.set(zoom.rawValue, forKey: "dexZoom"); if state == .showing { start() } } }
    }
    /// For the tests: how many pictures came in, and what DeX runs on.
    private(set) var pictures = 0
    private(set) var size = CGSize(width: 1920, height: 1200)
    private(set) var way = ""

    private let isPreview: Bool
    private var window: NSWindow?
    private var view: DexView?
    private var feed: PhoneScreen.Feed?
    private var connection: NWConnection?
    private var search: Task<Void, Never>?
    private var run = UUID()
    private var hands = DexHands()
    private var monitor: Any?
    private var fullScreen: Bool {
        get { AppDefaults.store.object(forKey: "dexFullScreen") as? Bool ?? true }
        set { AppDefaults.store.set(newValue, forKey: "dexFullScreen") }
    }

    init(preview: Bool) {
        isPreview = preview
        zoom = AppDefaults.store.string(forKey: "dexZoom").flatMap { Zoom(rawValue: $0) } ?? .standard
    }

    // MARK: Start and stop

    func start(_ phone: LinkedPhone) {
        if self.phone?.id == phone.id, state == .showing || state == .starting {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            return
        }
        self.phone = phone
        show()
        start()
    }

    func start() {
        hangUp()
        guard let phone else { return }
        state = .starting
        problem = nil
        isLocked = false
        let mine = run
        search = Task { [weak self] in
            var tried = false
            while !Task.isCancelled {
                guard await Adb.startServer() else {
                    guard let self, self.run == mine else { return }
                    return self.state = .noTool
                }
                let all = await Adb.devices()
                guard let self, self.run == mine, !Task.isCancelled else { return }
                if let device = Self.pick(phone.name, from: all) {
                    self.state = .starting
                    await self.connect(device.serial, mine)
                    return
                }
                let asks = all.contains { $0.usb && $0.state == "unauthorized" }
                // It takes adb a moment to see what's plugged in.
                if tried || asks { self.state = asks ? .allow : .plugIn }
                tried = true
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// The phone called `name`, for example "samsung SM-S721B": the one on a cable if it's there twice.
    nonisolated static func pick(_ name: String, from all: [Adb.Device]) -> Adb.Device? {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let same = all.filter(\.isReady).sorted { $0.usb && !$1.usb }.filter { d in d.model.map { !$0.isEmpty && plain(name).contains(plain($0)) } ?? false }
        return same.first
    }

    nonisolated static func command(_ size: CGSize, dpi: Int) -> String {
        "exec:CLASSPATH=$(pm path com.photosync.android | head -n 1 | cut -d: -f2) exec app_process / com.photosync.android.dex.DexServer "
            + "\(Int(size.width))x\(Int(size.height))/\(dpi) 2>/dev/null"
    }

    /// As many pixels as the screen has, up to what the phone can film smoothly, and things about as big as on the Mac.
    nonisolated static func shape(points: CGSize, pixelsPerPoint: CGFloat, zoom: Double) -> (CGSize, dpi: Int) {
        let scale = min(pixelsPerPoint, 2560 / max(points.width, points.height))
        func step(_ v: CGFloat) -> CGFloat { (v * scale / 16).rounded(.down) * 16 }
        return (CGSize(width: step(points.width), height: step(points.height)), Int((160 * scale * zoom).rounded()))
    }

    private func connect(_ serial: String, _ mine: UUID) async {
        let screen = window?.screen ?? NSScreen.main
        var points = screen?.frame.size ?? CGSize(width: 1470, height: 956)
        points.height -= screen?.safeAreaInsets.top ?? 0 // beside the camera nothing shows
        let (size, dpi) = Self.shape(points: points, pixelsPerPoint: screen?.backingScaleFactor ?? 2, zoom: zoom.factor)
        do {
            let c = try await Adb.open(Self.command(size, dpi: dpi), on: serial)
            guard run == mine else { return c.cancel() }
            connection = c
            let feed = PhoneScreen.Feed()
            self.feed = feed
            feed.onFormat = { [weak self] size in MainActor.assumeIsolated { self?.formatChanged(size, mine) } }
            feed.onPicture = { [weak self] sample in MainActor.assumeIsolated { self?.show(sample, mine) } }
            feed.opened(send: { [weak c] m, _ in c.map { Self.send(m, $0) } }, close: { [weak c] in c?.cancel() })
            Self.receive(c, feed, heard: { [weak self] m in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(m, mine) } }
            }, ended: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(mine) } }
            })
        } catch {
            guard run == mine else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func hangUp() {
        letGo()
        run = UUID()
        search?.cancel()
        search = nil
        feed = nil
        connection?.cancel()
        connection = nil
    }

    func stop() {
        hangUp()
        state = .off
        phone = nil
        let w = window
        window = nil
        view = nil
        w?.delegate = nil
        w?.close()
    }

    // MARK: The phone

    /// Messages are framed like the ones of LinkServer, but adb is what keeps them private.
    nonisolated private static func send(_ m: LinkMessage, _ c: NWConnection) {
        let body = m.encoded()
        var out = Data(capacity: body.count + 4)
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { out.append(contentsOf: $0) }
        c.send(content: out + body, completion: .contentProcessed { _ in })
    }

    nonisolated private static func receive(_ c: NWConnection, _ feed: PhoneScreen.Feed, heard: @escaping (LinkMessage) -> Void, ended: @escaping () -> Void) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, _, _ in
            guard let data, data.count == 4 else { c.cancel(); return ended() }
            let n = data.reduce(0) { $0 << 8 | Int($1) }
            // Anything else isn't from us, but words from the phone's shell.
            guard (4...(32 << 20)).contains(n) else { c.cancel(); return ended() }
            c.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, _ in
                guard let data, data.count == n, let m = try? LinkMessage(decoding: data) else { c.cancel(); return ended() }
                if ["format", "frame"].contains(m.type) { feed.received(m) } else { heard(m) }
                receive(c, feed, heard: heard, ended: ended)
            }
        }
    }

    private func heard(_ m: LinkMessage, _ which: UUID) {
        guard which == run else { return }
        switch m.type {
        case "dex": way = m.header["way"] as? String ?? ""
        case "locked": isLocked = m.header["on"] as? Bool ?? false
        case "error":
            hangUp()
            switch m.header["code"] as? String {
            case "old-one-ui": state = .failed("This phone needs One UI 8 or newer for DeX on a Mac.")
            case "old-android": state = .failed("This phone needs Android 16 or newer for this.")
            default: state = .failed("The phone couldn't start it: \(m.header["error"] as? String ?? "it didn't say why").")
            }
        default: break
        }
    }

    private func ended(_ which: UUID) {
        guard which == run else { return }
        let started = state == .showing
        hangUp()
        view?.clear()
        state = started ? .ended : .failed("Make sure DroidDrop on the phone is up to date, then try again.")
    }

    private func formatChanged(_ size: CGSize, _ which: UUID) {
        guard which == run else { return }
        self.size = size
        window?.contentAspectRatio = size
        guard state != .showing else { return }
        state = .showing
        if fullScreen, let window, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } else { catchPointer() }
    }

    private func show(_ sample: CMSampleBuffer, _ which: UUID) {
        guard which == run else { return }
        pictures += 1
        if view?.show(sample) == false { feed?.askKeyFrame() }
    }

    private func tell(_ all: [[String: Any]]) {
        guard let connection else { return }
        for m in all { Self.send(LinkMessage(m), connection) }
    }

    // MARK: The pointer

    /// From here on the trackpad and keyboard are DeX's, until ⌃⌥. Only while the window really gets the keys.
    func catchPointer() {
        guard state == .showing, !isControlling, let window, window.isKeyWindow, NSApp.isActive, let view else { return }
        isControlling = true
        hands = DexHands()
        hands.scale = size.width / max(view.pictureFrame.width, 1)
        let middle = window.convertPoint(toScreen: NSPoint(x: view.frame.midX, y: view.frame.midY))
        CGWarpMouseCursorPosition(CGPoint(x: middle.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - middle.y))
        CGAssociateMouseAndMouseCursorPosition(0)
        NSCursor.hide()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
        ]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
    }

    /// Gives the pointer back to the Mac. DeX keeps showing.
    func letGo() {
        guard isControlling else { return }
        isControlling = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        tell(hands.letGo())
    }

    /// Returns whether the event was for DeX.
    func handle(_ e: NSEvent) -> Bool {
        guard isControlling else { return false }
        if e.type == .flagsChanged, e.modifierFlags.intersection([.control, .option, .command, .shift]) == [.control, .option] {
            letGo()
            return true
        }
        guard let all = hands.message(e) else { return false }
        tell(all)
        return true
    }

    // MARK: The window

    private func show() {
        guard !isPreview else { return }
        if window == nil {
            let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
            let content = DexView(dex: self)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: screen.width * 0.8, height: screen.width * 0.8 / 1.6),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.contentView = content
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.backgroundColor = .black
            w.minSize = NSSize(width: 480, height: 320)
            w.collectionBehavior = [.fullScreenPrimary]
            w.acceptsMouseMovedEvents = true
            w.center()
            window = w
            view = content
        }
        window?.title = "DeX on \(phone?.name ?? "Phone")"
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(view)
    }

    func windowWillClose(_ notification: Notification) { DispatchQueue.main.async { self.stop() } }
    func windowDidResignKey(_ notification: Notification) { letGo() }
    func windowDidResize(_ notification: Notification) {
        if isControlling, let view { hands.scale = size.width / max(view.pictureFrame.width, 1) }
    }
    func windowDidEnterFullScreen(_ notification: Notification) { fullScreen = true; catchPointer() }
    func windowDidExitFullScreen(_ notification: Notification) { if state == .showing { fullScreen = false } }

    // MARK: Getting adb

    /// Google's own download, with only adb kept, in this app's folder where Adb.tool looks.
    func getTool() {
        guard state == .noTool else { return }
        state = .gettingTool
        problem = nil
        let mine = run
        Task { [weak self] in
            let error = await Self.download()
            guard let self, self.run == mine, self.state == .gettingTool else { return }
            if let error { self.problem = error; self.state = .noTool } else { self.start() }
        }
    }

    nonisolated private static func download() async -> String? {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            let (zip, answer) = try await URLSession.shared.download(from: URL(string: "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip")!)
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { return "Google's download isn't available right now." }
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            // adb has to be Google's, whoever sent the file.
            let unpacked = work.appendingPathComponent("platform-tools/adb")
            guard await succeeds("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]),
                  await succeeds("/usr/bin/codesign", ["--verify", "--strict", "-R=anchor apple generic and certificate leaf[subject.OU] = EQHXZ8M8AV", unpacked.path])
            else { return "The download isn't what it should be." }
            let folder = Store.supportDir.appendingPathComponent("platform-tools", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("adb")
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: unpacked, to: target)
            return nil
        } catch { return error.localizedDescription }
    }

    nonisolated private static func succeeds(_ program: String, _ arguments: [String]) async -> Bool {
        await withCheckedContinuation { done in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: program)
            p.arguments = arguments
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { done.resume(returning: $0.terminationStatus == 0) }
            do { try p.run() } catch { p.terminationHandler = nil; done.resume(returning: false) }
        }
    }

    func loadPreviewData(_ phone: LinkedPhone, _ state: State) { self.phone = phone; self.state = state }
}

/// DeX's picture. A click on it gives DeX the pointer.
final class DexView: NSView {
    private let picture = AVSampleBufferDisplayLayer()
    private let dex: DexScreen

    init(dex: DexScreen) {
        self.dex = dex
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        picture.videoGravity = .resizeAspect
        layer?.addSublayer(picture)
        let note = DexNoteHost(rootView: DexNote(dex: dex))
        note.sizingOptions = [] // the window decides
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

    /// Where the picture is, without the black beside it.
    @MainActor var pictureFrame: CGRect { AVMakeRect(aspectRatio: dex.size, insideRect: bounds) }

    /// Returns false when it needs a picture that stands on its own.
    func show(_ sample: CMSampleBuffer) -> Bool {
        if picture.status == .failed { picture.flush(); return false }
        picture.enqueue(sample)
        return true
    }

    func clear() { picture.flushAndRemoveImage() }

    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { dex.catchPointer() }
    override func keyDown(with event: NSEvent) {} // no beep
}

/// Only its buttons take clicks; the rest goes to the picture below.
private final class DexNoteHost: NSHostingView<DexNote> {
    override func hitTest(_ point: NSPoint) -> NSView? { rootView.dex.state == .showing ? nil : super.hitTest(point) }
}

struct DexNote: View {
    @ObservedObject var dex: DexScreen
    @State private var showsHint = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if dex.state == .showing {
                if dex.isLocked { bubble("Unlock your phone to use DeX.") }
                else if !dex.isControlling { bubble("Click to use your trackpad and keyboard in DeX.") }
                else if showsHint { bubble("Press ⌃⌥ (Control and Option) to get your pointer back.") }
            } else {
                VStack(spacing: 12) {
                    Text(title).font(.title3.weight(.semibold))
                    if !steps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(i + 1).").monospacedDigit()
                                    Text(.init(step)).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    if !detail.isEmpty { Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    if let problem = dex.problem { Text(problem).foregroundStyle(.orange).multilineTextAlignment(.center) }
                    switch dex.state {
                    case .starting, .gettingTool, .plugIn, .allow: ProgressView().controlSize(.small)
                    case .noTool: Button("Get It from Google") { dex.getTool() }.buttonStyle(.borderedProminent)
                    case .ended, .failed: Button("Try Again") { dex.start() }.buttonStyle(.borderedProminent)
                    default: EmptyView()
                    }
                }
                .frame(maxWidth: 460)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: dex.isControlling) { on in
            showsHint = on
            if on { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { showsHint = false } }
        }
    }

    private func bubble(_ text: String) -> some View {
        Text(text).font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule()).padding(14)
    }

    private var title: String {
        switch dex.state {
        case .noTool: return "DeX needs a small tool from Google"
        case .gettingTool: return "Getting it…"
        case .plugIn: return "Connect your phone with a USB cable"
        case .allow: return "Look at your phone"
        case .ended: return "DeX stopped"
        case .failed: return "DeX didn't start"
        default: return "Starting DeX…"
        }
    }

    private var detail: String {
        switch dex.state {
        case .noTool: return "It's called adb, and it lets this Mac start DeX on the phone. By getting it you agree to Google's terms for the Android SDK Platform Tools."
        case .allow: return "Unlock it and allow USB debugging for this Mac. Choose “Always allow” to be asked only once."
        case .plugIn: return "This goes on by itself."
        case .ended: return "That happens when the cable comes out."
        case .failed(let why): return why
        default: return ""
        }
    }

    /// What has to be done once.
    private var steps: [String] {
        guard dex.state == .plugIn else { return [] }
        return [
            "On the phone, open **Settings › About phone › Software information** and tap **Build number** seven times.",
            "Go back to Settings, open **Developer options** at the bottom and turn on **USB debugging**.",
            "If that's grey, first turn off **Auto Blocker** in **Security and privacy**.",
            "Plug the phone into this Mac and allow it on the phone.",
        ]
    }
}
