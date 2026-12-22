import AppKit
import Foundation

/// Updates the app from the "latest" GitHub release.
///
/// Settings are safe because they don't live inside the app: preferences are in
/// ~/Library/Preferences/com.photosync.mac.plist, paired phones and sync history in
/// ~/Library/Application Support/PhotoSync, and photos in the inbox folder. Only the
/// DroidDrop.app bundle is swapped. A backup of the settings is made first anyway.
enum Updater {
    static let base = URL(string: "https://github.com/Tcord360/DroidDrop/releases/download/latest/")!

    struct Release: Decodable {
        let build: Int
        let commit: String?
    }

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case let .message(m) = self { return m }; return nil }
    }

    static var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static func fetchLatest() async throws -> Release {
        var req = URLRequest(url: base.appendingPathComponent("version.json"))
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw UpdateError.message("No release has been published yet") }
        guard code == 200 else { throw UpdateError.message("GitHub replied \(code)") }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    /// Copies preferences, paired phones and history into Application Support/PhotoSync/Backups.
    @discardableResult
    static func backUpSettings() throws -> URL {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backups = Store.supportDir.appendingPathComponent("Backups", isDirectory: true)
        let dir = backups.appendingPathComponent("before-update-\(stamp)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["received.json", "devices.json", "linked-phones.json"] {
            let src = Store.supportDir.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) { try fm.copyItem(at: src, to: dir.appendingPathComponent(name)) }
        }
        if let id = Bundle.main.bundleIdentifier, let prefs = UserDefaults.standard.persistentDomain(forName: id) {
            (prefs as NSDictionary).write(to: dir.appendingPathComponent("preferences.plist"), atomically: true)
        }
        // Keep the five most recent backups.
        let all = (try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []
        for old in all.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).dropFirst(5) {
            try? fm.removeItem(at: old)
        }
        return dir
    }

    /// Downloads the new app, checks it, and prepares a swap that runs after we quit.
    /// Returns the script to launch; the caller then quits the app.
    static func prepareInstall(expectedBuild: Int) async throws -> URL {
        let fm = FileManager.default
        let currentApp = Bundle.main.bundleURL
        if currentApp.path.contains("/AppTranslocation/") {
            throw UpdateError.message("Move DroidDrop to your Applications folder first, then open it from there.")
        }
        guard fm.isWritableFile(atPath: currentApp.deletingLastPathComponent().path) else {
            throw UpdateError.message("DroidDrop can't write to \(currentApp.deletingLastPathComponent().path).")
        }

        let work = fm.temporaryDirectory.appendingPathComponent("DroidDropUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        // 1. Download the disk image.
        var req = URLRequest(url: base.appendingPathComponent("DroidDrop-mac.dmg"))
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (tmp, response) = try await URLSession.shared.download(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError.message("Download failed")
        }
        let dmg = work.appendingPathComponent("DroidDrop.dmg")
        try fm.moveItem(at: tmp, to: dmg)

        // 2. Copy the app out of the disk image.
        let mount = work.appendingPathComponent("mnt", isDirectory: true)
        let newApp = work.appendingPathComponent("DroidDrop.app", isDirectory: true)
        try await run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        do {
            guard let app = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }) else {
                throw UpdateError.message("There's no app in the download.")
            }
            try await run("/usr/bin/ditto", [app.path, newApp.path])
        } catch {
            try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            throw error
        }
        try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])

        // 3. Sanity checks: same app, really newer.
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              let buildString = info["CFBundleVersion"] as? String, let build = Int(buildString) else {
            throw UpdateError.message("The downloaded file isn't a valid DroidDrop app.")
        }
        guard build > currentBuild else {
            throw UpdateError.message("The download isn't newer than this version.")
        }
        _ = expectedBuild

        // 4. Script that swaps the bundles once this process has exited, then relaunches.
        let script = work.appendingPathComponent("swap.sh")
        let old = currentApp.path
        let backup = old + ".previous"
        let text = """
        #!/bin/bash
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf "\(backup)"
        if mv "\(old)" "\(backup)" && mv "\(newApp.path)" "\(old)"; then
            rm -rf "\(backup)"
        else
            [ -e "\(old)" ] || mv "\(backup)" "\(old)"
        fi
        xattr -dr com.apple.quarantine "\(old)" 2>/dev/null
        open "\(old)"
        rm -rf "\(work.path)"
        """
        try text.write(to: script, atomically: true, encoding: .utf8)
        return script
    }

    /// Starts the swap script (it outlives this process) and quits.
    @MainActor
    static func launchAndQuit(_ script: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script.path]
        try p.run()
        NSApplication.shared.terminate(nil)
    }

    private static func run(_ tool: String, _ args: [String]) async throws {
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                throw UpdateError.message("\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus))")
            }
        }.value
    }
}
