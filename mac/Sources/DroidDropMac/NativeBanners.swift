import AppKit
import ApplicationServices

/// Where macOS's own notifications are, so that a window of ours can make room for them. macOS only tells that to an
/// app that may use Accessibility; without that there's nothing to see here. It looks at places, never at contents.
@MainActor
final class NativeBanners {
    /// How far down the screen they reach, in points from the top of the main screen; nil when there are none.
    private(set) var bottom: CGFloat?
    var changed: (() -> Void)?
    private var observer: AXObserver?
    private var timer: Timer?
    private static let owner = "com.apple.notificationcenterui"
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Only for as long as there's something to move.
    func start() {
        guard timer == nil, Self.isAllowed else { return }
        watch()
        read()
        // For what macOS doesn't tell about, and for when its Notification Center starts again.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.read() } }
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
        let now = app.flatMap { Self.frames(in: $0).map(\.maxY).max() }
        guard now != bottom else { return }
        bottom = now
        changed?()
    }

    private static func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    /// Of every notification on the screen, from the top left of the main screen.
    private static func frames(in e: AXUIElement, depth: Int = 0) -> [CGRect] {
        if let kind = value(e, kAXSubroleAttribute) as? String, kind.hasPrefix("AXNotificationCenter") {
            var p = CGPoint.zero, s = CGSize.zero
            guard let position = value(e, kAXPositionAttribute), let size = value(e, kAXSizeAttribute),
                  AXValueGetValue(position as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return [] }
            return [CGRect(origin: p, size: s)]
        }
        guard depth < 6 else { return [] }
        let inside = value(e, depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute) as? [AXUIElement] ?? []
        return inside.flatMap { frames(in: $0, depth: depth + 1) }
    }
}
