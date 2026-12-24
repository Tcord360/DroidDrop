import AppKit
import UserNotifications
setvbuf(stdout, nil, _IONBF, 0)
let c = UNUserNotificationCenter.current()
final class D: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler d: @escaping (UNNotificationPresentationOptions) -> Void) { d([.banner, .list]) }
}
let d = D(); c.delegate = d
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "ask"
if mode == "ask" {
    c.requestAuthorization(options: [.alert]) { ok, e in print("allowed", ok, e as Any); exit(0) }
} else {
    c.getNotificationSettings { s in
        print("previews", s.showPreviewsSetting.rawValue, "status", s.authorizationStatus.rawValue)
        c.getNotificationCategories { old in
            c.setNotificationCategories(old.union([UNNotificationCategory(identifier: "k.Discord", actions: [], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: "Discord notification", options: [.customDismissAction])]))
            let n = UNMutableNotificationContent(); n.title = "Anna"; n.subtitle = "Discord"; n.body = "Secret text"
            n.categoryIdentifier = mode == "with" ? "k.Discord" : ""
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil)) { print("added", $0 as Any) }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
}
app.run()
