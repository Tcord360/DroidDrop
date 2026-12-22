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
        link = NoteLink(key: key, package: package, title: title, text: text, account: m.header["sub"] as? String,
                        chat: m.header["chat"] as? String, isGroup: m.header["group"] as? Bool ?? false,
                        isMessage: m.header["msg"] as? Bool, site: m.header["site"] as? String,
                        posted: (m.header["time"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date())
        if title.isEmpty && text.isEmpty { return nil }
    }
}

/// Shows phone notifications as Mac notifications, and passes on what the person does with them.
@MainActor
final class PhoneNotifier: NSObject, UNUserNotificationCenterDelegate {
    var onAuthorization: ((Bool) -> Void)?
    var onDismiss: ((_ phoneID: String, _ key: String) -> Void)?
    var onReply: ((_ phoneID: String, _ key: String, _ text: String) -> Void)?
    var onMute: ((_ phoneID: String, _ package: String, _ name: String) -> Void)?
    var onOpen: ((_ phoneID: String, _ link: NoteLink) -> Void)?

    private nonisolated static let prefix = "dropdroid."
    private nonisolated static let note = "dropdroid.note", replyNote = "dropdroid.note.reply", file = "dropdroid.file"
    /// macOS "reopens" the app when a notification is clicked, and MacMod's shows its settings then. This tells
    /// MacMod's that it was a notification. It listens for the same name.
    nonisolated static let clicked = Notification.Name("MacModNotificationClicked")
    private var ready = false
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
        content.categoryIdentifier = note.canReply ? Self.replyNote : Self.note
        content.userInfo = ["phone": phone.id, "key": note.key, "pkg": note.package, "app": note.app]
        content.userInfo["link"] = try? JSONEncoder().encode(note.link)
        if let icon = attachment(note.icon) { content.attachments = [icon] }
        // The same identifier replaces the earlier version, as on the phone.
        center?.add(UNNotificationRequest(identifier: identifier(note.key, phone.id), content: content, trigger: nil))
    }

    func remove(key: String, phoneID: String) {
        center?.removeDeliveredNotifications(withIdentifiers: [identifier(key, phoneID)])
    }

    func removeAll() {
        guard let center else { return }
        center.getDeliveredNotifications { delivered in
            center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix(Self.prefix) })
        }
    }

    func showFile(_ url: URL, from phone: String) {
        let content = UNMutableNotificationContent()
        content.title = url.lastPathComponent
        content.body = "From \(phone), saved in Downloads"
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
            } else if let phone = info["phone"] as? String, let key = info["key"] as? String {
                switch action {
                case UNNotificationDismissActionIdentifier: self.onDismiss?(phone, key)
                case "reply": if let text, !text.isEmpty { self.onReply?(phone, key, text) }
                case "mute":
                    if let package = info["pkg"] as? String { self.onMute?(phone, package, info["app"] as? String ?? package) }
                case UNNotificationDefaultActionIdentifier:
                    // Notifications from before this version only know the app.
                    let link = (info["link"] as? Data).flatMap { try? JSONDecoder().decode(NoteLink.self, from: $0) }
                        ?? (info["pkg"] as? String).map { NoteLink(key: key, package: $0) }
                    if let link { self.onOpen?(phone, link) }
                default: break
                }
            }
        }
        done()
    }
}
