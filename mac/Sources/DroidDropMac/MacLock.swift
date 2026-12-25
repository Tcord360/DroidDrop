import AppKit

/// Locks this Mac, when the phone asks.
enum MacLock {
    static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// What Lock Screen in the Apple menu does. macOS has no public way that works at once and without permissions;
    /// if this one is ever gone, turning the display off also locks a Mac that's set to ask for the password then.
    static func lock() {
        typealias Lock = @convention(c) () -> Int32
        if let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let found = dlsym(login, "SACLockScreenImmediate") {
            _ = unsafeBitCast(found, to: Lock.self)()
        } else {
            _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
        }
    }

    /// Calls back when it's locked or unlocked, by anyone.
    static func watch(_ changed: @escaping @MainActor () -> Void) {
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { changed() }
            }
        }
    }
}
