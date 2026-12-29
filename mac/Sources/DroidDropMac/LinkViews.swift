import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The menu's section for connected phones: battery, ringing and sending files.
struct LinkSection: View {
    @ObservedObject var link: LinkModel
    @ObservedObject var storage: PhoneStorage
    @ObservedObject var alarms: PhoneAlarms
    @ObservedObject var cable: Cable

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Connected phone")
            Card {
                ForEach(alarms.shown) { alarm in
                    AlarmRow(alarms: alarms, alarm: alarm)
                    Divider().padding(.leading, 46)
                }
                if link.phones.isEmpty {
                    CardRow(symbol: "bell.badge", tint: .secondary, title: "Get your phone's notifications",
                            subtitle: "Tap Connect in DroidDrop on the phone")
                        .help("Also sends files both ways and rings your phone when you can't find it")
                }
                ForEach(Array(link.phones.enumerated()), id: \.element.id) { index, phone in
                    if index > 0 { Divider().padding(.leading, 46) }
                    row(phone)
                    MediaRow(media: link.phoneMedia, phoneID: phone.id)
                    if link.mayHaveDex(phone) {
                        Divider().padding(.leading, 46)
                        CardRow(symbol: "display", tint: .accentColor, title: "Samsung DeX", subtitle: "On this Mac's screen") {
                            Button("Start") { link.dexScreen.start(phone) }.glassButton().controlSize(.small)
                                .accessibilityLabel("Start DeX from \(phone.name)")
                                .disabled(!link.canStartDex(phone))
                        }
                    }
                    ForEach(link.activeTransfers(phone.id).prefix(3)) { transferRow($0) }
                }
                if let phone = cable.waitingFor {
                    Divider().padding(.leading, 46)
                    CardRow(symbol: "cable.connector", tint: .orange, title: "Look at your phone",
                            subtitle: "Unlock \(phone.name) and let DroidDrop use the cable")
                } else if let phone = cable.offered {
                    Divider().padding(.leading, 46)
                    CardRow(symbol: "cable.connector", tint: .secondary, title: "\(phone.name) is plugged in",
                            subtitle: "Use the cable instead of Wi-Fi") {
                        Button("Connect") { cable.connect() }.glassButton().controlSize(.small)
                    }
                }
                if link.notificationsDenied && link.wantsNotifications && !link.phones.isEmpty {
                    Divider().padding(.leading, 46)
                    CardRow(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Notifications are off",
                            subtitle: "Allow them in System Settings") {
                        Button("Open…") { link.openNotificationSettings() }.glassButton().controlSize(.small)
                    }
                }
            }
        }
    }

    private func row(_ phone: LinkedPhone) -> some View {
        let online = link.online.contains(phone.id)
        let ringing = link.ringing.contains(phone.id)
        let fast = link.isFast(phone)
        return CardRow(symbol: batterySymbol(phone), tint: online ? .green : .secondary, title: phone.name, subtitle: subtitle(phone)) {
            HStack(spacing: 6) {
                Button { link.toggleRinging(phone) } label: {
                    Image(systemName: ringing ? "bell.slash.fill" : "bell.and.waves.left.and.right").frame(width: 18, height: 16)
                }
                .disabled(!online)
                .help(ringing ? "Stop ringing" : "Ring \(phone.name)")
                .accessibilityLabel(ringing ? "Stop ringing" : "Ring phone")
                Menu {
                    Button("Show Phone Screen", systemImage: "rectangle.on.rectangle") { link.phoneScreen.start(phone, mirroring: false) }.disabled(!fast)
                    Button("Mirror in Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { link.phoneScreen.start(phone, mirroring: true) }.disabled(!fast)
                    if link.mayHaveDex(phone) { Button("DeX on This Mac", systemImage: "display") { link.dexScreen.start(phone) }.disabled(!link.canStartDex(phone)) }
                    Button("Control Phone", systemImage: "cursorarrow.rays") { link.phoneControl.start(phone) }
                } label: {
                    Image(systemName: "cursorarrow.rays").frame(width: 18, height: 16)
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!online)
                .help("See \(phone.name)'s screen, or control it with this Mac's trackpad and keyboard")
                .accessibilityLabel("Control phone")
                Button { link.phoneScreen.start(phone, mirroring: true) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 18, height: 16)
                }
                .disabled(!fast)
                .help("Mirror \(phone.name)'s screen on this whole screen")
                .accessibilityLabel("Mirror phone screen")
                Button { storage.open(phone) } label: {
                    Image(systemName: storage.isOpen(phone.id) ? "externaldrive.fill" : "externaldrive").frame(width: 18, height: 16)
                }
                .disabled(!fast || storage.states[phone.id] == .opening)
                .help(online && !fast ? "Its storage is too much for Bluetooth. It works with Wi-Fi, a hotspot or a cable." : "Show \(phone.name)'s files in Finder")
                .accessibilityLabel("Open phone storage")
                Button { link.showSendWindow(for: phone) } label: {
                    Image(systemName: "paperplane").frame(width: 18, height: 16)
                }
                .help("Send files to \(phone.name)")
                .accessibilityLabel("Send files")
            }
            .glassButton()
            .controlSize(.small)
        }
    }

    private func subtitle(_ phone: LinkedPhone) -> String {
        guard link.online.contains(phone.id) else { return "Not connected right now" }
        if link.ringing.contains(phone.id) { return "Ringing…" }
        let wired = cable.serials[phone.id] != nil
        let near = link.near.contains(phone.id)
        guard let b = link.battery[phone.id] else { return wired ? "Connected by cable" : near ? "Connected by Bluetooth" : "Connected" }
        if storage.states[phone.id] == .opening { return "Opening its storage…" }
        return "\(b.percent)%\(b.charging ? " · charging" : "")\(wired ? " · by cable" : near ? " · by Bluetooth" : "")"
    }

    private func batterySymbol(_ phone: LinkedPhone) -> String {
        guard link.online.contains(phone.id), let b = link.battery[phone.id] else { return "iphone" }
        if b.charging { return "battery.100.bolt" }
        switch b.percent {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    private func transferRow(_ t: LinkTransfer) -> some View {
        HStack(spacing: 8) {
            Image(systemName: t.toPhone ? "arrow.up" : "arrow.down").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(t.name).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if link.waitsForWifi(t) {
                Text("Waits for Wi-Fi").font(.system(size: 11)).foregroundStyle(.secondary)
                Button("Send Anyway") { link.sendAnyway(t) }.glassButton().controlSize(.mini)
                    .help("Takes \(Bluetooth.time(for: t.size)) by Bluetooth")
            } else if t.state == .waiting {
                Text("Waiting").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                ProgressView(value: t.size > 0 ? min(1, Double(t.moved) / Double(t.size)) : 0).frame(width: 70)
            }
        }
        .padding(.leading, 46).padding(.trailing, 12).padding(.bottom, 8)
    }
}

/// The settings tab for connected phones.
struct LinkSettings: View {
    @ObservedObject var link: LinkModel
    @ObservedObject var storage: PhoneStorage
    @State private var choosing: LinkedPhone?
    @State private var connectingGmail: GmailToConnect?
    @State private var allowingScreen: LinkedPhone?

    var body: some View {
        Section {
            Toggle(isOn: $link.showNotifications) {
                Text("Show the phone's notifications")
                Text("Closing one here also clears it on the phone. Messages have a Reply button.")
            }
            Toggle(isOn: $link.notifiesOnConnect) {
                Text("Notify when the phone connects")
                Text("Also in the phone's menu bar icon.")
            }
            Picker(selection: $link.phoneLowAlert) {
                Text("Never").tag(0)
                ForEach([5, 10, 15, 20, 25, 30, 40, 50], id: \.self) { Text("\($0)% or less").tag($0) }
            } label: {
                Text("Notify when the phone's battery is low")
                Text("For this Mac's battery, choose on the phone.")
            }
            Picker("Notify when the phone has charged to", selection: $link.phoneHighAlert) {
                Text("Never").tag(0)
                ForEach([50, 60, 70, 75, 80, 85, 90, 95], id: \.self) { Text("\($0)%").tag($0) }
                Text("Full").tag(100)
            }
            if link.notificationsDenied && link.wantsNotifications {
                HStack {
                    Label("macOS doesn't allow them yet", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    Button("Open System Settings…") { link.openNotificationSettings() }
                }
            }
            Picker("Clicking one opens", selection: $link.noteOpening) {
                ForEach(NoteOpening.allCases) { Text($0.label).tag($0) }
            }
            .disabled(!link.showNotifications)
            Picker("For Gmail, open", selection: $link.gmailOpening) {
                ForEach(GmailOpening.allCases) { Text($0.label).tag($0) }
            }
            .disabled(!link.showNotifications || link.noteOpening == .phone)
            .onChange(of: link.gmailOpening) { if $0 == .mail && link.gmailAccounts.isEmpty { connectingGmail = GmailToConnect() } }
            .sheet(item: $connectingGmail) { ConnectGmailView(link: link, email: $0.email) }
            if link.gmailOpening == .mail && link.noteOpening != .phone {
                ForEach(link.gmailAccounts, id: \.self) { email in
                    LabeledContent {
                        Button("Disconnect") { link.disconnectGmail(email) }
                    } label: {
                        Text(email)
                        Text(link.gmailTrouble[email]?.explanation ?? "Connected")
                    }
                }
                ForEach(link.otherGmail, id: \.self) { email in
                    LabeledContent {
                        Button("Connect…") { connectingGmail = GmailToConnect(email: email) }
                    } label: {
                        Text(email)
                        Text("Not connected. Your phone also shows emails from this address, and a click on those searches.")
                    }
                }
                LabeledContent(link.gmailAccounts.isEmpty ? "Until you connect Gmail, a click searches" : "Another address, or a new password") {
                    Button("Connect Gmail…") { connectingGmail = GmailToConnect() }
                }
            }
            Toggle(isOn: $link.ownIcons) {
                Text("Show the phone app's own name and icon")
                Text("Also on the lock screen. macOS asks once for each app whether it may send notifications. Until you allow that, they keep this app's name and icon.")
            }
            .disabled(!link.showNotifications)
            Toggle(isOn: $link.hidesTwins) {
                Text("Hide what this Mac already shows")
                Text("When the same notification also comes in on this Mac, the phone's copy stays away. Some can come up to 3 seconds later. For this, DroidDrop reads the notifications on this Mac's screen; it doesn't keep or send them.")
            }
            .disabled(!link.showNotifications)
            if link.hidesTwins && !link.canSeeTwins {
                VStack(alignment: .leading, spacing: 6) {
                    Label("macOS doesn't allow this yet", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    ForEach(Array(MacControl.steps.enumerated()), id: \.offset) { n, step in Text("\(n + 1). \(step)") }
                    Button("Open System Settings…") { MacControl.openSettings() }
                }
            }
            // One list: SwiftUI mixes up two in one section that have the same phones.
            ForEach(link.phones) { phone in
                if link.apps[phone.id] != nil {
                    LabeledContent {
                        Button("Choose Apps…") { link.refreshApps(of: phone); choosing = phone }
                            .disabled(!link.online.contains(phone.id))
                            .sheet(item: Binding(get: { choosing?.id == phone.id ? choosing : nil }, set: { choosing = $0 })) {
                                NoteAppsView(link: link, phone: $0)
                            }
                    } label: {
                        Text(link.phones.count > 1 ? "Notifications from \(phone.name)" : "Notifications from")
                        Text(PhoneApp.summary(link.apps[phone.id] ?? []))
                    }
                }
                LabeledContent {
                    Button("Stop Asking…") { allowingScreen = phone }
                        .sheet(item: Binding(get: { allowingScreen?.id == phone.id ? allowingScreen : nil }, set: { allowingScreen = $0 })) {
                            ScreenPermissionView(phone: $0, serial: link.cable.serial(of: $0.id))
                        }
                } label: {
                    Text(link.phones.count > 1 ? "The screen of \(phone.name)" : "The phone's screen")
                    Text("Android asks on the phone each time it's shown here, until you turn that off. That takes a cable and USB debugging, once.")
                }
            }
            ForEach(link.mutedApps) { app in
                LabeledContent("\(app.name) is muted") { Button("Unmute") { link.unmute(app) } }
            }
        } footer: {
            FooterText(link.noteOpening.explanation)
        }
        MacNotesSettings(notes: link.macNotes)
        AlarmSettings(alarms: link.alarms)
        CableSettings(cable: link.cable)
        BluetoothSettings(bluetooth: link.bluetooth)
        AlarmSignalSettings(signals: link.alarms.signals)
        Section {
            Toggle(isOn: $storage.automatic) {
                Text("Open the phone's storage automatically")
                Text("It appears in Finder whenever the phone is connected, and goes away when the phone does.")
            }
        } footer: {
            FooterText("Files go over the cable or your Wi-Fi, encrypted. A file on the phone that you delete in Finder is gone at once, not in the Trash.")
        }
        MediaSettings(mac: link.macMedia, phone: link.phoneMedia)
        FilesSettings(files: link.macFiles)
        ControlSettings(mac: link.macControl, phone: link.phoneControl)
        PointerKeysSettings()
        if link.phones.contains(where: link.mayHaveDex) { DexSettings(link: link, dex: link.dexScreen) }
        Section("Connected phones") {
            if link.phones.isEmpty {
                Text("In DroidDrop on your phone, tap Connect under Phone and Mac.").foregroundStyle(.secondary)
            }
            ForEach(link.phones) { phone in
                LabeledContent {
                    HStack(spacing: 8) {
                        if storage.isOpen(phone.id) { Button("Eject") { storage.eject(phone.id) } }
                        else { Button("Open Storage") { storage.open(phone) }.disabled(!link.isFast(phone)) }
                        Button("Send Files…") { link.showSendWindow(for: phone) }
                        Button("Disconnect") { link.disconnect(phone) }
                    }
                    .fixedSize()
                } label: {
                    Text(phone.name)
                    Text(status(phone))
                }
            }
        }
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    if link.chosenInbox != nil { Button("Use Downloads") { link.setInbox(nil) } }
                    Button("Choose…") { link.chooseInbox() }
                }
                .fixedSize()
            } label: {
                Text("Save files from the phone in \(LinkModel.name(of: link.chosenInbox ?? LinkModel.downloads))")
                if let chosen = link.chosenInbox {
                    Text(link.inbox == chosen ? (chosen.path as NSString).abbreviatingWithTildeInPath : "This folder isn't there now, so files go to Downloads.")
                }
            }
        } footer: {
            FooterText("Share files from any app on the phone and choose DroidDrop. They're sent right away.")
        }
    }
}

/// Which address to connect. Empty when someone types it.
struct GmailToConnect: Identifiable {
    var email = ""
    var id: String { email }
}

/// Asks for an app password, so that a click can open the email itself.
struct ConnectGmailView: View {
    @ObservedObject var link: LinkModel
    @Environment(\.dismiss) private var dismiss
    @State var email = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect Gmail").font(.headline)
            Text("Gmail doesn't tell other apps which email a notification is about. With an app password, this Mac can look it up in your Gmail and open that email.")
            Text("An app password gives access to all your mail. It's kept in this Mac's keychain, goes only to Google, and is only used to find the email you click. You can take it back at Google at any time.")
                .foregroundStyle(.secondary)
            Link("Make an app password at Google…", destination: URL(string: "https://myaccount.google.com/apppasswords")!)
            Text("Google only offers this with 2-Step Verification on, and usually not for work or school accounts.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Gmail address", text: $email).textContentType(.username)
            SecureField("App password (16 letters)", text: $password)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            HStack {
                if checking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect") {
                    checking = true
                    problem = nil
                    Task {
                        problem = await link.connectGmail(email, password: password)
                        checking = false
                        if problem == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(checking || email.isEmpty || password.isEmpty)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textFieldStyle(.roundedBorder)
        .padding(22)
        .frame(width: 400)
    }
}

/// The cable instead of Wi-Fi.
private struct CableSettings: View {
    @ObservedObject var cable: Cable

    var body: some View {
        Section {
            Toggle(isOn: $cable.isOn) {
                Text("Use the cable when the phone is plugged in")
                Text("For photos, files, screens and everything else, instead of Wi-Fi.")
            }
        } footer: {
            FooterText("The first time, the phone asks whether DroidDrop may use the cable. How fast it is depends on the phone's USB port and the cable. Turn this off if another app needs the phone's USB connection.")
        }
    }
}

/// Bluetooth when there's nothing better.
private struct BluetoothSettings: View {
    @ObservedObject var bluetooth: Bluetooth

    var body: some View {
        Section {
            Toggle(isOn: $bluetooth.isOn) {
                Text("Use Bluetooth when there's no other way")
                Text("Without Wi-Fi, a hotspot or a cable: for notifications, copied text, the trackpad and small files.")
            }
            if let problem {
                HStack {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    if bluetooth.state == .denied {
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
                        }
                    }
                }
            }
        } footer: {
            FooterText("Turn it on in the phone's Mac tab too. It's encrypted, but slow, so photos, the phone's storage and screens wait for something faster, and larger files ask first.")
        }
    }

    private var problem: String? {
        switch bluetooth.state {
        case .off, .on, .ask: return nil
        case .denied: return "macOS doesn't allow it yet"
        case .unpowered: return "Bluetooth is off on this Mac"
        case .none: return "This Mac's Bluetooth can't do this"
        case .failed: return "macOS couldn't open the Bluetooth connection. Restart this Mac"
        case .missing: return "Update MacMod's first"
        }
    }
}

/// This Mac's files on the phone.
private struct FilesSettings: View {
    @ObservedObject var files: MacFiles

    var body: some View {
        Section {
            Toggle(isOn: $files.isOn) {
                Text("Let the phone open this Mac's files")
                Text("On the phone, open the Mac tab and tap Your Mac's files. They're also in Android's Files app.")
            }
        } footer: {
            FooterText("Your home folder, iCloud Drive and other disks, without hidden files and the Library folder. What you delete from the phone goes to the Trash.")
        }
    }
}

private struct DexSettings: View {
    @ObservedObject var link: LinkModel
    @ObservedObject var dex: DexScreen

    var body: some View {
        Section {
            ForEach(link.phones.filter(link.mayHaveDex)) { phone in
                LabeledContent {
                    Button("Start DeX") { dex.start(phone) }
                } label: {
                    Text("Samsung DeX on this Mac")
                    Text("Shows \(phone.name)'s DeX in a window or on the whole screen, with this Mac's trackpad and keyboard. If something is needed first, the window says what.")
                }
            }
            Picker(selection: $dex.zoom) {
                ForEach(DexScreen.Zoom.allCases) { Text($0.label).tag($0) }
            } label: {
                Text("Size of things in DeX")
            }
            Toggle(isOn: $dex.wireless) {
                Text("DeX without the cable")
                Text("After you started DeX once with the cable, it also works over Wi-Fi. After the phone restarts, plug the cable in once; you don't need to open DeX.")
            }
        } footer: {
            FooterText("It needs USB debugging on the phone, and shows how to turn that on. ⌘ works as Control in DeX.")
        }
    }
}

/// Remote control, both ways.
private struct ControlSettings: View {
    @ObservedObject var mac: MacControl
    @ObservedObject var phone: PhoneControl

    var body: some View {
        Section {
            Toggle(isOn: $mac.isOn) {
                Text("Let the phone control this Mac")
                Text("On the phone, open the Mac tab and tap Trackpad and keyboard, or Your Mac's screen.")
            }
            if mac.needsPermission && mac.isOn {
                HStack {
                    Label("macOS doesn't allow it yet", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    Button("Show How…") { mac.showSteps() }
                }
            }
            LabeledContent {
                Slider(value: $phone.speed, in: 0.4...2.5).frame(width: 160)
            } label: {
                Text("Pointer speed on the phone")
                Text("When you control the phone from this Mac")
            }
        }
    }
}

private extension LinkSettings {
    func status(_ phone: LinkedPhone) -> String {
        guard link.online.contains(phone.id) else { return "Not connected right now" }
        if link.near.contains(phone.id) { return "Connected by Bluetooth" }
        switch storage.states[phone.id] {
        case .opening: return "Opening its storage…"
        case .open: return "Connected, storage open in Finder"
        case .failed(let why): return why
        default: return "Connected"
        }
    }
}

// MARK: - Windows

/// The small windows this feature needs. They float, so they stay visible while you use Finder.
@MainActor
final class LinkPanels {
    private var code: NSPanel?
    private var drop: NSPanel?
    private var files: NSPanel?

    func showCode(_ request: LinkRequest, answer: @escaping (Bool) -> Void) {
        closeCode()
        code = show(CodeView(request: request) { [weak self] accept in
            answer(accept)
            self?.closeCode()
        }, title: "Connect Phone", closable: false)
    }

    func closeCode() { code?.close(); code = nil }

    func askFiles(phone: LinkedPhone, answer: @escaping (Bool) -> Void) {
        closeFiles()
        files = show(FilesQuestion(phone: phone, answer: answer), title: "Files on Your Phone", closable: false)
    }

    func closeFiles() { files?.close(); files = nil }

    func showDrop(phone: LinkedPhone, link: LinkModel) {
        drop?.close()
        drop = show(DropView(link: link, phone: phone), title: "Send to \(phone.name)", closable: true)
    }

    private func show<V: View>(_ view: V, title: String, closable: Bool) -> NSPanel {
        let host = NSHostingController(rootView: view)
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = closable ? [.titled, .closable] : [.titled]
        panel.title = title
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.setContentSize(host.view.fittingSize)
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        return panel
    }
}

struct CodeView: View {
    let request: LinkRequest
    let answer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Does \(request.name) show this code?").font(.headline)
            Text("\(request.code.prefix(3)) \(request.code.suffix(3))")
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
            Text("If you didn't just tap Connect on your phone, choose No.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("No") { answer(false) }.keyboardShortcut(.cancelAction)
                Button("Yes, Same Code") { answer(true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 340)
    }
}

/// The first time a phone opens this Mac's files.
struct FilesQuestion: View {
    let phone: LinkedPhone
    let answer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Let \(phone.name) open this Mac's files?").font(.headline)
            Text("The phone can then open, change and download files in your home folder, iCloud Drive and on other disks. macOS may ask about some folders too. You can turn it off in Settings › Phone.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Don't Allow") { answer(false) }.keyboardShortcut(.cancelAction)
                Button("Allow") { answer(true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// The files of one drop, which come in one by one on other threads.
private final class Dropped: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URL] = []
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return all }
    func add(_ url: URL) { lock.lock(); all.append(url); lock.unlock() }
}

struct DropView: View {
    @ObservedObject var link: LinkModel
    let phone: LinkedPhone
    @State private var targeted = false
    @State private var message: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc").font(.system(size: 28)).foregroundStyle(targeted ? Color.accentColor : .secondary)
            Text("Drop files here").font(.headline)
            Text(status).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Choose Files…") { link.chooseFiles(for: phone) }
        }
        .frame(width: 280, height: 170)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .padding(14)
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            // Together, so that a question about them comes once.
            let all = DispatchGroup(), found = Dropped()
            for provider in providers {
                all.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { found.add(url) }
                    all.leave()
                }
            }
            all.notify(queue: .main) {
                MainActor.assumeIsolated {
                    guard !found.urls.isEmpty else { return }
                    message = link.send(found.urls, to: phone) == 0 ? "Folders can't be sent. Compress it first." : nil
                }
            }
            return true
        }
    }

    private var status: String {
        if let message { return message }
        let active = link.activeTransfers(phone.id).filter(\.toPhone)
        if let now = active.first(where: { $0.state == .moving }) { return "Sending \(now.name)…" }
        if !link.online.contains(phone.id) {
            return active.isEmpty ? "The phone isn't connected. Files go as soon as it is." : "\(active.count) waiting for the phone"
        }
        let waiting = active.filter(link.waitsForWifi).count
        if waiting > 0 { return "\(waiting) waiting for Wi-Fi, a hotspot or a cable" }
        return "They go to the Download folder on the phone."
    }
}
