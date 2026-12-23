import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, photos, phone, clipboard, calendar, menu, sleep, updates
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .photos: return "Photos"
        case .phone: return "Phone"
        case .clipboard: return "Clipboard"
        case .calendar: return "Calendar"
        case .menu: return "Phone Icon"
        case .sleep: return "Sleep"
        case .updates: return "Updates"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .photos: return "photo.on.rectangle"
        case .phone: return "iphone"
        case .clipboard: return "doc.on.clipboard"
        case .calendar: return "calendar"
        case .menu: return "menubar.rectangle"
        case .sleep: return "moon"
        case .updates: return "arrow.down.circle"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    /// The same for every tab, so the window never changes size; longer tabs scroll. MacMod's puts an icon bar above it.
    static let height = max(400, min(620, (NSScreen.screens.map(\.visibleFrame.height).min() ?? 900) - 110))

    var body: some View {
        TabView(selection: $model.settingsTab) {
            ForEach(SettingsTab.allCases.filter { !(AppDefaults.embedded && $0 == .updates) }) { t in
                SettingsPage(tab: t, scrolls: true)
                    .tabItem { Label(t.title, systemImage: t.symbol) }
                    .tag(t)
            }
        }
        .frame(width: 560, height: Self.height)
    }
}

/// One tab's contents (also rendered on its own for screenshots).
struct SettingsPage: View {
    @EnvironmentObject var model: AppModel
    let tab: SettingsTab
    /// Otherwise it's as tall as everything on it.
    var scrolls = false

    var body: some View {
        Form {
            switch tab {
            case .general: general
            case .photos: photos
            case .phone: LinkSettings(link: model.link, storage: model.link.storage)
            case .clipboard: ClipSettings(sync: model.clip)
            case .calendar: CalendarSettings(sync: model.link.calendars, link: model.link)
            case .menu: PhoneMenuSettings(menu: model.phoneMenu)
            case .sleep: sleep
            case .updates: updates
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(!scrolls)
        .fixedSize(horizontal: false, vertical: !scrolls)
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        if !AppDefaults.embedded {
            Section {
                Toggle("Open DroidDrop at login", isOn: $model.launchAtLogin)
            }
        }
        Section {
            LabeledContent("Inbox folder") {
                HStack(spacing: 8) {
                    Text((model.inboxURL.path as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Change…") { model.chooseInbox() }
                }
            }
            LabeledContent("In the inbox now") {
                Text("\(formatCount(model.onMacCount)) files · \(formatBytes(model.onMacBytes))")
                    .foregroundStyle(.secondary)
            }
        } footer: {
            FooterText("Photos from your phones land here first, before they're added to Photos.")
        }
        Section("Phones") {
            if model.devices.isEmpty {
                Text("No phones paired yet").foregroundStyle(.secondary)
            }
            ForEach(model.devices) { device in
                LabeledContent {
                    Button("Unpair") { model.removeDevice(device) }
                } label: {
                    Text(device.name)
                    Text(device.lastSeen.map { "Last seen \(relativeTime($0))" } ?? "Paired")
                }
            }
            LabeledContent("Pairing code") {
                Text(model.pairingCode.count == 6 ? "\(model.pairingCode.prefix(3)) \(model.pairingCode.suffix(3))" : model.pairingCode)
                    .font(.body.monospacedDigit()).textSelection(.enabled)
            }
        }
    }

    // MARK: Photos

    @ViewBuilder private var photos: some View {
        Section {
            Toggle("Add received photos to Photos", isOn: $model.importToPhotos)
            Picker("Album", selection: $model.albumName) {
                Text("None (library only)").tag("")
                Divider()
                ForEach(albumChoices, id: \.self) { Text($0).tag($0) }
            }
            .disabled(!model.importToPhotos)
            HStack {
                Spacer()
                if !model.albumsLoaded {
                    Button("Load Albums from Photos") { Task { await model.loadAlbums(ask: true) } }
                }
                Button("New Album…") { model.createAlbum() }
            }
            .disabled(!model.importToPhotos)
        } footer: {
            FooterText(model.albumName.isEmpty
                 ? "New photos go into your library only."
                 : "New photos go into your library and the album “\(model.albumName)”.")
        }

        Section {
            Picker("After adding to Photos", selection: $model.cleanup) {
                ForEach(CleanupMode.allCases) { Text($0.label).tag($0) }
            }
            .disabled(!model.importToPhotos)
            if model.cleanup != .keep && model.counts.removable > 0 {
                HStack {
                    Text("\(formatCount(model.counts.removable)) inbox files are already in Photos")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(model.cleanup == .trash ? "Move to Trash" : "Delete") { model.cleanUpNow() }
                }
            }
        } footer: {
            FooterText(model.cleanup.explanation)
        }

        Section {
            Label {
                Text("Photos uploads to iCloud when **iCloud Photos** is on (Photos › Settings › iCloud). Choose **Optimize Mac Storage** there so full-size originals don't stay on this Mac.")
            } icon: {
                Image(systemName: "icloud").foregroundStyle(.blue)
            }
            .font(.callout)
        }
    }

    private var albumChoices: [String] {
        var names = model.albums
        if !model.albumName.isEmpty && !names.contains(model.albumName) { names.insert(model.albumName, at: 0) }
        return names
    }

    // MARK: Sleep

    @ViewBuilder private var sleep: some View {
        Section {
            Toggle(isOn: $model.sleepSyncEnabled) {
                Text("Receive while asleep or lid closed")
                Text("The Mac wakes briefly on a timetable so your phone can send photos.")
            }
        }
        Section {
            Picker("Wake every", selection: $model.sleepIntervalMinutes) {
                Text("15 minutes").tag(15)
                Text("30 minutes").tag(30)
                Text("Hour").tag(60)
                Text("2 hours").tag(120)
                Text("4 hours").tag(240)
            }
            Picker("Stay awake at most", selection: $model.sleepWindowSeconds) {
                Text("2 minutes").tag(120)
                Text("4 minutes").tag(240)
                Text("8 minutes").tag(480)
            }
            Picker("Only when", selection: $model.sleepChargingRule) {
                ForEach(ChargingRule.allCases) { Text($0.label).tag($0) }
            }
            if model.sleepChargingRule == .custom {
                customRules
            }
            Toggle(isOn: $model.sleepSkipWhenAway) {
                Text("Skip the night if the phone isn't home")
                Text("After one missed wake-up, stay asleep until you use the Mac.")
            }
        } footer: {
            FooterText("Each wake-up looks for your phone (3 tries), then sleeps again as soon as it's done, usually within a minute. \(model.sleepChargingRule == .custom ? "" : "No wake-ups below 20% battery unless charging. ")Roughly \(batteryEstimate) battery per night.")
        }
        .disabled(!model.sleepSyncEnabled)

        if let message = model.sleepMessage {
            Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
        if model.helperInstalled && !model.sleepSyncEnabled {
            Section {
                HStack {
                    Text("The sleep helper is still installed.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove Helper…") { model.removeSleepHelper() }
                }
            }
        }
    }

    @ViewBuilder private var customRules: some View {
        deviceRule("Mac", symbol: "laptopcomputer", charging: $model.customMacCharging,
                   minOn: $model.customMacMinOn, min: $model.customMacMin)
        deviceRule("Phone", symbol: "iphone", charging: $model.customPhoneCharging,
                   minOn: $model.customPhoneMinOn, min: $model.customPhoneMin)
    }

    private func deviceRule(_ name: String, symbol: String, charging: Binding<Bool>,
                            minOn: Binding<Bool>, min: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(name, systemImage: symbol).font(.headline)
            Toggle("\(name) must be charging", isOn: charging)
            HStack {
                Toggle("Minimum battery", isOn: minOn)
                Spacer()
                Picker("", selection: min) {
                    ForEach(Array(stride(from: 10, through: 90, by: 10)), id: \.self) { Text("\($0)%").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!minOn.wrappedValue || charging.wrappedValue)
            }
            Text(charging.wrappedValue
                 ? "Only syncs while the \(name == "Mac" ? "Mac" : "phone") is on the charger."
                 : minOn.wrappedValue
                    ? "Skips the wake-up when the \(name == "Mac" ? "Mac" : "phone") is below \(min.wrappedValue)% (ignored while charging)."
                    : "Syncs whatever the \(name == "Mac" ? "Mac" : "phone")'s battery level.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var batteryEstimate: String {
        switch model.sleepIntervalMinutes {
        case ..<30: return "4–8%"
        case ..<60: return "2–4%"
        case ..<120: return "1–2%"
        default: return "under 1%"
        }
    }

    // MARK: Updates

    @ViewBuilder private var updates: some View {
        Section {
            LabeledContent("Installed version", value: Updater.currentVersion)
            LabeledContent("Status") {
                switch model.update {
                case .idle: Text("Not checked yet").foregroundStyle(.secondary)
                case .checking: ProgressView().controlSize(.small)
                case .upToDate: Label("Up to date", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case let .available(build): Text("Version 1.0.\(build) is available")
                case let .working(message): Text(message).foregroundStyle(.secondary)
                case let .failed(message): Text(message).foregroundStyle(.red).lineLimit(2)
                }
            }
            HStack {
                Spacer()
                Button("Check Now") { Task { await model.checkForUpdates() } }.disabled(model.isUpdating)
                Button("Update") { Task { await model.updateNow() } }
                    .buttonStyle(.borderedProminent).disabled(model.isUpdating)
            }
        } footer: {
            FooterText("Update installs the newest version and restarts DroidDrop. Updates come from github.com/Tcord360/DroidDrop. Your settings, paired phones and photos are kept; a backup is made first.")
        }
    }
}

/// Explanation under a settings section: small, grey, left-aligned.
struct FooterText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
