import AppKit
import Foundation

/// The server is made after what sends through it.
private final class CalendarMessages { weak var server: LinkServer? }

struct PhoneBattery: Equatable {
    var percent: Int
    var charging: Bool
}

/// A phone's mobile network: its bars, 0 to 4, and what kind it is, like "4G", if the phone can tell.
struct PhoneSignal: Equatable {
    var level: Int
    var kind: String?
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
    /// The ones among them that are only reached over Bluetooth: too slow for storage and screens.
    @Published private(set) var near: Set<String> = []
    @Published private(set) var battery: [String: PhoneBattery] = [:]
    /// The mobile signal of phones with a SIM.
    @Published private(set) var signal: [String: PhoneSignal] = [:]
    @Published private(set) var ringing: Set<String> = []
    @Published private(set) var transfers: [LinkTransfer] = []
    @Published private(set) var notificationsDenied = false
    @Published private(set) var mutedApps: [MutedApp] = []
    /// Per phone, its apps and whether their notifications come here. Empty for phones with an older DroidDrop.
    @Published private(set) var apps: [String: [PhoneApp]] = [:]
    /// What a click on a phone notification opens.
    @Published var noteOpening: NoteOpening {
        didSet { if !isPreview { AppDefaults.store.set(noteOpening.rawValue, forKey: "phoneNoteOpening") } }
    }
    /// What a click on a Gmail notification opens, unless everything opens on the phone's screen.
    @Published var gmailOpening: GmailOpening {
        didSet { if !isPreview { AppDefaults.store.set(gmailOpening.rawValue, forKey: "phoneGmailOpening") } }
    }
    /// The Gmail addresses connected with an app password. The passwords are in the keychain.
    @Published private(set) var gmailAccounts: [String] = []
    /// Why the last click on an email in a connected address opened a search.
    @Published private(set) var gmailTrouble: [String: GmailLookup.Trouble] = [:]
    /// Addresses on Gmail notifications that aren't connected: a click on those can only search.
    @Published private(set) var otherGmail: [String] = []
    /// Notifications with the icon of the phone's app instead of this one's.
    @Published var ownIcons: Bool {
        didSet {
            guard !isPreview else { return }
            AppDefaults.store.set(ownIcons, forKey: "phoneNoteIcons")
            notifier.ownIcons = ownIcons
        }
    }
    /// Leaves out what this Mac also shows by itself.
    @Published var hidesTwins: Bool {
        didSet {
            guard !isPreview else { return }
            AppDefaults.store.set(hidesTwins, forKey: "phoneNoteTwins")
            watchForTwins()
        }
    }
    private var twins = TwinNotes()
    private let banners = NativeBanners()
    private(set) var hiddenTwins = 0
    /// Notifications that wait a moment, because this Mac may show the same one.
    private var waitingNotes: [String: (note: PhoneNote, phone: LinkedPhone, id: UUID)] = [:]
    @Published var showNotifications: Bool {
        didSet {
            guard !isPreview else { return }
            AppDefaults.store.set(showNotifications, forKey: "phoneNotifications")
            if showNotifications { askForNotifications() } else { notifier.removeAll() }
            watchForTwins()
        }
    }

    /// A notification on this Mac each time a phone connects.
    @Published var notifiesOnConnect: Bool {
        didSet {
            guard !isPreview else { return }
            AppDefaults.store.set(notifiesOnConnect, forKey: "phoneConnectNotice")
            if notifiesOnConnect { askForNotifications() } else { notifier.removeConnected(phones.map(\.id)) }
        }
    }
    private var connectNotices = ConnectNotices()

    /// A notification when a phone's battery is down to this level, or has charged to that one. 0 is off.
    @Published var phoneLowAlert: Int {
        didSet { batteryAlertsChanged("phoneLowAlert", phoneLowAlert, .low) }
    }
    @Published var phoneHighAlert: Int {
        didSet { batteryAlertsChanged("phoneHighAlert", phoneHighAlert, .high) }
    }
    private var batteryAlerts: [String: BatteryAlerts] = [:]
    /// The tests listen here.
    var batteryAlerted: ((_ alert: BatteryAlerts.Alert, _ percent: Int) -> Void)?
    /// This Mac's battery, as the phones were last told.
    private var macPower: MacBattery.Level?

    /// Where files from the phone go, when it isn't Downloads.
    @Published private(set) var chosenInbox: URL?

    /// Lines for the menu's Recent list.
    var onLog: ((_ text: String, _ symbol: String, _ isError: Bool) -> Void)?

    /// Opens a website; the tests put something else here.
    var openPage: (_ url: URL, _ inBrowser: Bool) -> Void = { NoteLink.open($0, inBrowser: $1) }
    /// Opens an app on this Mac, at a link when there is one.
    var openApp: (_ app: URL, _ link: URL?, _ done: @escaping @MainActor (Bool) -> Void) -> Void = { MacApps.open($0, $1, done: $2) }

    /// The tests put something else here, too.
    var lockMac: () -> Void = MacLock.lock
    var isLocked: () -> Bool = { MacLock.isLocked }

    let server: LinkServer?
    let storage: PhoneStorage
    /// The phone as this Mac's trackpad and keyboard, and the other way around.
    let macControl: MacControl
    let phoneControl: PhoneControl
    let phoneScreen: PhoneScreen
    let macScreen: MacScreen
    let dexScreen: DexScreen
    let macFiles: MacFiles
    /// What plays here, on the phone; and the other way around.
    let macMedia: MacMedia
    let phoneMedia: PhoneMedia
    /// This Mac's notifications, on the phone.
    let macNotes: MacNotes
    let alarms: PhoneAlarms
    /// The cable between them, when there is one.
    let cable: Cable
    /// Bluetooth, for when there's no other way.
    let bluetooth: Bluetooth
    let calendars: CalendarSync
    private let isPreview: Bool
    let notifier: PhoneNotifier
    private let panels = LinkPanels()
    private let folder: URL
    private var phonesURL: URL { folder.appendingPathComponent("linked-phones.json") }

    init(preview: Bool, macName: String = "Mac", folder: URL = Store.supportDir, macCalendars: CalStore? = nil) {
        isPreview = preview
        self.folder = folder
        notifier = PhoneNotifier(folder: folder)
        let macFiles = MacFiles(preview: preview)
        self.macFiles = macFiles
        alarms = PhoneAlarms(preview: preview, folder: folder)
        macNotes = MacNotes(preview: preview)
        dexScreen = DexScreen(preview: preview)
        cable = Cable(preview: preview, macName: macName)
        bluetooth = Bluetooth(preview: preview)
        let calendarMessages = CalendarMessages()
        calendars = CalendarSync(preview: preview, folder: folder, mac: macCalendars ?? MacCalendars(),
                                 access: { macCalendars == nil ? MacCalendarAccess.state : .allowed }) { calendarMessages.server?.send($0, to: $1) }
        let d = AppDefaults.store
        d.register(defaults: ["phoneNotifications": true, "phoneLowAlert": 20, "phoneHighAlert": 100])
        showNotifications = d.bool(forKey: "phoneNotifications")
        notifiesOnConnect = d.bool(forKey: "phoneConnectNotice")
        phoneLowAlert = d.integer(forKey: "phoneLowAlert")
        phoneHighAlert = d.integer(forKey: "phoneHighAlert")
        noteOpening = d.string(forKey: "phoneNoteOpening").flatMap { NoteOpening(rawValue: $0) } ?? .webApp
        gmailOpening = d.string(forKey: "phoneGmailOpening").flatMap { GmailOpening(rawValue: $0) } ?? .search
        ownIcons = d.bool(forKey: "phoneNoteIcons")
        hidesTwins = d.bool(forKey: "phoneNoteTwins")
        chosenInbox = preview ? nil : d.string(forKey: "phoneFilesFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        gmailAccounts = preview ? [] : d.stringArray(forKey: "phoneGmailAccounts") ?? []
        otherGmail = preview ? [] : d.stringArray(forKey: "phoneGmailOthers") ?? []
        guard !preview else {
            server = nil
            storage = PhoneStorage(server: nil)
            macControl = MacControl(preview: true) { _, _ in }
            phoneControl = PhoneControl(preview: true) { _, _ in }
            phoneScreen = PhoneScreen(server: nil, control: phoneControl)
            macScreen = MacScreen(server: nil, control: macControl)
            macMedia = MacMedia(preview: true) { _, _ in }
            phoneMedia = PhoneMedia(preview: true) { _, _ in }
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
        calendarMessages.server = server
        storage = PhoneStorage(server: server, folder: folder)
        macControl = MacControl(preview: false) { [weak server] m, id in server?.send(m, to: id) }
        phoneControl = PhoneControl(preview: false) { [weak server] m, id in server?.send(m, to: id) }
        phoneScreen = PhoneScreen(server: server, control: phoneControl)
        macScreen = MacScreen(server: server, control: macControl)
        macMedia = MacMedia(preview: false) { [weak server] m, id in server?.send(m, to: id) }
        phoneMedia = PhoneMedia(preview: false, folder: folder) { [weak server] m, id in server?.send(m, to: id) }
        dexScreen.server = server
        phoneScreen.touches = PhoneTouches(server: server, dex: dexScreen)
        dexScreen.serial = { [weak self] in self?.cable.serial(of: $0) }
        cable.onConnected = { [weak self] id, serial in
            guard let self, let phone = phones.first(where: { $0.id == id }), mayHaveDex(phone) else { return }
            dexScreen.cabled(phone, serial: serial)
        }
        phones = saved
        calendars.onLog = { [weak self] in self?.onLog?($0, $1, $2) }
        storage.onProblem = { [weak self] text in self?.onLog?(text, "externaldrive.badge.exclamationmark", true) }

        macNotes.send = { [weak server] m, id in server?.send(m, to: id) }
        macNotes.onChange = { [weak self] in
            guard let self else { return }
            for id in self.online { self.tellAboutMac(id) }
        }
        server.onOnline = { [weak self] ids, near in MainActor.assumeIsolated { self?.onlineChanged(ids, near) } }
        server.onPairRequest = { [weak self] r in MainActor.assumeIsolated { self?.pairRequestChanged(r) } }
        server.onPaired = { [weak self] p in MainActor.assumeIsolated { self?.paired(p) } }
        server.onMessage = { [weak self] m, p in MainActor.assumeIsolated { self?.handle(m, from: p) } }
        server.onTransfer = { [weak self] t in MainActor.assumeIsolated { self?.transferChanged(t) } }
        server.onFile = { [weak self] t, url in MainActor.assumeIsolated { self?.save(t, url) } }
        server.onStream = { name in name == "files" ? macFiles.session() : nil }
        macFiles.onChange = { [weak self] in
            guard let self else { return }
            for id in self.online { self.tellAboutMac(id) }
            self.panels.closeFiles()
        }
        MacLock.watch { [weak self] in
            guard let self else { return }
            for id in self.online { self.tellAboutMac(id) }
        }
        macFiles.ask = { [weak self] phone in self?.panels.askFiles(phone: phone) { self?.macFiles.decide($0) } }
        macMedia.onChange = { [weak self] in self?.phoneMedia.macTrack = self?.macMedia.track }
        macMedia.stepAside = { [weak self] in self?.phoneMedia.stepAside() ?? false }
        phoneMedia.onNeed = { [weak self] in self?.macMedia.isNeededHere = $0 }
        notifier.onAuthorization = { [weak self] allowed in self?.notificationsDenied = !allowed }
        notifier.onDismiss = { [weak self] phone, key in self?.server?.send(["t": "note-dismiss", "key": key], to: phone) }
        notifier.onReply = { [weak self] phone, key, text in
            self?.server?.send(["t": "note-reply", "key": key, "text": text], to: phone)
        }
        notifier.onMute = { [weak self] phone, id, name in self?.mute(MutedApp(id: id, name: name), on: phone) }
        notifier.onOpen = { [weak self] phone, link in self?.open(link, from: phone) }
        notifier.ownIcons = ownIcons
        notifier.apps.askIcon = { [weak self] package, phone in self?.server?.send(["t": "icon-ask", "pkg": package], to: phone) }
        notifier.start()
        watchForTwins()
        alarms.send = { [weak self] m, phone in self?.server?.send(m, to: phone) }
        let panel = AlarmPanel(alarms)
        alarms.show = { panel.show($0) }
        alarms.change = { panel.change($0) }
        alarms.hide = { panel.hide($0) }
        alarms.missed = { [weak self] alarm in
            guard let self, let phone = self.phones.first(where: { $0.id == alarm.phoneID }) else { return }
            self.notifier.requestAccess() // when the phone's other notifications are off, macOS may not have asked yet
            self.notifier.show(PhoneNote(missed: alarm, icon: self.alarms.iconData(for: alarm), clock: self.alarms.clock), from: phone, severalPhones: false)
        }
        alarms.found = { [weak self] alarm in
            self?.notifier.remove(key: PhoneNote(missed: alarm, icon: Data()).key, phoneID: alarm.phoneID)
        }
        notifier.onMissedAlarm = { [weak self] in self?.alarms.again($0) }
        cable.pairedPhoneCharges = { [weak self] in self?.battery.values.contains { $0.charging } ?? false }
        cable.onLog = { [weak self] in self?.onLog?($0, $1, $2) }
        bluetooth.onState = { [weak self] in
            guard let self else { return }
            for id in self.online { self.tellAboutMac(id) }
        }
        macPower = MacBattery.read()
        MacBattery.watch { [weak self] in self?.macPowerChanged(MacBattery.read()) }
        server.start()
        if !phones.isEmpty { askForNotifications() }
    }

    // MARK: Phones

    /// Connected well enough for storage and screens.
    func isFast(_ phone: LinkedPhone) -> Bool { online.contains(phone.id) && !near.contains(phone.id) }

    private func onlineChanged(_ ids: Set<String>, _ slow: Set<String>) {
        let fast = ids.subtracting(slow)
        near = slow
        for id in ids.subtracting(online) {
            server?.send(["t": "apps-ask"], to: id)
            tellMacPower(id)
        }
        // Kept up to date while it's off, too: a phone that is already here isn't news when it's turned on.
        let news = connectNotices.news(online: ids, at: Date())
        if notifiesOnConnect {
            for phone in phones where news.contains(phone.id) { notifier.showConnected(phone) }
        }
        online = ids
        ringing.formIntersection(ids)
        storage.onlineChanged(fast, phones: phones)
        macControl.onlineChanged(ids)
        phoneControl.onlineChanged(ids)
        phoneScreen.onlineChanged(fast)
        dexScreen.onlineChanged(fast)
        macScreen.onlineChanged(fast)
        macMedia.onlineChanged(ids)
        phoneMedia.onlineChanged(ids)
        alarms.onlineChanged(ids)
        macNotes.onlineChanged(ids)
        calendars.onlineChanged(ids, phones: phones)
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
        if dexScreen.phone?.id == phone.id { dexScreen.stop() }
        server?.forget(phone.id)
        calendars.forget(phone.id)
        phones.removeAll { $0.id == phone.id }
        battery[phone.id] = nil
        signal[phone.id] = nil
        batteryAlerts[phone.id] = nil
        notifier.removeBattery(.low, [phone.id])
        notifier.removeBattery(.high, [phone.id])
        apps[phone.id] = nil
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

    /// Only Samsung has DeX. A phone's name starts with its maker.
    func mayHaveDex(_ phone: LinkedPhone) -> Bool { phone.name.lowercased().hasPrefix("samsung") }

    /// DeX goes over the connection, or over adb when a phone is on the cable. With the cable turned off here, only adb knows about one.
    func canStartDex(_ phone: LinkedPhone) -> Bool { isFast(phone) || !cable.plugged.isEmpty || !cable.isOn }

    /// For the top of a menu, like "Samsung SM-S721B: not connected".
    func heading(_ phone: LinkedPhone) -> String {
        guard online.contains(phone.id) else { return "\(phone.name): not connected" }
        let way = near.contains(phone.id) ? ", by Bluetooth" : ""
        guard let b = battery[phone.id] else { return "\(phone.name): connected\(way)" }
        return "\(phone.name): \(b.percent)%\(b.charging ? ", charging" : "")\(way)"
    }

    // MARK: Batteries

    private func checkBattery(_ phone: LinkedPhone, percent: Int, charging: Bool) {
        // What no longer applies goes away: plugged in, or taken off the charger.
        notifier.removeBattery(charging ? .low : .high, [phone.id])
        guard let alert = batteryAlerts[phone.id, default: BatteryAlerts()]
            .news(percent: percent, charging: charging, low: phoneLowAlert, high: phoneHighAlert) else { return }
        notifier.showBattery(alert, percent: percent, of: phone)
        batteryAlerted?(alert, percent)
    }

    private func batteryAlertsChanged(_ key: String, _ level: Int, _ alert: BatteryAlerts.Alert) {
        guard !isPreview else { return }
        AppDefaults.store.set(level, forKey: key)
        if level > 0 { askForNotifications() }
        notifier.removeBattery(alert, phones.map(\.id))
    }

    func macPowerChanged(_ level: MacBattery.Level?) {
        guard level != macPower else { return }
        macPower = level
        for id in online { tellMacPower(id) }
    }

    private func tellMacPower(_ phoneID: String) {
        guard let macPower else { return }
        server?.send(["t": "mac-battery", "battery": macPower.percent, "charging": macPower.charging], to: phoneID)
    }

    // MARK: Messages

    private func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        switch m.type {
        case "status":
            guard let percent = m.header["battery"] as? Int, (0...100).contains(percent) else { return }
            let charging = m.header["charging"] as? Bool ?? false
            battery[phone.id] = PhoneBattery(percent: percent, charging: charging)
            checkBattery(phone, percent: percent, charging: charging)
            signal[phone.id] = (m.header["signal"] as? Int).map {
                PhoneSignal(level: min(max($0, 0), 4), kind: (m.header["network"] as? String).map { String($0.prefix(4)) })
            }
            cable.phoneCharges()
        case "dex-state": dexScreen.phoneSaid(m, from: phone)
        case "dex-start": if mayHaveDex(phone) { dexScreen.start(phone) }
        case "mirror-start": if isFast(phone) { phoneScreen.start(phone, mirroring: true) }
        case "ringing":
            if m.header["on"] as? Bool == true { ringing.insert(phone.id) } else { ringing.remove(phone.id) }
        case "storage":
            storage.phoneSaid(m, phone)
        case "control-start", "control-stop", "input": macControl.handle(m, from: phone)
        case "touch-state": phoneControl.heard(m, from: phone)
        case "screen-off": phoneScreen.refused(m, from: phone)
        case "mac-screen-start", "mac-screen-stop", "mac-screen-next": macScreen.handle(m, from: phone)
        case "media": phoneMedia.handle(m, from: phone)
        case "media-ask", "media-do": macMedia.handle(m, from: phone)
        case "mac-lock": lockMac()
        case "mac-notes-set", "mac-apps-ask", "mac-apps-set": macNotes.handle(m, from: phone.id)
        case "bluetooth":
            // Turned on or off on the phone. Another phone may still need it.
            if m.header["on"] as? Bool == true { bluetooth.isOn = true } else if phones.count == 1 { bluetooth.isOn = false }
            tellAboutMac(phone.id)
        case "mac-ask":
            tellAboutMac(phone.id)
        case "alarm", "alarm-gone", "alarm-stuck": alarms.handle(m, from: phone)
        case "files-ask": macFiles.phoneAsks(phone)
        case "note":
            guard showNotifications, let note = PhoneNote(m), !mutedApps.contains(where: { $0.id == note.package }),
                  !alarms.isKnownMissed(note) else { return }
            noticeMailbox(of: note.link)
            showUnlessTwin(note, from: phone)
        case "app-icon":
            guard let package = m.header["pkg"] as? String else { return }
            notifier.apps.iconCame(package, m.payload)
            alarms.iconCame(package, m.payload)
        case "apps": appsChanged(PhoneApp.list(m), on: phone)
        case "cal-state", "cal-changed", "cal-answer": calendars.heard(m, from: phone)
        case "note-gone":
            if let key = m.header["key"] as? String {
                waitingNotes[phone.id + key] = nil
                notifier.remove(key: key, phoneID: phone.id)
            }
        default: break // from a newer phone app
        }
    }

    private func tellAboutMac(_ phoneID: String) {
        server?.send(MacInfo.message().merging(["files": macFiles.state, "locked": isLocked(), "bluetooth": bluetooth.state.rawValue, "inbox": Self.name(of: inbox), "notes": macNotes.state]) { a, _ in a }, to: phoneID)
    }

    // MARK: Notifications

    var wantsNotifications: Bool { showNotifications || notifiesOnConnect || phoneLowAlert > 0 || phoneHighAlert > 0 }

    private func askForNotifications() {
        guard !phones.isEmpty else { return }
        if wantsNotifications { notifier.requestAccess() }
    }

    /// The person may have changed it in System Settings.
    func recheckNotifications() {
        if wantsNotifications && !phones.isEmpty { notifier.checkAccess() }
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// A click on a notification.
    func open(_ note: NoteLink, from phoneID: String) {
        let onPhone = noteOpening == .phone || (note.isGmail && gmailOpening == .phone)
        if noteOpening == .webApp, !onPhone, let app = MacApps.installed(for: note.package) {
            return openApp(app, note.appLink) { [weak self] worked in
                if !worked, let url = note.url { self?.openPage(url, false) }
            }
        }
        if !onPhone, let url = note.url {
            if note.isGmail, gmailOpening == .mail {
                noticeMailbox(of: note)
                if let email = gmailAccount(for: note) { return openMail(note, of: email, otherwise: url) }
                GmailLookup.log.notice("click: searching, \(note.mailbox == nil ? "the notification has no address" : "its address isn't connected", privacy: .public), \(self.gmailAccounts.count, privacy: .public) connected")
            }
            return openPage(url, noteOpening == .browser)
        }
        guard let phone = phones.first(where: { $0.id == phoneID }) else { return }
        phoneScreen.start(phone, opening: note)
    }

    // MARK: Notifications that come in twice

    var canSeeTwins: Bool { isPreview || NativeBanners.isAllowed }

    private func watchForTwins() {
        guard hidesTwins, showNotifications else {
            banners.stop()
            waitingNotes.values.forEach { showNow($0.note, from: $0.phone) }
            waitingNotes = [:]
            return
        }
        banners.contents = { [weak self] in self?.saw($0) }
        banners.start(every: 2) // macOS tells about most of them at once
    }

    private func saw(_ shown: [TwinNotes.Banner]) {
        for b in shown where twins.saw(b) {
            for (key, w) in waitingNotes where TwinNotes.isSame(b, app: w.note.app, title: w.note.title, text: w.note.text) {
                waitingNotes[key] = nil
                hiddenTwins += 1
            }
        }
    }

    private func showUnlessTwin(_ note: PhoneNote, from phone: LinkedPhone) {
        guard hidesTwins, !note.title.isEmpty else { return showNow(note, from: phone) }
        banners.start(every: 2) // in case macOS has only just allowed it
        guard NativeBanners.isAllowed else { return showNow(note, from: phone) }
        if twins.hasTwin(app: note.app, title: note.title, text: note.text) { return hiddenTwins += 1 }
        // Only what the Mac can also have waits: its own app is running, or it's a site that can send notifications.
        guard MacApps.isRunning(for: note.package) || note.link.hasKnownSite else { return showNow(note, from: phone) }
        let key = phone.id + note.key, id = UUID()
        waitingNotes[key] = (note, phone, id)
        DispatchQueue.main.asyncAfter(deadline: .now() + TwinNotes.patience) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let w = self.waitingNotes[key], w.id == id else { return }
                self.waitingNotes[key] = nil
                self.showNow(w.note, from: w.phone)
            }
        }
    }

    private func showNow(_ note: PhoneNote, from phone: LinkedPhone) {
        twins.shown(title: note.title.isEmpty ? note.app : note.title, text: note.text)
        notifier.show(note, from: phone, severalPhones: phones.count > 1)
    }

    // MARK: Connected Gmail

    /// The connected address this mail is in. Without an address in the notification, only when there's no choice.
    private func gmailAccount(for note: NoteLink) -> String? {
        guard let mailbox = note.mailbox else { return gmailAccounts.count == 1 ? gmailAccounts[0] : nil }
        return gmailAccounts.first { NoteLink.isSameMailbox($0, mailbox) }
    }

    /// Remembers an address that still has to be connected, so Settings can say so.
    private func noticeMailbox(of note: NoteLink) {
        guard note.isGmail, gmailOpening == .mail, let mailbox = note.mailbox, gmailAccount(for: note) == nil,
              !otherGmail.contains(where: { NoteLink.isSameMailbox($0, mailbox) }) else { return }
        setOtherGmail(Array((otherGmail + [mailbox]).suffix(5)))
    }

    private func setOtherGmail(_ list: [String]) {
        otherGmail = list
        if !isPreview { AppDefaults.store.set(list, forKey: "phoneGmailOthers") }
    }

    /// Opens the mail itself, or the search when that can't be found.
    private func openMail(_ note: NoteLink, of email: String, otherwise search: URL) {
        Task {
            var page: URL?
            var trouble: GmailLookup.Trouble?
            let start = Date()
            do {
                // Not on the main thread: macOS may ask whether the password may be used.
                if let password = await Task.detached(operation: { GmailKeychain.password(email) }).value {
                    page = try await GmailLookup.conversation(email, password, searches: note.gmailSearches, around: note.time ?? note.posted)
                        .flatMap { NoteLink.gmail(email, conversation: $0) }
                    if page == nil { trouble = .notFound }
                } else { trouble = .keychain }
            } catch GmailLookup.Problem.signIn { trouble = .signIn } catch { trouble = .unreachable }
            gmailTrouble[email] = trouble
            GmailLookup.log.notice("click: \(trouble?.rawValue ?? "found", privacy: .public) after \(Date().timeIntervalSince(start), format: .fixed(precision: 1), privacy: .public) s, with a time: \(note.time != nil, privacy: .public)")
            openPage(page ?? search, noteOpening == .browser)
        }
    }

    /// Checks the app password with Gmail and keeps it. Gives what went wrong, or nil.
    func connectGmail(_ address: String, password: String) async -> String? {
        let email = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.contains("@") else { return "Enter your whole address, such as name@gmail.com." }
        do { try await GmailLookup.check(email, password) } catch GmailLookup.Problem.signIn {
            return "Gmail doesn't accept this. Use an app password here, not your normal Google password."
        } catch { return "Gmail can't be reached right now. Try again later." }
        guard await Task.detached(operation: { GmailKeychain.save(email, password) }).value else { return "The password couldn't be saved in your keychain." }
        gmailTrouble[email] = nil
        if !gmailAccounts.contains(email) { setGmailAccounts(gmailAccounts + [email]) }
        setOtherGmail(otherGmail.filter { !NoteLink.isSameMailbox($0, email) })
        return nil
    }

    func disconnectGmail(_ email: String) {
        GmailKeychain.remove(email)
        gmailTrouble[email] = nil
        setGmailAccounts(gmailAccounts.filter { $0 != email })
    }

    private func setGmailAccounts(_ list: [String]) {
        gmailAccounts = list
        AppDefaults.store.set(list, forKey: "phoneGmailAccounts")
    }

    private func appsChanged(_ list: [PhoneApp], on phone: LinkedPhone) {
        apps[phone.id] = list
        // Muted on this Mac before the phone could keep that choice: hand it over.
        for app in mutedApps where list.contains(where: { $0.id == app.id }) {
            setApp(app.id, false, on: phone)
            unmute(app)
        }
    }

    func refreshApps(of phone: LinkedPhone) { server?.send(["t": "apps-ask"], to: phone.id) }

    /// Shown at once; the phone answers with the list as it is then.
    func setApp(_ id: String, _ on: Bool, on phone: LinkedPhone) {
        guard let i = apps[phone.id]?.firstIndex(where: { $0.id == id }) else { return }
        apps[phone.id]?[i].on = on
        server?.send(["t": "apps-set", "pkg": id, "on": on], to: phone.id)
    }

    func setAllApps(_ on: Bool, on phone: LinkedPhone) {
        apps[phone.id] = apps[phone.id]?.map { PhoneApp(id: $0.id, name: $0.name, on: on) }
        server?.send(["t": "apps-set", "on": on], to: phone.id)
    }

    private func mute(_ app: MutedApp, on phoneID: String) {
        if let phone = phones.first(where: { $0.id == phoneID }), online.contains(phoneID),
           apps[phoneID]?.contains(where: { $0.id == app.id }) == true {
            setApp(app.id, false, on: phone)
            onLog?("Muted \(app.name)", "bell.slash", false)
            return
        }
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

    enum SlowAnswer { case send, wait, cancel }
    /// Asks what to do with files that take long over Bluetooth; the tests put something else here.
    var askSlow: @MainActor (_ files: [URL], _ size: Int64, _ phone: LinkedPhone) -> SlowAnswer = { files, size, phone in
        let alert = NSAlert()
        alert.messageText = files.count == 1 ? "Send “\(files[0].lastPathComponent)” by Bluetooth?" : "Send \(files.count) files by Bluetooth?"
        alert.informativeText = "\(phone.name) is only connected by Bluetooth now, which is slow: \(formatBytes(size)) takes \(Bluetooth.time(for: size)). "
            + "If you wait, \(files.count == 1 ? "it goes" : "they go") by \(files.count == 1 ? "itself" : "themselves") as soon as there's Wi-Fi, a hotspot or a cable."
        alert.addButton(withTitle: "Wait for Wi-Fi")
        alert.addButton(withTitle: "Send Anyway")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .wait
        case .alertSecondButtonReturn: return .send
        default: return .cancel
        }
    }

    /// The person doesn't want to wait for something faster after all.
    func sendAnyway(_ transfer: LinkTransfer) { server?.sendAnyway(transfer.id, to: transfer.phoneID) }

    /// Waits for something faster than Bluetooth.
    func waitsForWifi(_ t: LinkTransfer) -> Bool { t.state == .waiting && !t.mayBeSlow && near.contains(t.phoneID) }

    /// Folders are skipped. Returns how many files there are to send; over Bluetooth, large ones ask first.
    @discardableResult
    func send(_ urls: [URL], to phone: LinkedPhone) -> Int {
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        let size = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        let isSmall = size <= Bluetooth.smallFile
        func queue(mayBeSlow: Bool) { for url in files { server?.sendFile(url, to: phone.id, mayBeSlow: mayBeSlow) } }
        guard near.contains(phone.id), !isSmall else { queue(mayBeSlow: isSmall); return files.count }
        // Finder waits for what was dropped here, so the question comes after that.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch self.askSlow(files, size, phone) {
                case .send: queue(mayBeSlow: true)
                case .wait: queue(mayBeSlow: false)
                case .cancel: break
                }
            }
        }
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
                || t.moved - transfers[i].moved >= step || transfers[i].mayBeSlow != t.mayBeSlow { transfers[i] = t }
        }
    }

    /// Where files from the phone go. Downloads as long as the chosen folder isn't there, like on a disk that's away.
    var inbox: URL {
        guard let chosenInbox, Self.isFolder(chosenInbox) else { return Self.downloads }
        return chosenInbox
    }

    /// Nil goes back to Downloads.
    func setInbox(_ folder: URL?) {
        chosenInbox = folder?.standardizedFileURL == Self.downloads.standardizedFileURL ? nil : folder
        AppDefaults.store.set(chosenInbox?.path, forKey: "phoneFilesFolder")
        for id in online { tellAboutMac(id) }
    }

    func chooseInbox() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = inbox
        panel.prompt = "Choose"
        panel.message = "Choose where files from your phone go"
        if panel.runModal() == .OK, let folder = panel.url { setInbox(folder) }
    }

    /// As Finder shows it.
    nonisolated static func name(of folder: URL) -> String { FileManager.default.displayName(atPath: folder.path) }

    private nonisolated static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Moves a received file to its folder. The first time, macOS asks whether that's allowed,
    /// so it happens off the main thread.
    private func save(_ transfer: LinkTransfer, _ temporary: URL) {
        let server = server
        let phone = phones.first { $0.id == transfer.phoneID }?.name ?? "your phone"
        let folder = inbox, downloads = Self.downloads
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { () throws -> URL in
                func move(to folder: URL) throws -> URL {
                    let target = SyncService.uniqueURL(in: folder, name: transfer.name)
                    try FileManager.default.moveItem(at: temporary, to: target)
                    return target
                }
                // The chosen folder can be read-only or not allowed: better in Downloads than nowhere.
                if folder != downloads, let saved = try? move(to: folder) { return saved }
                try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
                return try move(to: downloads)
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
        onLog?("\(url.lastPathComponent) is in \(Self.name(of: url.deletingLastPathComponent()))", "arrow.down.doc", false)
        notifier.showFile(url, from: phone)
    }

    static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    // MARK: Sample data for screenshots

    func loadPreviewDataByBluetooth() {
        near = ["p"]
        transfers = [LinkTransfer(id: "t", phoneID: "p", name: "Holiday video.mp4", size: 40_000_000, toPhone: true, mayBeSlow: false)]
    }

    func loadPreviewData(busy: Bool) {
        let phone = LinkedPhone(id: "p", name: "Samsung SM-S721B", key: Data(), pairedAt: Date(), deviceID: "1")
        phones = [phone]
        online = ["p"]
        if busy { cable.loadPreviewData(phoneID: "p") }
        bluetooth.loadPreviewData()
        battery = ["p": PhoneBattery(percent: 82, charging: busy)]
        signal = ["p": PhoneSignal(level: 3, kind: "5G")]
        storage.loadPreviewData(phoneID: "p", open: busy)
        calendars.loadPreviewData(ready: !busy)
        apps = ["p": [("Calendar", true), ("Candy Game", false), ("Gmail", true), ("Instagram", false), ("Messages", true),
                      ("Photos", true), ("Telegram", true), ("WhatsApp", true), ("YouTube", false)]
            .map { PhoneApp(id: $0.0, name: $0.0, on: $0.1) }]
        if busy {
            phoneMedia.loadPreviewData(phoneID: "p")
            ringing = ["p"]
            alarms.loadPreviewData()
            transfers = [LinkTransfer(id: "t", phoneID: "p", name: "Holiday video.mp4", size: 100, toPhone: true,
                                      moved: 64, state: .moving)]
        }
    }
}
