import AppKit
import UserNotifications

/// A notification that appeared on the phone.
struct PhoneNote {
    let key: String
    let package: String
    let app: String
    let title: String
    let text: String
    let canReply: Bool
    let icon: Data
    /// The icon is a picture of the sender, not just the app's. Unknown for an older DroidDrop on the phone.
    let isPhoto: Bool?
    let link: NoteLink

    init?(_ m: LinkMessage) {
        guard let key = m.header["key"] as? String, let package = m.header["pkg"] as? String else { return nil }
        self.key = key
        self.package = package
        app = m.header["app"] as? String ?? package
        title = m.header["title"] as? String ?? ""
        text = m.header["text"] as? String ?? ""
        canReply = m.header["reply"] as? Bool ?? false
        icon = m.payload
        isPhoto = m.header["photo"] as? Bool
        link = NoteLink(key: key, package: package, title: title, text: text, account: m.header["sub"] as? String,
                        chat: m.header["chat"] as? String, isGroup: m.header["group"] as? Bool ?? false,
                        isMessage: m.header["msg"] as? Bool, site: m.header["site"] as? String,
                        posted: (m.header["time"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date(),
                        time: (m.header["when"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil })
        if title.isEmpty && text.isEmpty { return nil }
    }

    /// About an alarm or timer that nobody answered.
    init(missed alarm: RingingAlarm, icon: Data, clock: AlarmTime = .system) {
        package = alarm.package ?? "droiddrop.clock"
        key = "0|\(package)|\(PhoneNote.missed)|\(alarm.key)"
        app = alarm.app ?? "Clock"
        title = alarm.isTimer ? "Missed timer" : "Missed alarm"
        text = "\(alarm.title) · \(clock.text(alarm.time)) on \(alarm.phoneName)"
        canReply = false
        self.icon = icon
        isPhoto = false
        link = NoteLink(key: key, package: package)
    }

    private static let missed = "droiddrop-missed"
    /// The alarm that a notification of ours is about.
    static func missedAlarm(_ key: String) -> String? {
        let parts = key.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        return parts.count == 4 && parts[2] == missed ? String(parts[3]) : nil
    }
}

/// Shows phone notifications as Mac notifications, and passes on what the person does with them.
@MainActor
final class PhoneNotifier: NSObject, UNUserNotificationCenterDelegate {
    var onAuthorization: ((Bool) -> Void)?
    var onDismiss: ((_ phoneID: String, _ key: String) -> Void)?
    var onReply: ((_ phoneID: String, _ key: String, _ text: String) -> Void)?
    var onMute: ((_ phoneID: String, _ package: String, _ name: String) -> Void)?
    var onMissedAlarm: ((_ key: String) -> Void)?
    var onOpen: ((_ phoneID: String, _ link: NoteLink) -> Void)?

    /// The phone's apps with a notification app of their own, for their own icon.
    let apps: NoteAppMaker
    /// Show notifications with the icon of the phone's app where that's possible.
    var ownIcons = false { didSet { if oldValue && !ownIcons { apps.removeAll() } } }

    private nonisolated static let prefix = "dropdroid."
    private nonisolated static let note = "dropdroid.note", replyNote = "dropdroid.note.reply", file = "dropdroid.file"
    /// macOS "reopens" the app when a notification is clicked, and MacMod's shows its settings then. This tells
    /// MacMod's that it was a notification. It listens for the same name.
    nonisolated static let clicked = Notification.Name("MacModNotificationClicked")
    private var ready = false

    init(folder: URL) {
        apps = NoteAppMaker(folder: folder)
        super.init()
    }

    /// Inside MacMod's another tool may use notifications as well; what isn't ours goes to it.
    private weak var other: UNUserNotificationCenterDelegate?

    /// Only an app has a notification center; asking for it elsewhere (unit tests) crashes.
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        if !ready { ready = true; prepare(center) }
        return center
    }

    private func prepare(_ center: UNUserNotificationCenter) {
        if let current = center.delegate, current !== self { other = current }
        center.delegate = self
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let mute = UNNotificationAction(identifier: "mute", title: "Mute This App", options: [])
        let show = UNNotificationAction(identifier: "show", title: "Show in Finder", options: [.foreground])
        let mine: Set<UNNotificationCategory> = [
            // customDismissAction: closing it here also clears it on the phone.
            UNNotificationCategory(identifier: Self.note, actions: [mute], intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(identifier: Self.replyNote, actions: [reply, mute], intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(identifier: Self.file, actions: [show], intentIdentifiers: []),
        ]
        center.getNotificationCategories { existing in
            center.setNotificationCategories(existing.filter { !$0.identifier.hasPrefix(Self.prefix) }.union(mine))
        }
    }

    func requestAccess() {
        center?.requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            Task { @MainActor in self?.checkAccess() }
        }
    }

    func checkAccess() {
        center?.getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            guard status != .notDetermined else { return }
            Task { @MainActor in self?.onAuthorization?(status != .denied) }
        }
    }

    // MARK: Showing and removing

    private func identifier(_ key: String, _ phoneID: String) -> String { "\(Self.prefix)\(phoneID).\(key)" }

    func show(_ note: PhoneNote, from phone: LinkedPhone, severalPhones: Bool) {
        let content = UNMutableNotificationContent()
        content.title = note.title.isEmpty ? note.app : note.title
        content.subtitle = [note.title.isEmpty ? nil : note.app, severalPhones ? phone.name : nil]
            .compactMap { $0 }.joined(separator: " · ")
        content.body = note.text
        content.sound = .default
        content.threadIdentifier = "\(Self.prefix)\(phone.id).\(note.package)"
        content.categoryIdentifier = PhoneNote.missedAlarm(note.key) != nil ? "" : note.canReply ? Self.replyNote : Self.note
        content.userInfo = ["phone": phone.id, "key": note.key, "pkg": note.package, "app": note.app]
        content.userInfo["link"] = try? JSONEncoder().encode(note.link)
        if ownIcons, note.package != "droiddrop.clock", apps.show(content, identifier(note.key, phone.id), note, from: phone.id) { return }
        if let icon = attachment(note.icon) { content.attachments = [icon] }
        // The same identifier replaces the earlier version, as on the phone.
        center?.add(UNNotificationRequest(identifier: identifier(note.key, phone.id), content: content, trigger: nil))
    }

    func remove(key: String, phoneID: String) {
        apps.remove(identifier(key, phoneID), key: key)
        center?.removeDeliveredNotifications(withIdentifiers: [identifier(key, phoneID)])
    }

    func removeAll() {
        apps.removeAll()
        guard let center else { return }
        center.getDeliveredNotifications { delivered in
            center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix(Self.prefix) })
        }
    }

    private func connectedIdentifier(_ phoneID: String) -> String { "\(Self.prefix)connected.\(phoneID)" }

    func showConnected(_ phone: LinkedPhone) {
        let content = UNMutableNotificationContent()
        content.title = "\(phone.name) connected"
        content.body = "DroidDrop can reach your phone now."
        content.sound = .default
        // One per phone: a later one takes the place of the one before.
        center?.add(UNNotificationRequest(identifier: connectedIdentifier(phone.id), content: content, trigger: nil))
    }

    func removeConnected(_ phoneIDs: [String]) {
        center?.removeDeliveredNotifications(withIdentifiers: phoneIDs.map(connectedIdentifier))
    }

    private func batteryIdentifier(_ alert: BatteryAlerts.Alert, _ phoneID: String) -> String {
        "\(Self.prefix)battery.\(alert == .low ? "low" : "high").\(phoneID)"
    }

    func showBattery(_ alert: BatteryAlerts.Alert, percent: Int, of phone: LinkedPhone) {
        let content = UNMutableNotificationContent()
        switch alert {
        case .low:
            content.title = "\(phone.name): battery at \(percent)%"
            content.body = "Time to charge it."
        case .high:
            content.title = percent >= 100 ? "\(phone.name) is fully charged" : "\(phone.name) is charged to \(percent)%"
            content.body = "You can take it off the charger."
        }
        content.sound = .default
        center?.add(UNNotificationRequest(identifier: batteryIdentifier(alert, phone.id), content: content, trigger: nil))
    }

    func removeBattery(_ alert: BatteryAlerts.Alert, _ phoneIDs: [String]) {
        center?.removeDeliveredNotifications(withIdentifiers: phoneIDs.map { batteryIdentifier(alert, $0) })
    }

    func showFile(_ url: URL, from phone: String) {
        let content = UNMutableNotificationContent()
        content.title = url.lastPathComponent
        content.body = "From \(phone), saved in \(LinkModel.name(of: url.deletingLastPathComponent()))"
        content.sound = .default
        content.categoryIdentifier = Self.file
        content.userInfo = ["file": url.path]
        center?.add(UNNotificationRequest(identifier: "\(Self.prefix)file.\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// macOS moves the picture into its own store, so each notification gets its own copy.
    private func attachment(_ png: Data) -> UNNotificationAttachment? {
        guard !png.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dropdroid-\(UUID().uuidString).png")
        guard (try? png.write(to: url)) != nil else { return nil }
        if let a = try? UNNotificationAttachment(identifier: "icon", url: url) { return a }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    // MARK: What the person did

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        guard !notification.request.identifier.hasPrefix(Self.prefix) else { return done([.banner, .list, .sound]) }
        let other = MainActor.assumeIsolated { self.other }
        if other?.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: done) == nil { done([]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier || response.actionIdentifier == "show" {
            NotificationCenter.default.post(name: Self.clicked, object: nil)
        }
        guard response.notification.request.identifier.hasPrefix(Self.prefix) else {
            let other = MainActor.assumeIsolated { self.other }
            if other?.userNotificationCenter?(center, didReceive: response, withCompletionHandler: done) == nil { done() }
            return
        }
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        MainActor.assumeIsolated {
            if let path = info["file"] as? String {
                if action != UNNotificationDismissActionIdentifier {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            } else {
                self.did(action == UNNotificationDefaultActionIdentifier ? "open" : action == UNNotificationDismissActionIdentifier ? "dismiss" : action, info, text)
            }
        }
        done()
    }

    private func did(_ action: String, _ info: [AnyHashable: Any], _ text: String?) {
        guard let phone = info["phone"] as? String, let key = info["key"] as? String else { return }
        if let alarm = PhoneNote.missedAlarm(key) { // the phone doesn't know this one
            if action == "open" { onMissedAlarm?(alarm) }
            return
        }
        switch action {
        case "dismiss": onDismiss?(phone, key)
        case "reply": if let text, !text.isEmpty { onReply?(phone, key, text) }
        case "mute": if let package = info["pkg"] as? String { onMute?(phone, package, info["app"] as? String ?? package) }
        case "open":
            // Notifications from before this version only know the app.
            let link = (info["link"] as? Data).flatMap { try? JSONDecoder().decode(NoteLink.self, from: $0) }
                ?? (info["pkg"] as? String).map { NoteLink(key: key, package: $0) }
            if let link { onOpen?(phone, link) }
        default: break
        }
    }

    /// From one of the notification apps.
    func start() {
        apps.onAction = { [weak self] action, info, text in
            if action == "open" { NotificationCenter.default.post(name: Self.clicked, object: nil) }
            self?.did(action, info, text)
        }
        apps.start()
    }
}
