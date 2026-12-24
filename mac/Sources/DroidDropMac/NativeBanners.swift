import AppKit
import ApplicationServices

/// Where macOS's own notifications are, so that a window of ours can make room for them. macOS only tells that to an
/// app that may use Accessibility; without that there's nothing to see here. It looks at places, and only reads what a
/// notification says for someone who turned on hiding the ones that come in twice.
@MainActor
final class NativeBanners {
    /// How far down the screen they reach, in points from the top of the main screen; nil when there are none.
    private(set) var bottom: CGFloat?
    var changed: (() -> Void)?
    /// Gets every notification on the screen, with what it says, each time something changes there.
    var contents: (([TwinNotes.Banner]) -> Void)?
    private var observer: AXObserver?
    private var watched: pid_t = 0
    private var timer: Timer?
    private static let owner = "com.apple.notificationcenterui"
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Only for as long as there's something to move.
    func start(every seconds: TimeInterval = 0.5) {
        guard timer == nil, Self.isAllowed else { return }
        watch()
        read()
        // For what macOS doesn't tell about, and for when its Notification Center starts again.
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.read() } }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        bottom = nil
    }

    private var app: AXUIElement? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.owner).first.map {
            let e = AXUIElementCreateApplication($0.processIdentifier)
            AXUIElementSetMessagingTimeout(e, 0.2) // it must never hold up an alarm
            return e
        }
    }

    private func watch() {
        guard let app else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(app, &pid)
        watched = pid
        var made: AXObserver?
        let told: AXObserverCallback = { _, _, _, me in
            guard let me else { return }
            let banners = Unmanaged<NativeBanners>.fromOpaque(me).takeUnretainedValue()
            MainActor.assumeIsolated { banners.read() }
        }
        guard AXObserverCreate(pid, told, &made) == .success, let made else { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXLayoutChangedNotification, kAXUIElementDestroyedNotification, kAXCreatedNotification] {
            AXObserverAddNotification(made, app, name as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
        observer = made
    }

    private func read() {
        guard timer != nil || observer != nil else { return }
        // Its Notification Center can start again, and then the old one says nothing anymore.
        if let now = NSRunningApplication.runningApplications(withBundleIdentifier: Self.owner).first?.processIdentifier, now != watched {
            if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
            observer = nil
            watch()
        }
        if let contents, let app {
            contents(Self.banners(in: app).map(Self.says))
        }
        let now = app.flatMap { Self.frames(in: $0).map(\.maxY).max() }
        guard now != bottom else { return }
        bottom = now
        changed?()
    }

    private static func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    /// Every notification on the screen.
    private static func banners(in e: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        if let kind = value(e, kAXSubroleAttribute) as? String, kind.hasPrefix("AXNotificationCenter") { return [e] }
        guard depth < 6 else { return [] }
        let inside = value(e, depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute) as? [AXUIElement] ?? []
        return inside.flatMap { banners(in: $0, depth: depth + 1) }
    }

    /// Of every notification on the screen, from the top left of the main screen.
    private static func frames(in e: AXUIElement) -> [CGRect] {
        banners(in: e).compactMap { b in
            var p = CGPoint.zero, s = CGSize.zero
            guard let position = value(b, kAXPositionAttribute), let size = value(b, kAXSizeAttribute),
                  AXValueGetValue(position as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
            return CGRect(origin: p, size: s)
        }
    }

    /// The description starts with the app's name; the title, subtitle and text are marked as such.
    private static func says(_ b: AXUIElement) -> TwinNotes.Banner {
        var parts: [String: String] = [:]
        func look(_ e: AXUIElement, _ depth: Int) {
            if value(e, kAXRoleAttribute) as? String == kAXStaticTextRole, let text = value(e, kAXValueAttribute) as? String {
                parts[value(e, kAXIdentifierAttribute) as? String ?? "other"] = text
            }
            guard depth < 4 else { return }
            for inside in value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { look(inside, depth + 1) }
        }
        look(b, 0)
        let description = value(b, kAXDescriptionAttribute) as? String ?? ""
        return TwinNotes.Banner(id: value(b, kAXIdentifierAttribute) as? String ?? description,
                                app: description.components(separatedBy: ", ")[0], title: parts["title"] ?? "", text: parts["body"] ?? "")
    }
}
