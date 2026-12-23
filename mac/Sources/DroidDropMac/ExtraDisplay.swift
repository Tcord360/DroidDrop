import AppKit

/// A display that this Mac gets for the phone to show, next to its real ones. PhoneDisplay/main.m makes it and
/// has to keep running for it.
@MainActor
final class ExtraDisplay {
    /// What the phone can show, and how much has to fit on it.
    struct Size: Equatable {
        /// The phone's own pixels, which the video is made for.
        let pixels: CGSize
        /// What macOS lays out its windows in.
        let points: CGSize

        /// `tall` is the height in points. More makes everything smaller.
        init?(width: Double, height: Double, tall: Double) {
            guard width.isFinite, height.isFinite, tall.isFinite, (320...8192).contains(width), (320...8192).contains(height),
                  (0.25...4).contains(width / height) else { return nil }
            func even(_ v: Double) -> Double { (v / 2).rounded() * 2 }
            let tall = even(min(max(tall, 400), 1600))
            pixels = CGSize(width: even(width), height: even(height))
            points = CGSize(width: even(tall * width / height), height: tall)
        }
    }
    enum Answer { case ready(CGDirectDisplayID), failed }

    /// How long it stays when the phone is gone or locked. Taking it away moves every window that's on it.
    static let patience: TimeInterval = 60

    private let program: URL?
    private var process: Process?
    private var input: Pipe?
    private var size: Size?
    private var id: CGDirectDisplayID?
    /// The one before, until macOS has let go of it.
    private var old: CGDirectDisplayID?
    private var watch: Timer?
    private var leaving: Timer?

    init(program: URL? = Bundle(for: Store.self).url(forResource: "PhoneDisplay", withExtension: nil)) {
        self.program = program
    }

    /// Makes it, or keeps the one that's there if it fits. `asks` is called when macOS seems to be asking what to do with it.
    func show(_ wanted: Size, name: String, asks: @escaping () -> Void, then: @escaping (Answer) -> Void) {
        leaving?.invalidate()
        leaving = nil
        watch?.invalidate()
        if process?.isRunning != true || size != wanted { end() }
        let start = Date()
        var asked = false, unmirrored = false
        func look() {
            if process == nil {
                // Two at once confuse ScreenCaptureKit.
                if let old, Self.online().contains(old), Date().timeIntervalSince(start) < 5 { return }
                old = nil
                guard launch(wanted, name) else { return finish(.failed) }
            }
            guard process?.isRunning == true, Date().timeIntervalSince(start) < 90 else { end(); return finish(.failed) }
            guard let id else { return }
            if !unmirrored, Self.online().contains(id), CGDisplayIsInMirrorSet(id) != 0 {
                unmirrored = true
                extend(id)
            } else if Self.active().contains(id), CGDisplayIsInMirrorSet(id) == 0 {
                return finish(.ready(id))
            }
            if !asked, Date().timeIntervalSince(start) > 3 { asked = true; asks() }
        }
        func finish(_ answer: Answer) {
            watch?.invalidate()
            watch = nil
            then(answer)
        }
        watch = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated { look() } }
    }

    /// The phone may be back in a moment.
    func endSoon() {
        guard process != nil, leaving == nil else { return }
        watch?.invalidate()
        watch = nil
        leaving = Timer.scheduledTimer(withTimeInterval: Self.patience, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        leaving?.invalidate()
        leaving = nil
        watch?.invalidate()
        watch = nil
        guard let process else { return }
        try? input?.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        old = id
        self.process = nil
        input = nil
        size = nil
        id = nil
    }

    private func launch(_ wanted: Size, _ name: String) -> Bool {
        guard let program else { return false }
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = program
        p.arguments = [name.isEmpty ? "Phone" : String(name.prefix(60)), "\(Int(wanted.points.width))", "\(Int(wanted.points.height))"]
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] file in
            let text = String(decoding: file.availableData, as: UTF8.self)
            guard !text.isEmpty else { file.readabilityHandler = nil; return }
            NSLog("The phone's display: %@", text.trimmingCharacters(in: .whitespacesAndNewlines))
            guard text.hasPrefix("display "), let n = UInt32(text.dropFirst(8).prefix { $0.isNumber }) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.process === p { self.id = n } } }
        }
        do { try p.run() } catch { return false }
        process = p
        input = stdin
        size = wanted
        return true
    }

    /// A display of its own, also if macOS put a copy of another one on it.
    private func extend(_ id: CGDirectDisplayID) {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return }
        CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay)
        CGCompleteDisplayConfiguration(config, .forSession)
    }

    private static func online() -> [CGDirectDisplayID] { list(CGGetOnlineDisplayList) }
    static func active() -> [CGDirectDisplayID] { list(CGGetActiveDisplayList) }

    private static func list(_ get: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError) -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        _ = get(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }
}
