import AppKit
import SwiftUI

/// How the time of an alarm is written here.
enum AlarmTime: String, CaseIterable {
    case system, twelve, twentyFour

    func text(_ time: Date) -> String {
        if self == .system { return time.formatted(date: .omitted, time: .shortened) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX") // otherwise the Mac's own choice wins from the format
        f.dateFormat = self == .twelve ? "h:mm a" : "HH:mm"
        return f.string(from: time)
    }
}

/// An alarm that rings on the phone right now.
struct RingingAlarm: Identifiable, Equatable {
    let id: String      // the phone's name for it
    let phoneID: String
    let phoneName: String
    let title: String
    let time: Date
    /// The clock app on the phone. Unknown for an older DroidDrop there.
    var package: String?
    var app: String?
    /// The phone's clock didn't do what was asked.
    var stuck = false
    /// Its phone has to allow DroidDrop to press the clock's buttons first.
    var needsAccess = false
    /// What was chosen here, until the phone says how that went.
    var asked: String?
    var key: String { "\(phoneID).\(id)" }

    init?(_ m: LinkMessage, from phone: LinkedPhone) {
        guard let id = m.header["id"] as? String, !id.isEmpty else { return nil }
        self.init(id: id, phoneID: phone.id, phoneName: phone.name, title: m.header["title"] as? String ?? "",
                  time: (m.header["time"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date())
        package = m.header["pkg"] as? String
        app = m.header["app"] as? String
    }

    init(id: String, phoneID: String, phoneName: String, title: String, time: Date) {
        self.id = id
        self.phoneID = phoneID
        self.phoneName = phoneName
        self.title = title.isEmpty ? "Alarm" : String(title.prefix(200))
        self.time = time
    }

    /// Samsung's clock rings for a timer in the same way, and calls it that.
    var isTimer: Bool { title.localizedCaseInsensitiveContains("timer") }

    func text(_ clock: AlarmTime) -> String {
        if let asked { return asked }
        return needsAccess ? "Stop it on \(phoneName). To do that from here next time, tap the question DroidDrop shows there."
              : stuck ? "The phone's clock didn't react. Stop it on \(phoneName)."
              : "\(clock.text(time)) · Ringing on \(phoneName)"
    }
}

/// Alarms that ring on phones: shows them here, and passes on Dismiss and Snooze. The phone does the ringing, so
/// when this Mac is away or something goes wrong, the alarm just keeps ringing there.
@MainActor
final class PhoneAlarms: ObservableObject {
    @Published private(set) var ringing: [RingingAlarm] = []
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "phoneAlarms")
            for a in ringing { isOn ? show?(a) : hide?(a.key) }
        }
    }
    /// How long to snooze; 0 leaves it to the phone's clock.
    @Published var minutes: Int { didSet { if !isPreview { AppDefaults.store.set(minutes, forKey: "phoneAlarmSnooze") } } }
    static let choices = [0, 5, 10, 15, 20, 30]
    /// For how many seconds an alarm stays on screen; 0 is until it stops.
    @Published var stay: Int { didSet { if !isPreview { AppDefaults.store.set(stay, forKey: "phoneAlarmStay") } } }
    static let stays = [5, 10, 15, 20, 30, 45, 60, 120, 300, 0]
    @Published var glass: GlassKind { didSet { if !isPreview { AppDefaults.store.set(glass.rawValue, forKey: "phoneAlarmGlass") } } }
    @Published var clock: AlarmTime { didSet { if !isPreview { AppDefaults.store.set(clock.rawValue, forKey: "phoneAlarmTime") } } }
    /// What the phone said about its clock when that last didn't react.
    @Published private(set) var trouble: String?

    var send: ((_ message: [String: Any], _ phoneID: String) -> Void)?
    var show: ((RingingAlarm) -> Void)?
    /// Something about it changed; not a reason to show it again.
    var change: ((RingingAlarm) -> Void)?
    var hide: ((_ key: String) -> Void)?
    /// It left the screen without an answer: for macOS's own Notification Center.
    var missed: ((RingingAlarm) -> Void)?
    /// One that was missed was answered after all.
    var found: ((RingingAlarm) -> Void)?
    /// Missed alarms, and when. The phone may say the same a moment later.
    private var missing: [(alarm: RingingAlarm, at: Date)] = []
    let signals: AlarmSignals
    private let isPreview: Bool
    private let folder: URL
    private var icons: [String: NSImage] = [:]
    private var asked: Set<String> = []

    init(preview: Bool, folder: URL) {
        isPreview = preview
        self.folder = folder
        signals = AlarmSignals(preview: preview)
        AppDefaults.store.register(defaults: ["phoneAlarms": true, "phoneAlarmStay": 30])
        let staying = AppDefaults.store.integer(forKey: "phoneAlarmStay")
        stay = Self.stays.contains(staying) ? staying : 30
        isOn = AppDefaults.store.bool(forKey: "phoneAlarms")
        glass = AppDefaults.store.string(forKey: "phoneAlarmGlass").flatMap(GlassKind.init) ?? .regular
        clock = AppDefaults.store.string(forKey: "phoneAlarmTime").flatMap(AlarmTime.init) ?? .system
        let saved = AppDefaults.store.integer(forKey: "phoneAlarmSnooze")
        minutes = Self.choices.contains(saved) ? saved : 0
        if !preview { trouble = AppDefaults.store.string(forKey: "phoneAlarmTrouble") }
    }

    /// What the menu shows.
    var shown: [RingingAlarm] { isOn ? ringing : [] }

    func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        switch m.type {
        case "alarm":
            guard let alarm = RingingAlarm(m, from: phone), !ringing.contains(where: { $0.id == alarm.id && $0.phoneID == phone.id }) else { return }
            ringing.append(alarm)
            needIcon(alarm)
            if isOn { show?(alarm) }
        case "alarm-gone": remove { $0.phoneID == phone.id && $0.id == m.header["id"] as? String }
        case "alarm-stuck":
            guard let i = ringing.firstIndex(where: { $0.phoneID == phone.id && $0.id == m.header["id"] as? String }) else { return }
            ringing[i].stuck = true
            ringing[i].asked = nil
            ringing[i].needsAccess = m.header["access"] as? Bool == true
            trouble = ringing[i].needsAccess ? nil : m.header["details"] as? String
            AppDefaults.store.set(trouble, forKey: "phoneAlarmTrouble")
            if isOn { show?(ringing[i]) }
        default: break
        }
    }

    /// Without a connection there's no telling whether it still rings. A phone that comes back says so again.
    func onlineChanged(_ ids: Set<String>) { remove { !ids.contains($0.phoneID) } }

    private func remove(_ which: (RingingAlarm) -> Bool) {
        let gone = ringing.filter(which)
        guard !gone.isEmpty else { return }
        ringing.removeAll(where: which)
        gone.forEach { hide?($0.key) }
    }

    /// The person swiped it away, or it was on the screen for as long as they chose. The phone keeps ringing.
    func left(_ key: String) {
        guard let alarm = ringing.first(where: { $0.key == key }), alarm.asked == nil else { return }
        missing.removeAll { $0.alarm.key == key }
        missing.append((alarm, Date()))
        missed?(alarm)
    }

    /// Whether the phone's notification says that an alarm was missed that's already in Notification Center.
    func isKnownMissed(_ note: PhoneNote) -> Bool {
        missing.removeAll { $0.at.timeIntervalSinceNow < -3600 }
        return missing.contains { $0.alarm.package == note.package && "\(note.title) \(note.text)".localizedCaseInsensitiveContains($0.alarm.title) }
    }

    /// A click on the notification about a missed one: when it still rings, it can still be stopped here.
    func again(_ key: String) {
        if isOn, let alarm = ringing.first(where: { $0.key == key }) { show?(alarm) }
    }

    func dismiss(_ id: String, on phoneID: String) { ask(id, phoneID, "Dismissing…", ["t": "alarm-dismiss", "id": id]) }
    func snooze(_ id: String, on phoneID: String) { ask(id, phoneID, "Snoozing…", ["t": "alarm-snooze", "id": id, "minutes": minutes]) }

    private func ask(_ id: String, _ phoneID: String, _ what: String, _ message: [String: Any]) {
        send?(message, phoneID)
        guard let i = ringing.firstIndex(where: { $0.id == id && $0.phoneID == phoneID }) else { return }
        ringing[i].asked = what
        if missing.contains(where: { $0.alarm.key == ringing[i].key }) { found?(ringing[i]) }
        if isOn { change?(ringing[i]) }
        // The phone says whether it worked. An older one may not.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, let i = self.ringing.firstIndex(where: { $0.id == id && $0.phoneID == phoneID }), self.ringing[i].asked == what else { return }
            self.ringing[i].asked = nil
            if self.isOn { self.change?(self.ringing[i]) }
        }
    }

    func loadPreviewData() {
        ringing = [RingingAlarm(id: "a", phoneID: "p", phoneName: "Samsung SM-S721B", title: "Wake up",
                                time: Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date())!)]
    }

    // MARK: The icon

    /// The clock app's own icon, as on the phone.
    func icon(for alarm: RingingAlarm) -> NSImage? { alarm.package.flatMap { icons[$0] } }

    func iconData(for alarm: RingingAlarm) -> Data { alarm.package.flatMap(file).flatMap { try? Data(contentsOf: $0) } ?? Data() }

    private func file(_ package: String) -> URL? {
        guard package.range(of: #"^[A-Za-z0-9_.]+$"#, options: .regularExpression) != nil else { return nil }
        return folder.appendingPathComponent("clock-\(package).png")
    }

    /// The phone sent an app's icon. Only one that was asked for here is for alarms.
    func iconCame(_ package: String, _ png: Data) {
        guard asked.contains(package), let image = NSImage(data: png) else { return }
        icons[package] = image
        if let file = file(package) { try? png.write(to: file) }
        ringing.filter { $0.package == package }.forEach { if isOn { change?($0) } }
    }

    private func needIcon(_ alarm: RingingAlarm) {
        guard let package = alarm.package else { return }
        if icons[package] == nil, let file = file(package) { icons[package] = NSImage(contentsOf: file) }
        // Once per start, because an update can change it.
        if asked.insert(package).inserted { send?(["t": "icon-ask", "pkg": package], alarm.phoneID) }
    }
}

/// An alarm that rings, in the menu.
struct AlarmRow: View {
    @ObservedObject var alarms: PhoneAlarms
    let alarm: RingingAlarm

    var body: some View {
        CardRow(symbol: "alarm.fill", tint: .orange, title: alarm.title, subtitle: alarm.text(alarms.clock)) {
            HStack(spacing: 6) {
                Button("Snooze") { alarms.snooze(alarm.id, on: alarm.phoneID) }
                Button("Dismiss") { alarms.dismiss(alarm.id, on: alarm.phoneID) }
            }
            .glassButton()
            .controlSize(.small)
            .disabled(alarm.asked != nil)
        }
    }
}

struct AlarmSettings: View {
    @ObservedObject var alarms: PhoneAlarms
    private var stay: String {
        switch alarms.stay {
        case 0: return "Until it stops"
        case ..<60: return "\(alarms.stay) seconds"
        case 60: return "1 minute"
        default: return "\(alarms.stay / 60) minutes"
        }
    }

    var body: some View {
        Section {
            Toggle(isOn: $alarms.isOn) {
                Text("Show alarms that ring on the phone")
                Text("Dismiss or snooze one here and it stops on the phone too, and the other way around.")
            }
            Picker("Snooze for", selection: $alarms.minutes) {
                ForEach(PhoneAlarms.choices, id: \.self) { Text($0 == 0 ? "What the phone's clock is set to" : "\($0) minutes").tag($0) }
            }
            .disabled(!alarms.isOn)
            LabeledContent {
                HStack {
                    Slider(value: Binding(get: { Double(PhoneAlarms.stays.firstIndex(of: alarms.stay) ?? 4) },
                                          set: { alarms.stay = PhoneAlarms.stays[Int($0.rounded())] }),
                           in: 0...Double(PhoneAlarms.stays.count - 1), step: 1)
                        .frame(width: 150)
                        .accessibilityLabel("Stays on screen for")
                        .accessibilityValue(stay)
                    Text(stay).monospacedDigit().frame(width: 88, alignment: .trailing)
                }
            } label: { Text("Stays on screen for") }
            .disabled(!alarms.isOn)
            Picker("Time", selection: $alarms.clock) {
                Text("Like this Mac").tag(AlarmTime.system)
                Text("12-hour (AM/PM)").tag(AlarmTime.twelve)
                Text("24-hour").tag(AlarmTime.twentyFour)
            }
            .disabled(!alarms.isOn)
            if LiquidGlass.isAvailable {
                Picker("Glass", selection: $alarms.glass) {
                    Text("Like notifications").tag(GlassKind.regular)
                    Text("Clear").tag(GlassKind.clear)
                }
                .disabled(!alarms.isOn)
            }
            if let trouble = alarms.trouble {
                LabeledContent("The phone's clock didn't react last time") {
                    Button("Copy Details") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(trouble, forType: .string)
                    }
                }
            }
        } footer: {
            FooterText(alarms.minutes == 0
                ? "Swipe an alarm to the right to put it away; the phone keeps ringing. It then goes to Notification Center as missed."
                : "DroidDrop on the phone rings again after \(alarms.minutes) minutes, with the phone's standard alarm sound. The phone's clock then shows the alarm as dismissed.")
        }
    }
}
