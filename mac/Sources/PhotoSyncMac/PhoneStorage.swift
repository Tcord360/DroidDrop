import AppKit
import Foundation

/// Phones' storage as disks in Finder. The phone runs a small WebDAV server (DavServer.kt), LinkServer
/// carries it over the encrypted connection to a port on this Mac, and macOS itself mounts that.
@MainActor
final class PhoneStorage: ObservableObject {
    enum State: Equatable { case closed, opening, open(URL), failed(String) }

    /// What the phone says about it.
    enum Access: Equatable {
        case unknown        // not connected yet, or an older version of the app
        case off            // the person turned it off on the phone
        case notAllowed     // Android wants a permission first
        case allowed(camera: String)
    }

    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var access: [String: Access] = [:]
    /// Mount a phone's storage whenever the phone is connected.
    @Published var automatic: Bool {
        didSet {
            guard server != nil else { return }
            AppDefaults.store.set(automatic, forKey: "phoneStorageAutomatic")
            if automatic { ejected = [:]; for phone in online.values { mountIfAutomatic(phone) } }
        }
    }

    var onProblem: ((String) -> Void)?

    private let server: LinkServer?
    private var online: [String: LinkedPhone] = [:]
    /// Phones whose disk the person ejected: leave those alone until the phone was away for a while.
    private var ejected: [String: Date?] = [:]
    /// What to show in Finder once the disk is there.
    private var reveal: [String: String] = [:]
    /// Counts connections, to tell whether a phone came back in time.
    private var comings: [String: Int] = [:]
    private var observers: [NSObjectProtocol] = []

    /// Marks our own disks, also after a crash.
    private nonisolated static let marker = "dropdroid-"
    /// How long a phone can be gone before its disk is removed. Finder hangs on a disk that doesn't answer.
    private static let patience: TimeInterval = 20

    /// Where the disks are mounted. In Finder they simply show up as disks.
    private let folder: URL

    init(server: LinkServer?, folder: URL = Store.supportDir) {
        self.server = server
        self.folder = folder.appendingPathComponent("Disks", isDirectory: true)
        automatic = AppDefaults.store.bool(forKey: "phoneStorageAutomatic")
        guard server != nil else { return }
        // Disks from before a crash lead nowhere.
        for path in Self.ownDisks() { Self.remove(path) }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: self.folder.path)) ?? [] {
            rmdir(self.folder.appendingPathComponent(name).path) // only if it's empty
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { self?.disappeared(url) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            for path in Self.ownDisks() { Self.remove(path) }
        })
    }

    func isOpen(_ phoneID: String) -> Bool { if case .open = states[phoneID] { return true } else { return false } }

    /// Why the storage can't be opened right now, in words for the person, or nil if it can.
    func obstacle(_ phoneID: String) -> String? {
        guard online[phoneID] != nil else { return "The phone isn't connected right now." }
        switch access[phoneID] ?? .unknown {
        case .unknown: return "Update DroidDrop on the phone first."
        case .off: return "Storage on your Mac is turned off in DroidDrop on the phone."
        case .notAllowed: return "The phone is asking whether that's OK. Tap its notification and turn on DroidDrop."
        case .allowed: return nil
        }
    }

    // MARK: What the person does

    /// Shows the phone's files in Finder, and mounts them first if necessary.
    func open(_ phone: LinkedPhone, camera: Bool = false) {
        var folder = ""
        if camera, case .allowed(let path) = access[phone.id] { folder = path }
        if case .open(let disk) = states[phone.id] { return show(disk, folder) }
        if let obstacle = obstacle(phone.id) {
            if access[phone.id] == .notAllowed {
                // It opens by itself as soon as the phone says yes.
                reveal[phone.id] = folder
                server?.send(["t": "storage-ask"], to: phone.id)
            }
            states[phone.id] = .failed(obstacle)
            onProblem?("\(phone.name): \(obstacle)")
            return
        }
        reveal[phone.id] = folder
        mount(phone)
    }

    func eject(_ phoneID: String) {
        guard case .open(let disk) = states[phoneID] else { return }
        ejected[phoneID] = .some(nil)
        FileManager.default.unmountVolume(at: disk, options: [.withoutUI]) { [weak self] error in
            Task { @MainActor in
                // The notification about the disk often comes first, and by now it may be opening again.
                guard let self, case .open(disk) = self.states[phoneID] else { return }
                if let error {
                    self.ejected[phoneID] = nil
                    self.onProblem?("Couldn't eject the phone: \(error.localizedDescription)")
                } else { self.closed(phoneID) }
            }
        }
        // macOS sometimes never answers. Then nothing was using it either: that gives an error at once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .open(disk) = self.states[phoneID] else { return }
                self.removeDisk(phoneID, disk)
            }
        }
    }

    // MARK: What the phone does

    func onlineChanged(_ ids: Set<String>, phones: [LinkedPhone]) {
        for id in online.keys where !ids.contains(id) { wentAway(id) }
        for phone in phones where ids.contains(phone.id) && online[phone.id] == nil {
            online[phone.id] = phone
            comings[phone.id, default: 0] += 1
            if let away = ejected[phone.id] ?? nil, Date().timeIntervalSince(away) > 600 { ejected[phone.id] = nil }
            if case .failed = states[phone.id] { states[phone.id] = .closed }
            mountIfAutomatic(phone)
        }
    }

    func phoneSaid(_ m: LinkMessage, _ phone: LinkedPhone) {
        let on = m.header["on"] as? Bool ?? false
        let allowed = m.header["allowed"] as? Bool ?? false
        access[phone.id] = !on ? .off : !allowed ? .notAllowed : .allowed(camera: m.header["camera"] as? String ?? "")
        if on && allowed {
            if reveal[phone.id] != nil, !isOpen(phone.id) { mount(phone) } else { mountIfAutomatic(phone) }
        } else if case .open(let disk) = states[phone.id] {
            removeDisk(phone.id, disk)
        }
    }

    func forget(_ phoneID: String) {
        online[phoneID] = nil
        access[phoneID] = nil
        reveal[phoneID] = nil
        if case .open(let disk) = states[phoneID] { removeDisk(phoneID, disk) }
        states[phoneID] = nil
    }

    private func wentAway(_ id: String) {
        online[id] = nil
        if ejected[id] != nil { ejected[id] = .some(Date()) }
        let coming = comings[id]
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.online[id] == nil, self.comings[id] == coming else { return }
                self.reveal[id] = nil
                if case .open(let disk) = self.states[id] { self.removeDisk(id, disk) }
            }
        }
    }

    private func mountIfAutomatic(_ phone: LinkedPhone) {
        guard automatic, ejected[phone.id] == nil, case .allowed = access[phone.id] else { return }
        mount(phone)
    }

    // MARK: Mounting

    private func mount(_ phone: LinkedPhone) {
        guard let server, online[phone.id] != nil, !isOpen(phone.id), states[phone.id] != .opening else { return }
        states[phone.id] = .opening
        // The last part becomes the disk's name in Finder.
        var name = phone.name.components(separatedBy: CharacterSet(charactersIn: "/:%?#\\")).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty { name = "Phone" }
        let secret = Self.marker + LinkCrypto.randomBytes(16).map { String(format: "%02x", $0) }.joined()
        let id = phone.id
        let folder = folder
        server.openStorage(of: id, base: "/\(secret)/\(name)") { [weak self] port in
            DispatchQueue.global(qos: .userInitiated).async {
                var result: Result<URL, StorageError> = .failure(StorageError(code: 0))
                if let port, let path = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                   let url = URL(string: "http://127.0.0.1:\(port)/\(secret)/\(path)/") {
                    result = Self.mount(url, name: name, in: folder)
                }
                Task { @MainActor in self?.mounted(id, result) }
            }
        }
    }

    private struct StorageError: Error { let code: Int32 }

    /// Uses macOS's own tool instead of NetFS: disks that NetFS mounts a second time can't always be
    /// ejected again (seen on macOS 26 and 27). No sign-in: the address is the key, and only DroidDrop knows it.
    private nonisolated static func mount(_ url: URL, name: String, in folder: URL) -> Result<URL, StorageError> {
        let fm = FileManager.default
        var point = folder.appendingPathComponent(name, isDirectory: true)
        var number = 2
        // Never on top of anything: only a folder that wasn't there.
        while fm.fileExists(atPath: point.path) {
            point = folder.appendingPathComponent("\(name) \(number)", isDirectory: true)
            number += 1
        }
        do {
            try fm.createDirectory(at: point, withIntermediateDirectories: true)
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/sbin/mount_webdav")
            // -S: no "server disconnected" windows, and no hanging Finder, each time a phone leaves. The price is
            // that macOS doesn't ask for the free space; Finder leaves it out. The phone refuses what doesn't fit.
            tool.arguments = ["-S", "-v", name, url.absoluteString, point.path]
            tool.standardOutput = FileHandle.nullDevice
            tool.standardError = FileHandle.nullDevice
            try tool.run()
            let limit = DispatchWorkItem { tool.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: limit)
            tool.waitUntilExit()
            limit.cancel()
            if tool.terminationStatus == 0 {
                return .success(point)
            }
            remove(point.path)
            return .failure(StorageError(code: tool.terminationStatus))
        } catch {
            remove(point.path)
            return .failure(StorageError(code: Int32(truncatingIfNeeded: (error as NSError).code)))
        }
    }

    private func mounted(_ id: String, _ result: Result<URL, StorageError>) {
        let folder = reveal.removeValue(forKey: id)
        switch result {
        case .success(let disk):
            states[id] = .open(disk)
            // It may have been unpaired, turned off or lost in the meantime.
            guard case .allowed = access[id] else { return removeDisk(id, disk) }
            if online[id] == nil { return wentAway(id) }
            if let folder { show(disk, folder) }
        case .failure(let error):
            server?.closeStorage(of: id)
            let text = "macOS couldn't open the phone's storage (error \(error.code))."
            states[id] = .failed(text)
            if online[id] != nil { onProblem?(text) }
        }
    }

    private func show(_ disk: URL, _ folder: String) {
        NSWorkspace.shared.open(folder.isEmpty ? disk : disk.appendingPathComponent(folder, isDirectory: true))
    }

    /// The disk is gone, by us or because someone ejected it in Finder.
    private func disappeared(_ url: URL?) {
        guard let path = url?.standardizedFileURL.path else { return }
        for (id, state) in states {
            guard case .open(let disk) = state, disk.standardizedFileURL.path == path else { continue }
            ejected[id] = .some(online[id] == nil ? Date() : nil)
            closed(id)
        }
    }

    private func closed(_ id: String) {
        server?.closeStorage(of: id)
        if case .open(let disk) = states[id] { rmdir(disk.path) } // fails while it's still mounted
        if states[id] != nil { states[id] = .closed }
    }

    /// Takes the disk away, whatever is using it: nothing is behind it any more.
    private func removeDisk(_ id: String, _ disk: URL) {
        closed(id)
        let path = disk.path
        Task.detached { Self.remove(path) }
    }

    /// The folder goes too, but only once it's empty, so never anything on the phone.
    private nonisolated static func remove(_ path: String) {
        _ = Darwin.unmount(path, MNT_FORCE)
        rmdir(path)
    }

    /// Mounted disks with one of our addresses.
    private nonisolated static func ownDisks() -> [String] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&list, MNT_NOWAIT)
        guard count > 0, let list else { return [] }
        return (0..<Int(count)).compactMap { i in
            var disk = list[i]
            let from = withUnsafeBytes(of: &disk.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let on = withUnsafeBytes(of: &disk.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            return from.hasPrefix("http://127.0.0.1:") && from.contains("/\(marker)") ? on : nil
        }
    }

    // MARK: Sample data for screenshots

    func loadPreviewData(phoneID: String, open: Bool) {
        access = [phoneID: .allowed(camera: "DCIM/Camera")]
        states = [phoneID: open ? .open(URL(fileURLWithPath: "/Volumes/Phone")) : .closed]
    }
}
