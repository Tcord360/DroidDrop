import AppKit
import SwiftUI

/// An alarm that rings on the phone right now.
struct RingingAlarm: Identifiable, Equatable {
    let id: String      // the phone's name for it
    let phoneID: String
    let phoneName: String
    let title: String
    let time: Date
    /// The phone's clock didn't do what was asked.
    var stuck = false
    /// Its phone has to allow DroidDrop to press the clock's buttons first.
    var needsAccess = false

    init?(_ m: LinkMessage, from phone: LinkedPhone) {
        guard let id = m.header["id"] as? String, !id.isEmpty else { return nil }
        self.init(id: id, phoneID: phone.id, phoneName: phone.name, title: m.header["title"] as? String ?? "",
                  time: (m.header["time"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date())
    }

    init(id: String, phoneID: String, phoneName: String, title: String, time: Date) {
        self.id = id
        self.phoneID = phoneID
        self.phoneName = phoneName
        self.title = title.isEmpty ? "Alarm" : String(title.prefix(200))
        self.time = time
    }

    var text: String {
        needsAccess ? "Stop it on \(phoneName). To do that from here next time, tap the question DroidDrop shows there."
              : stuck ? "The phone's clock didn't react. Stop it on \(phoneName)."
              : "\(time.formatted(date: .omitted, time: .shortened)) · Ringing on \(phoneName)"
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
            if isOn { onTurnedOn?() }
            for a in ringing { isOn ? show?(a) : hide?(a) }
        }
    }
    /// How long to snooze; 0 leaves it to the phone's clock.
    @Published var minutes: Int { didSet { if !isPreview { AppDefaults.store.set(minutes, forKey: "phoneAlarmSnooze") } } }
    static let choices = [0, 5, 10, 15, 20, 30]
    /// What the phone said about its clock when that last didn't react.
    @Published private(set) var trouble: String?

    var send: ((_ message: [String: Any], _ phoneID: String) -> Void)?
    var show: ((RingingAlarm) -> Void)?
    var hide: ((RingingAlarm) -> Void)?
    var onTurnedOn: (() -> Void)?
    private let isPreview: Bool

    init(preview: Bool) {
        isPreview = preview
        AppDefaults.store.register(defaults: ["phoneAlarms": true])
        isOn = AppDefaults.store.bool(forKey: "phoneAlarms")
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
            if isOn { show?(alarm) }
        case "alarm-gone": remove { $0.phoneID == phone.id && $0.id == m.header["id"] as? String }
        case "alarm-stuck":
            guard let i = ringing.firstIndex(where: { $0.phoneID == phone.id && $0.id == m.header["id"] as? String }) else { return }
            ringing[i].stuck = true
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
        gone.forEach { hide?($0) }
    }

    func dismiss(_ id: String, on phoneID: String) { send?(["t": "alarm-dismiss", "id": id], phoneID) }
    func snooze(_ id: String, on phoneID: String) { send?(["t": "alarm-snooze", "id": id, "minutes": minutes], phoneID) }

    func loadPreviewData() {
        ringing = [RingingAlarm(id: "a", phoneID: "p", phoneName: "Samsung SM-S721B", title: "Wake up",
                                time: Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date())!)]
    }

    // MARK: The icon

    /// A ringing clock, for the notification's app. Square: NoteAppMaker rounds it.
    static func icon(_ size: Int = 512) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let all = NSRect(x: 0, y: 0, width: size, height: size), s = CGFloat(size)
        NSGradient(starting: NSColor(srgbRed: 1, green: 0.42, blue: 0.1, alpha: 1), ending: NSColor(srgbRed: 1, green: 0.68, blue: 0.16, alpha: 1))?
            .draw(in: all, angle: 90)
        let look = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .semibold).applying(.init(paletteColors: [.white]))
        let names = ["alarm.waves.left.and.right.fill", "alarm.fill"] // the first one from macOS 13 on
        guard let clock = names.lazy.compactMap({ NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(look) }).first
        else { return nil }
        let scale = min(s * 0.8 / clock.size.width, s * 0.62 / clock.size.height)
        let w = clock.size.width * scale, h = clock.size.height * scale
        clock.draw(in: NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
        return rep.representation(using: .png, properties: [:])
    }
}

/// An alarm that rings, in the menu.
struct AlarmRow: View {
    @ObservedObject var alarms: PhoneAlarms
    let alarm: RingingAlarm

    var body: some View {
        CardRow(symbol: "alarm.fill", tint: .orange, title: alarm.title, subtitle: alarm.text) {
            HStack(spacing: 6) {
                Button("Snooze") { alarms.snooze(alarm.id, on: alarm.phoneID) }
                Button("Dismiss") { alarms.dismiss(alarm.id, on: alarm.phoneID) }
            }
            .glassButton()
            .controlSize(.small)
        }
    }
}

struct AlarmSettings: View {
    @ObservedObject var alarms: PhoneAlarms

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
                ? "macOS asks once whether “Alarm” may send notifications. An alarm comes back every few seconds until you choose or close it. To keep it on screen instead, set Alarm's style to Persistent or Alerts in System Settings › Notifications."
                : "DroidDrop on the phone rings again after \(alarms.minutes) minutes, with the phone's standard alarm sound. The phone's clock then shows the alarm as dismissed.")
        }
    }
}
