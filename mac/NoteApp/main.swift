import AppKit
import UserNotifications

// A tiny app that shows the notifications of one app on the phone. macOS always shows the icon of the app that posts
// a notification, so DroidDrop makes a copy of this one per phone app, with that app's name and icon (NoteAppMaker.swift).
//
// Next to the app are "in", with what DroidDrop wants done, and "out", with what the person did, one JSON file each.
// "allowed" says what the person answered when macOS asked about this app's notifications.

final class NoteApp: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let folder = Bundle.main.bundleURL.deletingLastPathComponent()
    private lazy var center = UNUserNotificationCenter.current()
    private var quit: DispatchWorkItem?
    /// Alarms that ring now. macOS puts a notification away after a few seconds, so these come back.
    private var ringing: [String: (content: UNMutableNotificationContent, until: Date)] = [:]
    private var again: Timer?

    func applicationWillFinishLaunching(_ n: Notification) {
        center.delegate = self
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let mute = UNNotificationAction(identifier: "mute", title: "Mute This App", options: [])
        // customDismissAction: closing it here also clears it on the phone.
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "note", actions: [mute], intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(identifier: "reply", actions: [reply, mute], intentIdentifiers: [], options: [.customDismissAction]),
            // For alarms. Closing one leaves the phone ringing: it shouldn't silence an alarm by accident.
            UNNotificationCategory(identifier: "alarm", actions: [UNNotificationAction(identifier: "alarm-dismiss", title: "Dismiss", options: []),
                                                                  UNNotificationAction(identifier: "alarm-snooze", title: "Snooze", options: [])],
                                   intentIdentifiers: [], options: [.customDismissAction]),
        ])
    }

    func applicationDidFinishLaunching(_ n: Notification) { work() }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { work(); return false }

    private func work() {
        // macOS takes its question away when this app quits, so that waits for the answer.
        quit?.cancel()
        center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async {
                try? Data((allowed ? "yes" : "no").utf8).write(to: self.folder.appendingPathComponent("allowed"), options: .atomic)
                self.readAll(allowed)
                self.stayAwhile()
            }
        }
    }

    private func readAll(_ allowed: Bool) {
        let inbox = folder.appendingPathComponent("in", isDirectory: true)
        let files = ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            defer { try? FileManager.default.removeItem(at: file) }
            guard allowed, let data = try? Data(contentsOf: file),
                  let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let ids = m["remove"] as? [String] {
                ids.forEach { ringing[$0] = nil }
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
            if m["removeAll"] != nil { ringing = [:]; center.removeAllDeliveredNotifications() }
            guard let id = m["id"] as? String else { continue }
            let content = UNMutableNotificationContent()
            content.title = m["title"] as? String ?? ""
            content.subtitle = m["subtitle"] as? String ?? ""
            content.body = m["body"] as? String ?? ""
            content.sound = .default
            content.threadIdentifier = m["thread"] as? String ?? ""
            content.categoryIdentifier = m["alarm"] != nil ? "alarm" : m["reply"] as? Bool == true ? "reply" : "note"
            content.userInfo = m["info"] as? [String: Any] ?? [:]
            if let path = m["picture"] as? String,
               let picture = try? UNNotificationAttachment(identifier: "picture", url: URL(fileURLWithPath: path)) {
                content.attachments = [picture]
            }
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            if m["alarm"] != nil { ring(id, content) }
        }
    }

    /// Shows an alarm again, without a sound, until it stops or the person closes it. Not needed when they chose the
    /// style that stays on screen.
    private func ring(_ id: String, _ content: UNMutableNotificationContent) {
        guard let copy = content.mutableCopy() as? UNMutableNotificationContent else { return }
        copy.sound = nil
        ringing[id] = (copy, Date().addingTimeInterval(15 * 60))
        guard again == nil else { return }
        again = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in self?.showAgain() }
    }

    private func showAgain() {
        // Without DroidDrop nobody would say that it stopped.
        ringing = ringing.filter { $0.value.until > Date() && isHostRunning($0.value.content.userInfo) }
        guard !ringing.isEmpty else { again?.invalidate(); again = nil; return }
        center.getNotificationSettings { settings in
            guard settings.alertStyle == .banner else { return }
            DispatchQueue.main.async {
                for (id, alarm) in self.ringing { self.center.add(UNNotificationRequest(identifier: id, content: alarm.content, trigger: nil)) }
            }
        }
    }

    private func isHostRunning(_ info: [AnyHashable: Any]) -> Bool {
        guard let host = info["host"] as? String, let id = Bundle(path: host)?.bundleIdentifier else { return true }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    /// Notifications stay when this app quits, and macOS starts it again when one is clicked.
    private func stayAwhile() {
        quit?.cancel()
        let later = DispatchWorkItem { self.ringing.isEmpty ? NSApp.terminate(nil) : self.stayAwhile() }
        quit = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: later)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let request = response.notification.request
        if request.content.categoryIdentifier == "alarm", response.actionIdentifier != UNNotificationDefaultActionIdentifier {
            ringing[request.identifier] = nil
            if response.actionIdentifier == UNNotificationDismissActionIdentifier { return done() }
        }
        var m: [String: Any] = ["info": request.content.userInfo]
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier: m["action"] = "open"
        case UNNotificationDismissActionIdentifier: m["action"] = "dismiss"
        default: m["action"] = response.actionIdentifier
        }
        m["text"] = (response as? UNTextInputNotificationResponse)?.userText
        let out = folder.appendingPathComponent("out", isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: m) {
            try? data.write(to: out.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString).json"), options: .atomic)
        }
        DistributedNotificationCenter.default().postNotificationName(.init("com.photosync.note.out"), object: nil, userInfo: nil, deliverImmediately: true)
        // DroidDrop, or MacMod's with it inside, may not be running. It reads "out" when it starts.
        if let host = response.notification.request.content.userInfo["host"] as? String, let id = Bundle(path: host)?.bundleIdentifier {
            if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
                let how = NSWorkspace.OpenConfiguration()
                how.activates = false
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: host), configuration: how)
            } else if #available(macOS 14.0, *) {
                NSApp.yieldActivation(toApplicationWithBundleIdentifier: id) // what it opens may come to the front
            }
        }
        done()
    }
}

let app = NSApplication.shared
let delegate = NoteApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
