import Foundation

/// Lets DroidDrop receive photos while the Mac sleeps or the lid is closed.
///
/// A sleeping Mac runs no apps, so this installs a tiny root helper (a LaunchDaemon,
/// after the user's password) that schedules wake-ups and keeps the Mac awake for a
/// short window after each one. See helper/photosync-sleephelper.sh.
enum SleepHelper {
    static let label = "com.photosync.sleephelper"
    static let installedScript = "/Library/PrivilegedHelperTools/\(label)"
    static let installedPlist = "/Library/LaunchDaemons/\(label).plist"
    static let logFile = "/Library/Logs/PhotoSync-sleephelper.log"
    static let configURL = Store.supportDir.appendingPathComponent("sleepsync.conf")
    static let activityURL = Store.supportDir.appendingPathComponent("activity")
    static let releaseURL = Store.supportDir.appendingPathComponent("release")

    /// Tells the helper the phone is done and Photos has everything: sleep now.
    static func release() {
        try? String(Int(Date().timeIntervalSince1970)).write(to: releaseURL, atomically: true, encoding: .utf8)
    }

    enum HelperError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case let .message(m) = self { return m }; return nil }
    }

    private static var bundledScript: URL? {
        Bundle(for: Store.self).url(forResource: "photosync-sleephelper", withExtension: "sh")
    }

    private static func version(ofScriptAt path: String) -> Int? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("# HELPER_VERSION=") }) else { return nil }
        return Int(line.dropFirst("# HELPER_VERSION=".count))
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: installedPlist) }

    /// Installed, but an older version than the one inside this app.
    static var needsUpdate: Bool {
        guard isInstalled, let bundled = bundledScript else { return false }
        return (version(ofScriptAt: installedScript) ?? 0) < (version(ofScriptAt: bundled.path) ?? 0)
    }

    /// Writes the settings the helper reads (plain key=value, numbers only).
    static func writeConfig(enabled: Bool, intervalMinutes: Int, windowSeconds: Int, minBattery: Int, skipSession: Bool, requireAC: Bool) {
        let text = "enabled=\(enabled ? 1 : 0)\ninterval=\(intervalMinutes)\nwindow=\(windowSeconds)\nminbattery=\(minBattery)\nskipsession=\(skipSession ? 1 : 0)\nrequireac=\(requireAC ? 1 : 0)\n"
        try? text.write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// Asks for the admin password once and installs (or updates) the helper.
    static func install() throws {
        guard let script = bundledScript else { throw HelperError.message("Helper missing from the app bundle.") }
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: "/tmp/photosync-helper-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        try fm.copyItem(at: script, to: tmp.appendingPathComponent("helper"))
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/bash", installedScript, configURL.path, activityURL.path, Store.phonesURL.path, releaseURL.path],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Background",
            "StandardOutPath": logFile,
            "StandardErrorPath": logFile,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: tmp.appendingPathComponent("daemon.plist"))

        let t = tmp.path
        try runAsAdmin("""
        mkdir -p /Library/PrivilegedHelperTools && \
        launchctl bootout system/\(label) 2>/dev/null; \
        cp '\(t)/helper' '\(installedScript)' && chown root:wheel '\(installedScript)' && chmod 755 '\(installedScript)' && \
        cp '\(t)/daemon.plist' '\(installedPlist)' && chown root:wheel '\(installedPlist)' && chmod 644 '\(installedPlist)' && \
        launchctl bootstrap system '\(installedPlist)'
        """, prompt: "DroidDrop wants to install a small helper that wakes your Mac to receive photos while it sleeps.")
    }

    /// Removes the helper and makes sure the Mac can sleep normally again.
    static func uninstall() throws {
        try runAsAdmin("""
        launchctl bootout system/\(label) 2>/dev/null; \
        rm -f '\(installedPlist)' '\(installedScript)'; \
        pmset -a disablesleep 0
        """, prompt: "DroidDrop wants to remove its sleep helper.")
    }

    private static func runAsAdmin(_ shell: String, prompt: String) throws {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with prompt \"\(prompt)\" with administrator privileges"
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { throw HelperError.message("Couldn't prepare the installer.") }
        script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int
            if code == -128 { throw HelperError.message("Cancelled.") }
            throw HelperError.message(error[NSAppleScript.errorMessage] as? String ?? "The installer failed.")
        }
    }
}

/// Tells the helper "a phone is busy with me" so it doesn't put the Mac to sleep mid-transfer.
enum ActivityStamp {
    private static let lock = NSLock()
    private static var lastWrite: TimeInterval = 0

    static func touch() {
        let now = Date().timeIntervalSince1970
        lock.lock()
        let due = now - lastWrite >= 5
        if due { lastWrite = now }
        lock.unlock()
        guard due else { return }
        try? String(Int(now)).write(to: SleepHelper.activityURL, atomically: true, encoding: .utf8)
    }
}
