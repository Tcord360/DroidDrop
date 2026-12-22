import SwiftUI

/// An app on the phone, and whether its notifications come to this Mac. The phone keeps the choice.
struct PhoneApp: Identifiable, Equatable {
    var id: String      // Android package name
    var name: String
    var on: Bool

    static func list(_ m: LinkMessage) -> [PhoneApp] {
        (m.header["apps"] as? [[String: Any]] ?? []).compactMap { a in
            guard let id = a["pkg"] as? String, let on = a["on"] as? Bool else { return nil }
            return PhoneApp(id: id, name: a["name"] as? String ?? id, on: on)
        }
    }

    static func summary(_ apps: [PhoneApp]) -> String {
        let on = apps.filter(\.on).count
        return on == apps.count ? "All apps" : on == 0 ? "No apps" : "\(on) of \(apps.count) apps"
    }
}

/// Which of the phone's apps show their notifications here.
struct NoteAppsView: View {
    @ObservedObject var link: LinkModel
    let phone: LinkedPhone
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var apps: [PhoneApp] { link.apps[phone.id] ?? [] }
    private var found: [PhoneApp] { search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) } }
    private var allOn: Bool { apps.allSatisfy(\.on) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifications from \(phone.name)").font(.headline)
                    Text(PhoneApp.summary(apps)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(allOn ? "Deselect All" : "Select All") { link.setAllApps(!allOn, on: phone) }
                    .disabled(!link.online.contains(phone.id))
            }
            TextField("Search", text: $search).textFieldStyle(.roundedBorder)
            List(found) { app in
                Toggle(app.name, isOn: Binding(get: { app.on }, set: { link.setApp(app.id, $0, on: phone) }))
                    .toggleStyle(.checkbox)
            }
            .listStyle(.bordered)
            .disabled(!link.online.contains(phone.id))
            FooterText("Newly installed apps follow the last Select All or Deselect All.")
            HStack {
                if !link.online.contains(phone.id) {
                    Text("The phone isn't connected right now").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400, height: 520)
    }
}
