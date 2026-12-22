import AppKit
import Foundation

struct PhoneBattery: Equatable {
    var percent: Int
    var charging: Bool
}

struct MutedApp: Codable, Identifiable, Equatable {
    var id: String      // Android package name
    var name: String
}

/// What the Mac knows about connected phones, and what it can ask them to do:
/// show their notifications, send and receive files, ring.
@MainActor
final class LinkModel: ObservableObject {
    @Published private(set) var phones: [LinkedPhone] = []
    @Published private(set) var online: Set<String> = []
    @Published private(set) var battery: [String: PhoneBattery] = [:]
    @Published private(set) var ringing: Set<String> = []
    @Published private(set) var transfers: [LinkTransfer] = []
    @Published private(set) var notificationsDenied = false
    @Published private(set) var mutedApps: [MutedApp] = []
    @Published var showNotifications: Bool {
        didSet {
            guard !isPreview else { return }
            AppDefaults.store.set(showNotifications, forKey: "phoneNotifications")
            if showNotifications { askForNotifications() } else { notifier.removeAll() }
        }
    }

    /// Lines for the menu's Recent list.
    var onLog: ((_ text: String, _ symbol: String, _ isError: Bool) -> Void)?

    let server: LinkServer?
    let storage: PhoneStorage
    /// The phone as this Mac's trackpad and keyboard, and the other way around.
    let macControl: MacControl
    let phoneControl: PhoneControl
    let phoneScreen: PhoneScreen
    let macScreen: MacScreen
    private let isPreview: Bool
    private let notifier = PhoneNotifier()
    private let panels = LinkPanels()
    private let folder: URL
    private var phonesURL: URL { folder.appendingPathComponent("linked-phones.json") }

    init(preview: Bool, macName: String = "Mac", folder: URL = Store.supportDir) {
        isPreview = preview
        self.folder = folder
        let d = AppDefaults.store
        d.register(defaults: ["phoneNotifications": true])
        showNotifications = d.bool(forKey: "phoneNotifications")
        guard !preview else {
            server = nil
            storage = PhoneStorage(server: nil)
            macControl = MacControl(preview: true) { _, _ in }
            phoneControl = PhoneControl(preview: true) { _, _ in }
            phoneScreen = PhoneScreen(server: nil, control: phoneControl)
            macScreen = MacScreen(server: nil, control: macControl)
            return
        }

        if let data = d.data(forKey: "mutedPhoneApps"),
           let apps = try? JSONDecoder().decode([MutedApp].self, from: data) { mutedApps = apps }
        var saved: [LinkedPhone] = []
        if let data = try? Data(contentsOf: folder.appendingPathComponent("linked-phones.json")) {
            saved = (try? JSONDecoder().decode([LinkedPhone].self, from: data)) ?? []
        }
        var macID = d.string(forKey: "linkMacID") ?? ""
        if macID.isEmpty { macID = UUID().uuidString; d.set(macID, forKey: "linkMacID") }
        let server = LinkServer(macID: macID, macName: macName, phones: saved,
                                tempDir: folder.appendingPathComponent("incoming-link", isDirectory: true))
        self.server = server
        storage = PhoneStorage(server: server, folder: folder)
        macControl = MacControl(preview: false) { [weak server] m, id in server?.send(m, to: id) }
        phoneControl = PhoneControl(preview: false) { [weak server] m, id in server?.send(m, to: id) }
        phoneScreen = PhoneScreen(server: server, control: phoneControl)
        macScreen = MacScreen(server: server, control: macControl)
        phones = saved
        storage.onProblem = { [weak self] text in self?.onLog?(text, "externaldrive.badge.exclamationmark", true) }

        server.onOnline = { [weak self] ids in MainActor.assumeIsolated { self?.onlineChanged(ids) } }
        server.onPairRequest = { [weak self] r in MainActor.assumeIsolated { self?.pairRequestChanged(r) } }
        server.onPaired = { [weak self] p in MainActor.assumeIsolated { self?.paired(p) } }
        server.onMessage = { [weak self] m, p in MainActor.assumeIsolated { self?.handle(m, from: p) } }
        server.onTransfer = { [weak self] t in MainActor.assumeIsolated { self?.transferChanged(t) } }
        server.onFile = { [weak self] t, url in MainActor.assumeIsolated { self?.save(t, url) } }
        notifier.onAuthorization = { [weak self] allowed in self?.notificationsDenied = !allowed }
        notifier.onDismiss = { [weak self] phone, key in self?.server?.send(["t": "note-dismiss", "key": key], to: phone) }
        notifier.onReply = { [weak self] phone, key, text in
            self?.server?.send(["t": "note-reply", "key": key, "text": text], to: phone)
        }
        notifier.onMute = { [weak self] id, name in self?.mute(MutedApp(id: id, name: name)) }
        server.start()
        if !phones.isEmpty { askForNotifications() }
    }

    // MARK: Phones

    private func onlineChanged(_ ids: Set<String>) {
        online = ids
        ringing.formIntersection(ids)
        storage.onlineChanged(ids, phones: phones)
        macControl.onlineChanged(ids)
        phoneControl.onlineChanged(ids)
        phoneScreen.onlineChanged(ids)
        macScreen.onlineChanged(ids)
    }

    private func pairRequestChanged(_ request: LinkRequest?) {
        guard let request else { return panels.closeCode() }
        // Automated tests can't click.
        if ProcessInfo.processInfo.environment["DROIDDROP_LINK_ACCEPT"] == "1" {
            server?.answerPairing(request.id, accept: true)
            return
        }
        panels.showCode(request) { [weak self] accept in
            self?.server?.answerPairing(request.id, accept: accept)
        }
    }

    private func paired(_ phone: LinkedPhone) {
        phones.removeAll { $0.id == phone.id }
        phones.append(phone)
        savePhones()
        onLog?("Connected with \(phone.name)", "link", false)
        askForNotifications()
    }

    func disconnect(_ phone: LinkedPhone) {
        storage.forget(phone.id)
        if phoneScreen.phone?.id == phone.id { phoneScreen.stop() }
        if phoneControl.phone?.id == phone.id { phoneControl.stop() }
        server?.forget(phone.id)
        phones.removeAll { $0.id == phone.id }
        battery[phone.id] = nil
        transfers.removeAll { $0.phoneID == phone.id }
        savePhones()
    }

    /// The phone was unpaired for photos: end this connection too.
    func deviceRemoved(_ deviceID: String) {
        for phone in phones where phone.deviceID == deviceID { disconnect(phone) }
    }

    private func savePhones() {
        guard let data = try? JSONEncoder().encode(phones) else { return }
        try? data.write(to: phonesURL, options: .atomic)
        // It holds the keys: for this user's eyes only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: phonesURL.path)
    }

    // MARK: Messages

    private func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        switch m.type {
        case "status":
            guard let percent = m.header["battery"] as? Int, (0...100).contains(percent) else { return }
            battery[phone.id] = PhoneBattery(percent: percent, charging: m.header["charging"] as? Bool ?? false)
        case "ringing":
            if m.header["on"] as? Bool == true { ringing.insert(phone.id) } else { ringing.remove(phone.id) }
        case "storage":
            storage.phoneSaid(m, phone)
        case "control-start", "control-stop", "input": macControl.handle(m, from: phone)
        case "touch-state": phoneControl.heard(m, from: phone)
        case "screen-off": phoneScreen.refused(m, from: phone)
        case "mac-screen-start", "mac-screen-stop", "mac-screen-next": macScreen.handle(m, from: phone)
        case "mac-ask":
            server?.send(MacInfo.message(), to: phone.id)
        case "note":
            guard showNotifications, let note = PhoneNote(m), !mutedApps.contains(where: { $0.id == note.package }) else { return }
            notifier.show(note, from: phone, severalPhones: phones.count > 1)
        case "note-gone":
            if let key = m.header["key"] as? String { notifier.remove(key: key, phoneID: phone.id) }
        default: break // from a newer phone app
        }
    }

    // MARK: Notifications

    private func askForNotifications() {
        guard showNotifications, !phones.isEmpty else { return }
        notifier.requestAccess()
    }

    /// The person may have changed it in System Settings.
    func recheckNotifications() {
        if showNotifications && !phones.isEmpty { notifier.checkAccess() }
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func mute(_ app: MutedApp) {
        guard !mutedApps.contains(where: { $0.id == app.id }) else { return }
        mutedApps.append(app)
        saveMuted()
        onLog?("Muted \(app.name)", "bell.slash", false)
    }

    func unmute(_ app: MutedApp) {
        mutedApps.removeAll { $0.id == app.id }
        saveMuted()
    }

    private func saveMuted() {
        AppDefaults.store.set(try? JSONEncoder().encode(mutedApps), forKey: "mutedPhoneApps")
    }

    // MARK: Ringing

    func toggleRinging(_ phone: LinkedPhone) {
        server?.send(["t": "ring", "on": !ringing.contains(phone.id)], to: phone.id)
    }

    // MARK: Files

    /// A small window that stays in front, to drop files on from Finder.
    func showSendWindow(for phone: LinkedPhone) {
        panels.showDrop(phone: phone, link: self)
    }

    func chooseFiles(for phone: LinkedPhone) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Send"
        panel.message = "Choose files to send to \(phone.name)"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { send(panel.urls, to: phone) }
    }

    /// Folders are skipped. Returns how many files were queued.
    @discardableResult
    func send(_ urls: [URL], to phone: LinkedPhone) -> Int {
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        for url in files { server?.sendFile(url, to: phone.id) }
        return files.count
    }

    /// Transfers worth showing: what's under way, waiting or went wrong.
    func activeTransfers(_ phoneID: String) -> [LinkTransfer] {
        transfers.filter { $0.phoneID == phoneID && $0.state != .done }
    }

    private func transferChanged(_ t: LinkTransfer) {
        let phone = phones.first { $0.id == t.phoneID }?.name ?? "your phone"
        switch t.state {
        case .done:
            transfers.removeAll { $0.id == t.id }
            if t.toPhone { onLog?("Sent \(t.name) to \(phone)", "paperplane", false) }
        case .failed(let reason):
            transfers.removeAll { $0.id == t.id }
            onLog?("\(t.name): \(reason)", "exclamationmark.triangle", true)
        case .waiting, .moving:
            guard let i = transfers.firstIndex(where: { $0.id == t.id }) else { return transfers.append(t) }
            // Many pieces arrive per second; redraw per percent.
            let step = max(1, t.size / 100)
            if transfers[i].state != t.state || t.moved == t.size || t.moved < transfers[i].moved
                || t.moved - transfers[i].moved >= step { transfers[i] = t }
        }
    }

    /// Moves a received file to Downloads. The first time, macOS asks whether that's allowed,
    /// so it happens off the main thread.
    private func save(_ transfer: LinkTransfer, _ temporary: URL) {
        let server = server
        let phone = phones.first { $0.id == transfer.phoneID }?.name ?? "your phone"
        let folder = Self.downloads
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { () throws -> URL in
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = SyncService.uniqueURL(in: folder, name: transfer.name)
                try FileManager.default.moveItem(at: temporary, to: target)
                return target
            }
            switch result {
            case .success(let url):
                server?.confirmFile(transfer, error: nil)
                await self?.saved(url, from: phone)
            case .failure(let error):
                try? FileManager.default.removeItem(at: temporary)
                server?.confirmFile(transfer, error: "The Mac couldn't save it: \(error.localizedDescription)")
            }
        }
    }

    private func saved(_ url: URL, from phone: String) {
        onLog?("\(url.lastPathComponent) is in Downloads", "arrow.down.doc", false)
        notifier.showFile(url, from: phone)
    }

    private static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    // MARK: Sample data for screenshots

    func loadPreviewData(busy: Bool) {
        let phone = LinkedPhone(id: "p", name: "Samsung SM-S721B", key: Data(), pairedAt: Date(), deviceID: "1")
        phones = [phone]
        online = ["p"]
        battery = ["p": PhoneBattery(percent: 82, charging: busy)]
        storage.loadPreviewData(phoneID: "p", open: busy)
        mutedApps = [MutedApp(id: "com.example.game", name: "Candy Game")]
        if busy {
            ringing = ["p"]
            transfers = [LinkTransfer(id: "t", phoneID: "p", name: "Holiday video.mp4", size: 100, toPhone: true,
                                      moved: 64, state: .moving)]
        }
    }
}
