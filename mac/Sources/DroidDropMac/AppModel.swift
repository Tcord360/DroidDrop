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
    case always, mac, phone, both, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return "Always"
        case .mac: return "Mac is charging"
        case .phone: return "Phone is charging"
        case .both: return "Both are charging"
        case .custom: return "Custom"
        }
    }

}

struct ActivityItem: Identifiable, Equatable {
    let id = UUID()
    var date: Date
    var symbol: String
    var text: String
    var isError = false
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
    /// Notifications, files, battery and ringing.
    let link: LinkModel
    let phoneMenu: PhoneMenu
    let clip: ClipSync
    /// The tab the Settings window shows.
    @Published var settingsTab = SettingsTab.general

    // Live state
    @Published var serverStatus = "Starting…"
    @Published var port: UInt16?
    @Published var addresses: [String] = []
    @Published var pairingCode = ""
    @Published var devices: [PairedDevice] = []
    @Published var counts = Store.Counts()
    @Published var activity: [ActivityItem] = []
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
        didSet { AppDefaults.store.set(importToPhotos, forKey: "importToPhotos"); if importToPhotos { startImports() } }
    }
    @Published var albumName: String {
        didSet { AppDefaults.store.set(albumName, forKey: "albumName"); cachedAlbum = nil }
    }
    @Published var cleanup: CleanupMode {
        didSet { AppDefaults.store.set(cleanup.rawValue, forKey: "cleanup") }
    }
    @Published var inboxURL: URL {
        didSet { AppDefaults.store.set(inboxURL.path, forKey: "inbox"); store.inboxURL = inboxURL }
    }
    @Published var launchAtLogin: Bool {
        didSet { setLaunchAtLogin(launchAtLogin) }
    }

    // Receive while asleep
    @Published var sleepSyncEnabled: Bool {
        didSet {
            guard !isPreview else { return }
            AppDefaults.store.set(sleepSyncEnabled, forKey: "sleepSync")
            if sleepSyncEnabled && (!SleepHelper.isInstalled || SleepHelper.needsUpdate) { installSleepHelper() }
            applySleepSettings()
        }
    }
    @Published var sleepIntervalMinutes: Int {
        didSet { AppDefaults.store.set(sleepIntervalMinutes, forKey: "sleepInterval"); applySleepSettings() }
    }
    @Published var sleepWindowSeconds: Int {
        didSet { AppDefaults.store.set(sleepWindowSeconds, forKey: "sleepWindow"); applySleepSettings() }
    }
    @Published var sleepSkipWhenAway: Bool {
        didSet { AppDefaults.store.set(sleepSkipWhenAway, forKey: "sleepSkipWhenAway"); applySleepSettings() }
    }
    @Published var sleepChargingRule: ChargingRule {
        didSet { AppDefaults.store.set(sleepChargingRule.rawValue, forKey: "sleepChargingRule"); applySleepSettings() }
    }
    // Custom rules (used when sleepChargingRule == .custom)
    @Published var customMacCharging: Bool { didSet { saveCustom() } }
    @Published var customMacMinOn: Bool { didSet { saveCustom() } }
    @Published var customMacMin: Int { didSet { saveCustom() } }
    @Published var customPhoneCharging: Bool { didSet { saveCustom() } }
    @Published var customPhoneMinOn: Bool { didSet { saveCustom() } }
    @Published var customPhoneMin: Int { didSet { saveCustom() } }

    private func saveCustom() {
        guard !isPreview else { return }
        let d = AppDefaults.store
        d.set(customMacCharging, forKey: "customMacCharging")
        d.set(customMacMinOn, forKey: "customMacMinOn")
        d.set(customMacMin, forKey: "customMacMin")
        d.set(customPhoneCharging, forKey: "customPhoneCharging")
        d.set(customPhoneMinOn, forKey: "customPhoneMinOn")
        d.set(customPhoneMin, forKey: "customPhoneMin")
        applySleepSettings()
    }

    /// The rules actually in force, whichever preset or custom choice is selected.
    var macMustCharge: Bool {
        switch sleepChargingRule {
        case .mac, .both: return true
        case .custom: return customMacCharging
        default: return false
        }
    }
    var phoneMustCharge: Bool {
        switch sleepChargingRule {
        case .phone, .both: return true
        case .custom: return customPhoneCharging
        default: return false
        }
    }
    /// Minimum Mac battery for a wake-up on battery power (presets keep the 20% safety floor).
    var macMinBattery: Int { sleepChargingRule == .custom ? (customMacMinOn ? customMacMin : 0) : 20 }
    var phoneMinBattery: Int { sleepChargingRule == .custom && customPhoneMinOn ? customPhoneMin : 0 }

    private var phoneDonePending = false
    @Published var helperInstalled = SleepHelper.isInstalled
    @Published var sleepMessage: String?

    private var importTask: Task<Void, Never>?
    private var cachedAlbum: PHAssetCollection?
    private var burstAlbums: [String: PHAssetCollection] = [:]
    private var refreshScheduled = false
    private var lastDiskScan = Date.distantPast
    let isPreview: Bool

    /// `preview` builds a model with sample data and no networking, for rendering the UI.
    init(preview: Bool = false) {
        isPreview = preview
        let d = AppDefaults.store
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let defaultInbox = pictures.appendingPathComponent("DroidDrop Inbox", isDirectory: true)
        let oldInbox = pictures.appendingPathComponent("PhotoSync Inbox", isDirectory: true) // its name until the app was renamed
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
            "customMacCharging": false, "customMacMinOn": true, "customMacMin": 20,
            "customPhoneCharging": false, "customPhoneMinOn": false, "customPhoneMin": 30,
        ])
        if !preview { Self.renameInbox(oldInbox, to: defaultInbox, d) }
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
        customMacCharging = d.bool(forKey: "customMacCharging")
        customMacMinOn = d.bool(forKey: "customMacMinOn")
        customMacMin = d.integer(forKey: "customMacMin")
        customPhoneCharging = d.bool(forKey: "customPhoneCharging")
        customPhoneMinOn = d.bool(forKey: "customPhoneMinOn")
        customPhoneMin = d.integer(forKey: "customPhoneMin")
        if preview {
            store = Store(inboxURL: inbox, directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("DroidDropPreview-\(UUID().uuidString)"))
            link = LinkModel(preview: true)
            phoneMenu = PhoneMenu(link: link, preview: true)
            clip = ClipSync(defaults: UserDefaults(suiteName: "DroidDropPreview") ?? .standard, folder: FileManager.default.temporaryDirectory.appendingPathComponent("DroidDropPreviewClip"))
            return
        }
        let env = ProcessInfo.processInfo.environment
        store = Store(inboxURL: inbox, pairingCode: env["DROIDDROP_PAIRING_CODE"], renamedInbox: (oldInbox, defaultInbox))
        let macName = Host.current().localizedName ?? "Mac"
        link = LinkModel(preview: false, macName: macName)
        phoneMenu = PhoneMenu(link: link, preview: false)
        clip = ClipSync()

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [store] _ in store.flush() }

        let service = SyncService(store: store, macName: macName, link: link.server)
        phoneMenu.openSettings = { [weak self] customize in
            guard let self else { return }
            if customize { self.settingsTab = .menu }
            SettingsWindow.open(self)
        }
        link.onLog = { [weak self] text, symbol, isError in self?.log(text, symbol: symbol, isError: isError) }
        service.onEvent = { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.service = service
        let doors: @Sendable (String) -> UInt16? = { [weak service, weak server = link.server] name in
            switch name {
            case "photos": return service?.port
            case "link": return server?.port
            case "clip": return ClipServer.defaultPort // nothing listens there while clipboard sync is off
            default: return nil
            }
        }
        link.cable.port = doors
        link.bluetooth.port = doors
        link.server?.steadyPort = { [weak service] name in name == "photos" ? service?.port : nil }
        link.cable.token = { [store] hash in store.allDevices().first { Cable.hash(ofToken: $0.token) == hash }?.token }
        applySleepSettings()
        if sleepSyncEnabled && SleepHelper.needsUpdate { installSleepHelper() }
        service.start()
        link.cable.start()
        link.bluetooth.start()
        clip.startOrStop()
        refresh(scanDisk: true)
        startImports() // anything left over from last time
        // For the automatic test of the Update button.
        if env["DROIDDROP_UPDATE_NOW"] == "1" { Task { await updateNow() } }
        else if env["DROIDDROP_NO_UPDATE_CHECK"] == nil { checkForUpdatesNowAndThen() }
    }

    /// Lets a sleeping Mac go back to sleep once the phone is done and Photos has everything.
    private func releaseIfIdle() {
        guard phoneDonePending, !isImporting, !store.hasPending() || !importToPhotos else { return }
        phoneDonePending = false
        SleepHelper.release()
    }

    /// Gives the inbox its new name, photos and all. An inbox somewhere else stays where it is.
    static func renameInbox(_ old: URL, to new: URL, _ d: UserDefaults) {
        let fm = FileManager.default
        let current = d.string(forKey: "inbox")
        guard current == old.path || current == new.path, fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        let moved = (try? fm.moveItem(at: old, to: new)) != nil
        d.set(moved ? new.path : old.path, forKey: "inbox")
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
        guard !isPreview else { return }
        let on = sleepSyncEnabled && SleepHelper.isInstalled
        SleepHelper.writeConfig(enabled: on, intervalMinutes: sleepIntervalMinutes,
                                windowSeconds: sleepWindowSeconds, minBattery: macMinBattery,
                                skipSession: sleepSkipWhenAway, requireAC: macMustCharge)
        store.sleepSchedule = on ? SleepSchedule(intervalMinutes: sleepIntervalMinutes,
                                                 windowSeconds: sleepWindowSeconds,
                                                 requirePhoneCharging: phoneMustCharge,
                                                 phoneMinBattery: phoneMinBattery) : nil
    }

    private func installSleepHelper() {
        do {
            try SleepHelper.install()
            helperInstalled = true
            sleepMessage = nil
            log("Sleep helper installed", symbol: "moon.zzz")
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
            log("Sleep helper removed", symbol: "moon.zzz")
        } catch {
            sleepMessage = error.localizedDescription
        }
    }

    // MARK: Updates

    private var updateCheckedAt = Date.distantPast

    /// When DroidDrop starts or its menu opens, at most once an hour. Says nothing unless there's a newer version.
    func checkForUpdatesNowAndThen() {
        guard !isPreview, !AppDefaults.embedded, !isUpdating, Date().timeIntervalSince(updateCheckedAt) > 3600 else { return }
        if case .available = update { return }
        updateCheckedAt = Date()
        Task { await checkForUpdates(silent: true) }
    }

    var isUpdating: Bool {
        switch update {
        case .checking, .working: return true
        default: return false
        }
    }

    /// The Update button: looks for a newer version and installs it.
    func updateNow() async {
        guard !isUpdating else { return }
        await checkForUpdates()
        if case let .available(build) = update { await installUpdate(build: build) }
    }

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
            log("Paired with \(device)", symbol: "link")
            refresh()
        case .pairingChanged:
            refresh()
        case .phoneDone:
            phoneDonePending = true
            releaseIfIdle()
        case let .restored(device):
            log("\(device) restored its settings and history", symbol: "arrow.counterclockwise")
            refresh()
        case let .received(device, _):
            noteReceived(from: device)
            scheduleRefresh()
            startImports()
        }
    }

    /// Updates everything shown in the menu. The inbox size is re-measured at most every
    /// 15 seconds unless `scanDisk` is set (e.g. when the menu opens).
    func refresh(scanDisk: Bool = false) {
        pairingCode = store.pairingCode
        devices = store.allDevices()
        counts = store.counts()
        addresses = NetInfo.localIPv4Addresses()
        if scanDisk || Date().timeIntervalSince(lastDiskScan) > 15 { refreshDiskUsage() }
    }

    /// Many photos can arrive per second; redraw at most twice a second.
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    private var burst: (id: UUID, device: String, count: Int)?

    /// Groups a stream of arrivals into one line: "Received 37 photos from Pixel".
    private func noteReceived(from device: String) {
        if let b = burst, b.device == device, let i = activity.firstIndex(where: { $0.id == b.id }), i == 0,
           Date().timeIntervalSince(activity[0].date) < 120 {
            burst?.count += 1
            activity[0].date = Date()
            activity[0].text = "Received \(b.count + 1) items from \(device)"
        } else {
            log("Received 1 item from \(device)", symbol: "arrow.down.circle")
            burst = (activity[0].id, device, 1)
        }
    }

    /// Counts received files that are really still in the inbox, off the main thread.
    func refreshDiskUsage() {
        if diskScanRunning { diskScanAgain = true; return }
        diskScanRunning = true
        lastDiskScan = Date()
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

    func log(_ message: String, symbol: String = "info.circle", isError: Bool = false) {
        activity.insert(ActivityItem(date: Date(), symbol: symbol, text: message, isError: isError), at: 0)
        if activity.count > 50 { activity.removeLast(activity.count - 50) }
    }

    // MARK: Adding to Photos

    private var accessLevel: PHAccessLevel {
        albumName.trimmingCharacters(in: .whitespaces).isEmpty && !store.hasPendingBursts() ? .addOnly : .readWrite
    }

    /// "20261221_091500" → "Burst 21 Dec 2026, 09:15:00"
    nonisolated static func burstAlbumName(_ id: String) -> String {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyyMMdd_HHmmss"
        guard let date = parse.date(from: id) else { return "Burst \(id)" }
        let show = DateFormatter()
        show.dateStyle = .medium
        show.timeStyle = .medium
        return "Burst \(show.string(from: date))"
    }

    private func burstAlbum(_ id: String) async -> PHAssetCollection? {
        if let a = burstAlbums[id] { return a }
        let a = try? await PhotosImporter.album(named: Self.burstAlbumName(id))
        burstAlbums[id] = a
        return a
    }

    func startImports() {
        guard importToPhotos, importTask == nil else { return }
        importTask = Task { [weak self] in
            guard let self else { return }
            let finishedNormally = await self.runImports()
            self.importTask = nil
            // Files that arrived during the last moments of the run.
            if finishedNormally, self.store.hasPending() {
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
            log("Not allowed to add to Photos. Allow it in System Settings › Privacy & Security › Photos.", symbol: "exclamationmark.triangle", isError: true)
            return false
        }

        isImporting = true
        defer { isImporting = false; refresh(); releaseIfIdle() }

        let name = albumName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty && cachedAlbum == nil {
            do { cachedAlbum = try await PhotosImporter.album(named: name) } catch {
                log("Couldn't create album “\(name)”: \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
            }
        }

        var added = 0
        while importToPhotos {
            let keys = store.keys(where: { $0.state == .received })
            if keys.isEmpty { break }
            for key in keys {
                guard importToPhotos else { break }
                ActivityStamp.touch() // keeps a lid-closed Mac awake until importing is done
                var albums: [PHAssetCollection] = []
                if !name.isEmpty, let main = cachedAlbum { albums.append(main) }
                if let id = store.entry(key)?.burstId, let burst = await burstAlbum(id) { albums.append(burst) }
                if await importOne(key, albums: albums) { added += 1 }
                if added % 20 == 0 { counts = store.counts() }
            }
        }
        if added > 0 { log("Added \(added) item\(added == 1 ? "" : "s") to Photos", symbol: "photo.on.rectangle") }
        return importToPhotos
    }

    private func importOne(_ key: String, albums: [PHAssetCollection]) async -> Bool {
        guard let entry = store.entry(key) else { return false }
        let url = URL(fileURLWithPath: entry.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            store.update(key) { $0.state = .failed; $0.error = "File is missing from the inbox" }
            return false
        }
        do {
            let id = try await PhotosImporter.importFile(
                url, isVideo: entry.isVideo, originalName: entry.originalName,
                date: entry.needsExplicitDate ? entry.dateTaken : nil, albums: albums
            )
            store.update(key) { $0.state = .imported; $0.assetId = id; $0.error = nil }
            removeInboxCopy(key: key, url: url)
            return true
        } catch {
            store.update(key) { $0.state = .failed; $0.error = error.localizedDescription }
            log("Photos couldn't add \(entry.originalName): \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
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
        log("\(cleanup == .trash ? "Moved" : "Deleted") \(keys.count) inbox file\(keys.count == 1 ? "" : "s") already in Photos", symbol: "trash")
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
        link.deviceRemoved(device.id)
        log("Unpaired \(device.name)", symbol: "link")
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
            log("Couldn't change Open at Login: \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
        }
    }
}
