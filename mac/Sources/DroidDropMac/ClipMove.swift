import AppKit

/// Clipboard sync was a MacMod's tool of its own before it became part of DroidDrop. It keeps using
/// that tool's settings and paired phones; this makes sure the two never sync at the same time.
@MainActor
enum ClipMove {
    static let suite = "com.tcord360.macmods.clipboard"
    static let onKey = "on"
    private static let movedKey = "partOfDroidDrop"
    private static let oldToolKey = "tool.clipboard.enabled"

    /// Turns the old tool off, and takes over whether it was on. MacMod's starts DroidDrop before the
    /// old tool, so doing this while DroidDrop loads keeps the old one from starting at all.
    static func takeOver(from mods: UserDefaults = .standard, to clip: UserDefaults? = UserDefaults(suiteName: suite)) {
        if let clip, !clip.bool(forKey: movedKey) {
            if let wasOn = mods.object(forKey: oldToolKey) as? Bool { clip.set(wasOn, forKey: onKey) }
            clip.set(true, forKey: movedKey)
        }
        if mods.bool(forKey: oldToolKey) { mods.set(false, forKey: oldToolKey) }
    }

    /// Whether the old tool syncs now, so DroidDrop shouldn't.
    static var oldToolIsOn: Bool {
        if AppDefaults.embedded {
            return NSClassFromString("MMClipTool") != nil && UserDefaults.standard.bool(forKey: oldToolKey)
        }
        // The app by itself can't tell what MacMod's has on.
        return !NSRunningApplication.runningApplications(withBundleIdentifier: "com.tcord360.macmods").isEmpty
    }
}
