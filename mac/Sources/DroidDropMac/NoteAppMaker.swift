import AppKit
import UserNotifications

/// macOS shows every notification with the icon of the app that posts it. So that Gmail's have Gmail's icon, this
/// makes a tiny app per app on the phone, with its name and icon (mac/NoteApp), and lets that post them.
/// macOS asks once per app whether it may; until then, and if not, notifications come from this app as before.
@MainActor
final class NoteAppMaker {
    var onAction: ((_ action: String, _ info: [AnyHashable: Any], _ text: String?) -> Void)?
    /// Asks the phone for an app's icon; it comes back through `iconCame`.
    var askIcon: ((_ package: String, _ phoneID: String) -> Void)?

    private nonisolated static let out = Notification.Name("com.photosync.note.out")
    private let folder: URL
    /// The program in every notification app. Tests have none.
    private let program: URL?
    /// Apps this was tried for since the start: at most once each, so a refusal isn't asked about again and again.
    private var tried: Set<String> = []
    private var names: [String: String] = [:]
    private let work = DispatchQueue(label: "droiddrop.noteapps")
    private var observer: NSObjectProtocol?
    private var count = 0

    init(folder: URL = Store.supportDir, program: URL? = Bundle(for: Store.self).url(forResource: "NoteApp", withExtension: nil)) {
        self.folder = folder.appendingPathComponent("Notification Apps", isDirectory: true)
        self.program = program
    }

    var isPossible: Bool { program != nil }

    func start() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: Self.out, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readOut() }
        }
        readOut()
    }

    // MARK: Showing

    /// False when this app has to show it itself.
    func show(_ content: UNNotificationContent, _ id: String, _ note: PhoneNote, from phoneID: String) -> Bool {
        guard isPossible, let home = home(note.package) else { return false }
        names[note.package] = note.app
        let app = app(note.package)
        if app == nil || Self.version(home) != version(note.app) {
            if tried.insert(note.package).inserted { askIcon?(note.package, phoneID) }
            return false
        }
        guard answer(note.package) == true else {
            // Allowed in System Settings since? The app itself finds out.
            if tried.insert(note.package).inserted { launch(note.package) }
            return false
        }
        var m: [String: Any] = ["id": id, "title": content.title, "subtitle": content.subtitle, "body": content.body,
                                "thread": content.threadIdentifier, "reply": note.canReply]
        var info = content.userInfo as? [String: Any] ?? [:]
        info["link"] = (info["link"] as? Data)?.base64EncodedString()
        info["host"] = Bundle.main.bundlePath
        m["info"] = info
        if note.isPhoto == true, !note.icon.isEmpty {
            let picture = FileManager.default.temporaryDirectory.appendingPathComponent("dropdroid-\(UUID().uuidString).png")
            if (try? note.icon.write(to: picture)) != nil { m["picture"] = picture.path }
        }
        return tell(note.package, m)
    }

    // MARK: Alarms

    /// Not an app on the phone: this one is for its alarms, with a ringing clock as its icon.
    nonisolated static let alarm = "com.photosync.alarm"

    /// Makes it, and has macOS ask about it, before the first alarm rings.
    func prepareAlarm() {
        guard isPossible, let home = home(Self.alarm) else { return }
        names[Self.alarm] = "Alarm"
        guard tried.insert(Self.alarm).inserted else { return }
        if app(Self.alarm) == nil || Self.version(home) != version("Alarm") {
            if let icon = PhoneAlarms.icon() { iconCame(Self.alarm, icon) }
        } else if answer(Self.alarm) != true { launch(Self.alarm) }
    }

    func showAlarm(_ content: UNNotificationContent, _ id: String) -> Bool {
        prepareAlarm()
        guard isPossible, let home = home(Self.alarm), Self.version(home) == version("Alarm"), answer(Self.alarm) == true else { return false }
        var info = content.userInfo as? [String: Any] ?? [:]
        info["host"] = Bundle.main.bundlePath
        return tell(Self.alarm, ["id": id, "title": content.title, "body": content.body, "thread": content.threadIdentifier,
                                 "alarm": true, "info": info])
    }

    func removeAlarm(_ id: String) {
        if answer(Self.alarm) == true { _ = tell(Self.alarm, ["remove": [id]]) }
    }

    func remove(_ id: String, key: String) {
        // Android's key: user|package|number|tag|uid
        let parts = key.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count > 1, answer(String(parts[1])) == true else { return }
        _ = tell(String(parts[1]), ["remove": [id]])
    }

    func removeAll() {
        for package in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where package != Self.alarm && answer(package) == true {
            _ = tell(package, ["removeAll": true])
        }
    }

    private func tell(_ package: String, _ m: [String: Any]) -> Bool {
        guard let home = home(package), app(package) != nil, let data = try? JSONSerialization.data(withJSONObject: m) else { return false }
        count += 1
        let name = String(format: "%013d-%06d.json", Int(Date().timeIntervalSince1970 * 1000), count)
        guard (try? data.write(to: home.appendingPathComponent("in/" + name), options: .atomic)) != nil else { return false }
        launch(package)
        return true
    }

    /// Starts it, or tells it to look again when it's running.
    private func launch(_ package: String) {
        guard let app = app(package) else { return }
        let how = NSWorkspace.OpenConfiguration()
        how.activates = false
        how.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: how)
    }

    // MARK: What the person did

    private func readOut() {
        let fm = FileManager.default
        for package in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let out = home(package)?.appendingPathComponent("out", isDirectory: true) else { continue }
            for name in ((try? fm.contentsOfDirectory(atPath: out.path)) ?? []).sorted() where name.hasSuffix(".json") {
                let file = out.appendingPathComponent(name)
                let made = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date ?? .distantPast
                let data = try? Data(contentsOf: file)
                try? fm.removeItem(at: file)
                // An old click shouldn't suddenly open something.
                guard Date().timeIntervalSince(made) < 60, let data,
                      let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let action = m["action"] as? String, var info = m["info"] as? [String: Any] else { continue }
                info["link"] = (info["link"] as? String).flatMap { Data(base64Encoded: $0) }
                onAction?(action, info, m["text"] as? String)
            }
        }
    }

    // MARK: Making the apps

    /// Android's package names are letters, digits, dots and underscores; anything else stays out of the file system.
    private func home(_ package: String) -> URL? {
        guard package.range(of: #"^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$"#, options: .regularExpression) != nil else { return nil }
        return folder.appendingPathComponent(package, isDirectory: true)
    }

    private func app(_ package: String) -> URL? {
        guard let home = home(package) else { return nil }
        return (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "app" }
    }

    /// What the person answered when macOS asked about this app.
    func answer(_ package: String) -> Bool? {
        guard let home = home(package), let s = try? String(contentsOf: home.appendingPathComponent("allowed"), encoding: .utf8) else { return nil }
        return s == "yes"
    }

    /// Goes up when mac/NoteApp changes: then the apps are made again.
    private static let programVersion = 2
    private func version(_ name: String) -> String { "\(Self.programVersion) \(name)" }
    private static func version(_ home: URL) -> String? { try? String(contentsOf: home.appendingPathComponent("version"), encoding: .utf8) }

    /// The phone sent an app's icon.
    func iconCame(_ package: String, _ png: Data) {
        guard let program, let home = home(package), let name = names[package], let icon = Self.icns(png) else { return }
        let version = version(name)
        work.async { [weak self] in
            do {
                try Self.make(package, name, icon, program, home)
                try Data(version.utf8).write(to: home.appendingPathComponent("version"), options: .atomic)
            } catch {
                NSLog("DroidDrop couldn't make a notification app for \(package): \(error)")
                return
            }
            // It asks whether it may show notifications.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.launch(package) } }
        }
    }

    private struct Failed: Error { let what: String }

    private nonisolated static func make(_ package: String, _ name: String, _ icon: Data, _ program: URL, _ home: URL) throws {
        let fm = FileManager.default
        for old in (try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? [] where old.pathExtension == "app" { try fm.removeItem(at: old) }
        try fm.createDirectory(at: home.appendingPathComponent("in"), withIntermediateDirectories: true)
        let shown = String(name.map { "/:\\".contains($0) || $0.isNewline ? " " : $0 }.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let title = shown.isEmpty ? package : shown
        let made = home.appendingPathComponent("making", isDirectory: true)
        try? fm.removeItem(at: made)
        let contents = made.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try fm.copyItem(at: program, to: contents.appendingPathComponent("MacOS/NoteApp"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: contents.appendingPathComponent("MacOS/NoteApp").path)
        try icon.write(to: contents.appendingPathComponent("Resources/AppIcon.icns"))
        var info: [String: Any] = ["CFBundleName": title, "CFBundleDisplayName": title, "CFBundleIdentifier": "com.photosync.note." + package,
                                   "CFBundleExecutable": "NoteApp", "CFBundlePackageType": "APPL", "CFBundleIconFile": "AppIcon",
                                   "CFBundleVersion": "1", "CFBundleShortVersionString": "1", "LSUIElement": true, "LSMinimumSystemVersion": "13.0"]
        // Asks for the style that stays on screen. macOS 15 doesn't listen, so NoteApp shows an alarm again and again.
        if package == alarm { info["NSUserNotificationAlertStyle"] = "alert" }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let app = home.appendingPathComponent(title + ".app")
        try fm.moveItem(at: made, to: app)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        guard sign.terminationStatus == 0 else { try? fm.removeItem(at: app); throw Failed(what: "codesign \(sign.terminationStatus)") }
    }

    /// A Mac icon from the phone's square one: rounded, with the usual room around it.
    static func icns(_ png: Data) -> Data? {
        guard let source = NSBitmapImageRep(data: png)?.cgImage else { return nil }
        var parts = Data()
        for (type, size) in [("ic07", 128), ("ic08", 256), ("ic09", 512)] {
            guard let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let s = CGFloat(size)
            let tile = CGRect(x: s * 0.0977, y: s * 0.0977, width: s * 0.8046, height: s * 0.8046)
            c.addPath(CGPath(roundedRect: tile, cornerWidth: s * 0.181, cornerHeight: s * 0.181, transform: nil))
            c.clip()
            c.interpolationQuality = .high
            c.draw(source, in: tile)
            guard let image = c.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
            parts.append(Data(type.utf8)); parts.append(big(data.count + 8)); parts.append(data)
        }
        return Data("icns".utf8) + big(parts.count + 8) + parts
    }

    private static func big(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
}
