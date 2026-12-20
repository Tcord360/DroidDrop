import AppKit
import Photos
import ServiceManagement
import SwiftUI

enum CleanupMode: String, CaseIterable, Identifiable {
    case keep, trash, delete
    var id: String { rawValue }

    var label: String {
        switch self {
        case .keep: return "Keep the file"
        case .trash: return "Move file to Trash"
        case .delete: return "Delete file"
        }
    }

    var explanation: String {
        switch self {
        case .keep: return "Received files stay in the inbox folder after they're added to Photos."
        case .trash: return "Once a photo is safely in Photos, its inbox copy goes to the Trash."
        case .delete: return "Once a photo is safely in Photos, its inbox copy is deleted straight away."
        }
    }
}

enum ChargingRule: String, CaseIterable, Identifiable {
    case always, mac, phone, both
    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return "Always"
        case .mac: return "Mac is charging"
        case .phone: return "Phone is charging"
        case .both: return "Both are charging"
        }
    }
    var needsMac: Bool { self == .mac || self == .both }
    var needsPhone: Bool { self == .phone || self == .both }
}

enum UpdateState: Equatable {
    case idle, checking, upToDate
    case available(build: Int)
    case working(String)
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    let store: Store
    private var service: SyncService?

    // Live state
    @Published var serverStatus = "Starting…"
    @Published var port: UInt16?
    @Published var addresses: [String] = []
    @Published var pairingCode = ""
    @Published var devices: [PairedDevice] = []
    @Published var counts = Store.Counts()
    @Published var activity: [String] = []
    @Published var isImporting = false
    @Published var photosDenied = false
    @Published var albums: [String] = []
    @Published var albumsLoaded = false
    @Published var update: UpdateState = .idle
    @Published var onMacCount = 0
    @Published var onMacBytes: Int64 = 0
    private var diskScanRunning = false
    private var diskScanAgain = false

    // Settings
    @Published var importToPhotos: Bool {
        didSet { UserDefaults.standard.set(importToPhotos, forKey: "importToPhotos"); if importToPhotos { startImports() } }
    }
    @Published var albumName: String {
        didSet { UserDefaults.standard.set(albumName, forKey: "albumName"); cachedAlbum = nil }
    }
    @Published var cleanup: CleanupMode {
        didSet { UserDefaults.standard.set(cleanup.rawValue, forKey: "cleanup") }
    }
    @Published var inboxURL: URL {
        didSet { UserDefaults.standard.set(inboxURL.path, forKey: "inbox"); store.inboxURL = inboxURL }
    }
    @Published var launchAtLogin: Bool {
        didSet { setLaunchAtLogin(launchAtLogin) }
    }

    // Receive while asleep
    @Published var sleepSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(sleepSyncEnabled, forKey: "sleepSync")
            if sleepSyncEnabled && (!SleepHelper.isInstalled || SleepHelper.needsUpdate) { installSleepHelper() }
            applySleepSettings()
        }
    }
    @Published var sleepIntervalMinutes: Int {
        didSet { UserDefaults.standard.set(sleepIntervalMinutes, forKey: "sleepInterval"); applySleepSettings() }
    }
    @Published var sleepWindowSeconds: Int {
        didSet { UserDefaults.standard.set(sleepWindowSeconds, forKey: "sleepWindow"); applySleepSettings() }
    }
    @Published var sleepSkipWhenAway: Bool {
        didSet { UserDefaults.standard.set(sleepSkipWhenAway, forKey: "sleepSkipWhenAway"); applySleepSettings() }
    }
    @Published var sleepChargingRule: ChargingRule {
        didSet { UserDefaults.standard.set(sleepChargingRule.rawValue, forKey: "sleepChargingRule"); applySleepSettings() }
    }
    private var phoneDonePending = false
    @Published var helperInstalled = SleepHelper.isInstalled
    @Published var sleepMessage: String?

    private var importTask: Task<Void, Never>?
    private var cachedAlbum: PHAssetCollection?

    init() {
        let d = UserDefaults.standard
        let defaultInbox = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotoSync Inbox", isDirectory: true)
        d.register(defaults: [
            "importToPhotos": true,
            "albumName": "From Android",
            "cleanup": CleanupMode.keep.rawValue,
            "inbox": defaultInbox.path,
            "sleepSync": false,
            "sleepInterval": 60,
            "sleepWindow": 240,
            "sleepSkipWhenAway": false,
            "sleepChargingRule": ChargingRule.always.rawValue,
        ])
        let inbox = URL(fileURLWithPath: d.string(forKey: "inbox") ?? defaultInbox.path, isDirectory: true)
        importToPhotos = d.bool(forKey: "importToPhotos")
        albumName = d.string(forKey: "albumName") ?? ""
        cleanup = CleanupMode(rawValue: d.string(forKey: "cleanup") ?? "") ?? .keep
        inboxURL = inbox
        launchAtLogin = SMAppService.mainApp.status == .enabled
        sleepSyncEnabled = d.bool(forKey: "sleepSync")
        sleepIntervalMinutes = d.integer(forKey: "sleepInterval")
        sleepWindowSeconds = d.integer(forKey: "sleepWindow")
        sleepSkipWhenAway = d.bool(forKey: "sleepSkipWhenAway")
        sleepChargingRule = ChargingRule(rawValue: d.string(forKey: "sleepChargingRule") ?? "") ?? .always
        store = Store(inboxURL: inbox)

        let service = SyncService(store: store, macName: Host.current().localizedName ?? "Mac")
        service.onEvent = { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.service = service
        applySleepSettings()
        if sleepSyncEnabled && SleepHelper.needsUpdate { installSleepHelper() }
        service.start()
        refresh()
        startImports() // anything left over from last time
        Task { await checkForUpdates(silent: true) }
    }

    /// Lets a sleeping Mac go back to sleep once the phone is done and Photos has everything.
    private func releaseIfIdle() {
        guard phoneDonePending, !isImporting, store.keys(where: { $0.state == .received }).isEmpty || !importToPhotos else { return }
        phoneDonePending = false
        SleepHelper.release()
    }

    // MARK: Albums

    /// Loads the album list from Photos. Asks for access only when `ask` is true.
    func loadAlbums(ask: Bool = false) async {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status != .authorized && status.rawValue != 4 {
            guard ask, await PhotosImporter.requestAccess(.readWrite) else { return }
        }
        albums = PhotosImporter.albumNames()
        albumsLoaded = true
    }

    func createAlbum() {
        let alert = NSAlert()
        alert.messageText = "New album"
        alert.informativeText = "Received photos will be added to this album. It's created in Photos with the next photo."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Album name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Use Album")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if !albums.contains(name) { albums.append(name) }
        albumName = name
    }

    // MARK: Receive while asleep

    private func applySleepSettings() {
        let on = sleepSyncEnabled && SleepHelper.isInstalled
        SleepHelper.writeConfig(enabled: on, intervalMinutes: sleepIntervalMinutes,
                                windowSeconds: sleepWindowSeconds, minBattery: 20,
                                skipSession: sleepSkipWhenAway, requireAC: sleepChargingRule.needsMac)
        store.sleepSchedule = on ? SleepSchedule(intervalMinutes: sleepIntervalMinutes,
                                                 windowSeconds: sleepWindowSeconds,
                                                 requirePhoneCharging: sleepChargingRule.needsPhone) : nil
    }

    private func installSleepHelper() {
        do {
            try SleepHelper.install()
            helperInstalled = true
            sleepMessage = nil
            log("Sleep helper installed")
        } catch {
            helperInstalled = SleepHelper.isInstalled
            sleepMessage = error.localizedDescription
            if !helperInstalled { sleepSyncEnabled = false }
        }
        applySleepSettings()
    }

    func removeSleepHelper() {
        do {
            try SleepHelper.uninstall()
            helperInstalled = false
            sleepSyncEnabled = false
            sleepMessage = nil
            log("Sleep helper removed")
        } catch {
            sleepMessage = error.localizedDescription
        }
    }

    // MARK: Updates

    func checkForUpdates(silent: Bool = false) async {
        if !silent { update = .checking }
        do {
            let latest = try await Updater.fetchLatest()
            update = latest.build > Updater.currentBuild ? .available(build: latest.build) : (silent ? .idle : .upToDate)
        } catch {
            update = silent ? .idle : .failed(error.localizedDescription)
        }
    }

    func installUpdate(build: Int) async {
        do {
            update = .working("Backing up settings…")
            try Updater.backUpSettings()
            update = .working("Downloading version 1.0.\(build)…")
            let script = try await Updater.prepareInstall(expectedBuild: build)
            update = .working("Restarting…")
            try Updater.launchAndQuit(script)
        } catch {
            update = .failed(error.localizedDescription)
        }
    }

    // MARK: Events from the network side

    private func handle(_ event: SyncService.Event) {
        switch event {
        case let .server(status, port):
            serverStatus = status
            self.port = port
            addresses = NetInfo.localIPv4Addresses()
        case let .paired(device):
            log("Paired with \(device)")
            refresh()
        case .pairingChanged:
            refresh()
        case .phoneDone:
            phoneDonePending = true
            releaseIfIdle()
        case let .restored(device):
            log("\(device) restored its settings and history")
            refresh()
        case let .received(device, file):
            log("Received \(file) from \(device)")
            refresh()
            startImports()
        }
    }

    func refresh() {
        pairingCode = store.pairingCode
        devices = store.allDevices()
        counts = store.counts()
        addresses = NetInfo.localIPv4Addresses()
        refreshDiskUsage()
    }

    /// Counts received files that are really still in the inbox, off the main thread.
    func refreshDiskUsage() {
        if diskScanRunning { diskScanAgain = true; return }
        diskScanRunning = true
        let store = self.store
        Task.detached(priority: .utility) {
            var count = 0
            var bytes: Int64 = 0
            var missing: [String] = []
            for file in store.inboxFiles() {
                if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber {
                    count += 1
                    bytes += size.int64Value
                } else {
                    missing.append(file.key)
                }
            }
            store.markRemoved(missing)
            let finalCount = count, finalBytes = bytes, changed = !missing.isEmpty
            await MainActor.run {
                self.onMacCount = finalCount
                self.onMacBytes = finalBytes
                if changed { self.counts = store.counts() }
                self.diskScanRunning = false
                if self.diskScanAgain { self.diskScanAgain = false; self.refreshDiskUsage() }
            }
        }
    }

    func log(_ message: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
        activity.insert("\(time)  \(message)", at: 0)
        if activity.count > 50 { activity.removeLast(activity.count - 50) }
    }

    // MARK: Adding to Photos

    private var accessLevel: PHAccessLevel {
        albumName.trimmingCharacters(in: .whitespaces).isEmpty ? .addOnly : .readWrite
    }

    func startImports() {
        guard importToPhotos, importTask == nil else { return }
        importTask = Task { [weak self] in
            guard let self else { return }
            let finishedNormally = await self.runImports()
            self.importTask = nil
            // Files that arrived during the last moments of the run.
            if finishedNormally, !self.store.keys(where: { $0.state == .received }).isEmpty {
                self.startImports()
            }
        }
    }

    /// Returns false if it stopped early (no Photos access, or importing switched off).
    private func runImports() async -> Bool {
        let level = accessLevel
        let granted = await PhotosImporter.requestAccess(level)
        photosDenied = !granted
        guard granted else {
            log("PhotoSync isn't allowed to add to Photos. Allow it in System Settings › Privacy & Security › Photos.")
            return false
        }

        isImporting = true
        defer { isImporting = false; refresh(); releaseIfIdle() }

        let name = albumName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty && cachedAlbum == nil {
            do { cachedAlbum = try await PhotosImporter.album(named: name) } catch {
                log("Couldn't create album “\(name)”: \(error.localizedDescription)")
            }
        }

        var added = 0
        while importToPhotos {
            let keys = store.keys(where: { $0.state == .received })
            if keys.isEmpty { break }
            for key in keys {
                guard importToPhotos else { break }
                ActivityStamp.touch() // keeps a lid-closed Mac awake until importing is done
                if await importOne(key, album: name.isEmpty ? nil : cachedAlbum) { added += 1 }
                counts = store.counts()
            }
        }
        if added > 0 { log("Added \(added) item\(added == 1 ? "" : "s") to Photos") }
        return importToPhotos
    }

    private func importOne(_ key: String, album: PHAssetCollection?) async -> Bool {
        guard let entry = store.entry(key) else { return false }
        let url = URL(fileURLWithPath: entry.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            store.update(key) { $0.state = .failed; $0.error = "File is missing from the inbox" }
            return false
        }
        do {
            let id = try await PhotosImporter.importFile(
                url, isVideo: entry.isVideo, originalName: entry.originalName,
                date: entry.needsExplicitDate ? entry.dateTaken : nil, album: album
            )
            store.update(key) { $0.state = .imported; $0.assetId = id; $0.error = nil }
            removeInboxCopy(key: key, url: url)
            return true
        } catch {
            store.update(key) { $0.state = .failed; $0.error = error.localizedDescription }
            log("Photos couldn't add \(entry.originalName): \(error.localizedDescription)")
            return false
        }
    }

    /// Only ever called for files that Photos has already accepted.
    private func removeInboxCopy(key: String, url: URL) {
        switch cleanup {
        case .keep: return
        case .trash: try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        case .delete: try? FileManager.default.removeItem(at: url)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            store.update(key) { $0.fileRemoved = true }
        }
    }

    /// Applies the current clean-up setting to files that were added to Photos earlier.
    func cleanUpNow() {
        guard cleanup != .keep else { return }
        let keys = store.keys(where: { $0.state == .imported && !$0.fileRemoved })
        for key in keys {
            guard let e = store.entry(key) else { continue }
            let url = URL(fileURLWithPath: e.filePath)
            if FileManager.default.fileExists(atPath: url.path) {
                removeInboxCopy(key: key, url: url)
            } else {
                store.update(key) { $0.fileRemoved = true }
            }
        }
        log("\(cleanup == .trash ? "Moved" : "Deleted") \(keys.count) inbox file\(keys.count == 1 ? "" : "s") already in Photos")
        refresh()
    }

    func retryFailed() {
        store.updateAll(where: { $0.state == .failed }) { $0.state = .received; $0.error = nil }
        refresh()
        startImports()
    }

    // MARK: Actions

    func removeDevice(_ device: PairedDevice) {
        store.removeDevice(id: device.id)
        log("Unpaired \(device.name)")
        refresh()
    }

    func openInbox() {
        try? FileManager.default.createDirectory(at: inboxURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(inboxURL)
    }

    func chooseInbox() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.directoryURL = inboxURL.deletingLastPathComponent()
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { inboxURL = url }
    }

    func openPhotosPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            log("Couldn't change Open at Login: \(error.localizedDescription)")
        }
    }
}
