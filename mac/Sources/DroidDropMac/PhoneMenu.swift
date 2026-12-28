import AppKit
import Combine
import SwiftUI

/// What can be in the phone icon's menu. The raw values are saved, so don't rename them.
enum PhoneMenuItem: String, CaseIterable, Identifiable {
    case battery, sendFiles, storage, camera, screen, mirror, dex, control, ring, notifications, connectNotice, downloads, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: return "Name and battery"
        case .sendFiles: return "Send Files"
        case .storage: return "Phone Storage"
        case .camera: return "Camera Photos"
        case .screen: return "Show Phone Screen"
        case .mirror: return "Mirror in Full Screen"
        case .dex: return "DeX on This Mac"
        case .control: return "Control Phone"
        case .ring: return "Ring Phone"
        case .notifications: return "Phone Notifications"
        case .connectNotice: return "Connection Notification"
        case .downloads: return "Files from the Phone"
        case .settings: return "Settings"
        }
    }

    var detail: String {
        switch self {
        case .battery: return "The top of the phone's card, with its signal"
        case .sendFiles: return "A window to drop files on"
        case .storage: return "Shows the phone's files in Finder, or ejects them"
        case .camera: return "Opens the phone's camera folder in Finder"
        case .screen: return "A window to see and use the phone"
        case .mirror: return "The phone on the whole screen, with your touches"
        case .dex: return "Samsung DeX on this Mac's screen"
        case .control: return "Uses this Mac's trackpad and keyboard on the phone"
        case .ring: return "Finds a lost phone, even on silent"
        case .notifications: return "Turns them on or off on this Mac"
        case .connectNotice: return "Tells you when the phone connects, if turned on"
        case .downloads: return "Opens the folder they arrive in"
        case .settings: return "DroidDrop's settings"
        }
    }

    var symbol: String {
        switch self {
        case .battery: return "battery.75"
        case .sendFiles: return "paperplane"
        case .storage: return "externaldrive"
        case .camera: return "photo.on.rectangle"
        case .screen: return "rectangle.on.rectangle"
        case .mirror: return "arrow.up.left.and.arrow.down.right"
        case .dex: return "display"
        case .control: return "cursorarrow.rays"
        case .ring: return "bell.and.waves.left.and.right"
        case .notifications: return "bell.badge"
        case .connectNotice: return "antenna.radiowaves.left.and.right"
        case .downloads: return "arrow.down.doc"
        case .settings: return "gearshape"
        }
    }

    /// About one phone, as opposed to this Mac. With several phones these repeat for each.
    var isPerPhone: Bool {
        switch self {
        case .battery, .sendFiles, .storage, .camera, .screen, .mirror, .dex, .control, .ring: return true
        case .notifications, .connectNotice, .downloads, .settings: return false
        }
    }
}

struct PhoneMenuEntry: Codable, Identifiable, Equatable {
    var id: String
    var on: Bool
    var item: PhoneMenuItem? { PhoneMenuItem(rawValue: id) }
}

/// The optional phone icon in the menu bar: a quick menu for the phone, and a place to drop files.
@MainActor
final class PhoneMenu: NSObject, ObservableObject, NSMenuDelegate, NSWindowDelegate {
    @Published var isShown: Bool {
        didSet { save(isShown, "phoneMenuShown"); refresh() }
    }
    @Published private(set) var entries: [PhoneMenuEntry] {
        didSet { save(try? JSONEncoder().encode(entries), "phoneMenuItems") }
    }

    /// Opens DroidDrop's settings, on the tab for this menu if `customize`.
    var openSettings: ((_ customize: Bool) -> Void)?

    private let link: LinkModel
    private let isPreview: Bool
    private var statusItem: NSStatusItem?
    private var watching: Set<AnyCancellable> = []

    init(link: LinkModel, preview: Bool) {
        self.link = link
        isPreview = preview
        let d = AppDefaults.store
        isShown = d.object(forKey: "phoneMenuShown") as? Bool ?? true
        let saved = d.data(forKey: "phoneMenuItems").flatMap { try? JSONDecoder().decode([PhoneMenuEntry].self, from: $0) }
        entries = Self.complete(preview ? [] : saved ?? [])
        super.init()
        guard !preview else { return }
        // After the change went through, and after the app finished starting.
        Publishers.Merge(link.$phones.map { _ in }, link.$online.map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &watching)
    }

    /// Saved choices, without items this version doesn't know and with the ones it added.
    static func complete(_ saved: [PhoneMenuEntry]) -> [PhoneMenuEntry] {
        var seen = Set<String>()
        var all = saved.filter { $0.item != nil && seen.insert($0.id).inserted }
        // A new item goes below the one it follows by default.
        var above: String?
        for item in PhoneMenuItem.allCases {
            if !seen.contains(item.id) {
                let i = all.firstIndex { $0.id == above }.map { $0 + 1 } ?? 0
                all.insert(PhoneMenuEntry(id: item.id, on: true), at: i)
            }
            above = item.id
        }
        return all
    }

    private func save(_ value: Any?, _ key: String) {
        if !isPreview { AppDefaults.store.set(value, forKey: key) }
    }

    // MARK: Customizing

    func set(_ id: String, on: Bool) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].on = on
    }

    func move(_ id: String, by step: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries.indices.contains(i + step) else { return }
        entries.swapAt(i, i + step)
    }

    func reset() { entries = Self.complete([]) }

    // MARK: The icon

    private func refresh() {
        guard !isPreview else { return }
        guard isShown, !link.phones.isEmpty else {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        let item = statusItem ?? makeStatusItem()
        statusItem = item
        item.button?.appearsDisabled = link.online.isEmpty
        item.button?.toolTip = link.online.isEmpty ? "Your phone isn't connected right now" : "Your phone. Drop files here to send them."
    }

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "DroidDropPhone"
        let image = NSImage(systemSymbolName: "smartphone", accessibilityDescription: "Phone")
            ?? NSImage(systemSymbolName: "iphone", accessibilityDescription: "Phone")
        image?.isTemplate = true
        item.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.window?.registerForDraggedTypes([.fileURL])
        item.button?.window?.delegate = self
        return item
    }

    // MARK: The menu

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let items = entries.filter(\.on).compactMap(\.item)
        // Each phone gets a card with its name and battery, and a button for each thing to do with it.
        for phone in link.phones {
            let header = items.contains(.battery) || link.phones.count > 1
            let buttons = items.flatMap { actions($0, phone) }
            guard header || !buttons.isEmpty else { continue }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(card(phone, header: header, buttons: buttons, in: menu))
        }
        // What's about this Mac stays in ordinary rows below.
        let rows = items.filter { !$0.isPerPhone }
        if !menu.items.isEmpty && !rows.isEmpty { menu.addItem(.separator()) }
        for item in rows { add(item, to: menu) }
        if menu.items.isEmpty { menu.addItem(row("Customize This Menu…", nil) { [weak self] in self?.openSettings?(true) }) }
    }

    private func card(_ phone: LinkedPhone, header: Bool, buttons: [PhoneCard.Action], in menu: NSMenu) -> NSMenuItem {
        let online = link.online.contains(phone.id)
        let view = PhoneCard(
            name: header ? phone.name : nil,
            status: !online ? "Not connected" : link.near.contains(phone.id) ? "By Bluetooth" : nil,
            battery: online ? link.battery[phone.id] : nil,
            signal: online ? link.signal[phone.id] : nil,
            actions: buttons,
            // The menu has to be gone before a window or a question opens.
            choose: { [weak menu] action in
                menu?.cancelTracking()
                DispatchQueue.main.async(execute: action)
            })
        let host = FirstClickHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.autoresizingMask = [.width]
        // A menu item with a view doesn't draw its title. It's for VoiceOver and the tests.
        let item = NSMenuItem(title: link.heading(phone), action: nil, keyEquivalent: "")
        item.view = host
        return item
    }

    /// The card's buttons for one of the chosen items: none, or one, or two while the storage is open.
    private func actions(_ item: PhoneMenuItem, _ phone: LinkedPhone) -> [PhoneCard.Action] {
        let online = link.online.contains(phone.id)
        let fast = link.isFast(phone) // more than Bluetooth
        func one(_ title: String, symbol: String? = nil, enabled: Bool, active: Bool = false, _ run: @escaping () -> Void) -> PhoneCard.Action {
            PhoneCard.Action(id: symbol ?? item.id, title: title, symbol: symbol ?? item.symbol, enabled: enabled, active: active, run: run)
        }
        switch item {
        case .sendFiles:
            // Files wait until the phone is connected.
            return [one(online ? "Send Files…" : "Send Files When Connected…", enabled: true) { [link] in link.showSendWindow(for: phone) }]
        case .storage:
            let opening = link.storage.states[phone.id] == .opening
            var all = [one(opening ? "Opening Phone Storage…" : "Open Phone Storage", enabled: fast && !opening) { [link] in
                link.storage.open(phone)
            }]
            if link.storage.isOpen(phone.id) {
                all.append(one("Eject Phone Storage", symbol: "eject", enabled: true) { [link] in link.storage.eject(phone.id) })
            }
            return all
        case .camera:
            return [one("Open Camera Photos", enabled: fast) { [link] in link.storage.open(phone, camera: true) }]
        case .screen:
            return [one("Show Phone Screen", enabled: fast) { [link] in link.phoneScreen.start(phone, mirroring: false) }]
        case .mirror:
            return [one("Mirror in Full Screen", enabled: fast) { [link] in link.phoneScreen.start(phone, mirroring: true) }]
        case .dex:
            guard link.mayHaveDex(phone) else { return [] }
            return [one("DeX on This Mac", enabled: link.canStartDex(phone)) { [link] in link.dexScreen.start(phone) }]
        case .control:
            return [one("Control Phone", enabled: online) { [link] in link.phoneControl.start(phone) }]
        case .ring:
            let ringing = link.ringing.contains(phone.id)
            return [one(ringing ? "Stop Ringing" : "Ring Phone", symbol: ringing ? "bell.slash" : nil, enabled: online, active: ringing) { [link] in
                link.toggleRinging(phone)
            }]
        case .battery, .notifications, .connectNotice, .downloads, .settings:
            return []
        }
    }

    private func add(_ item: PhoneMenuItem, to menu: NSMenu) {
        let symbol = item.symbol
        switch item {
        case .notifications:
            let row = row("Show Phone Notifications", symbol) { [link] in link.showNotifications.toggle() }
            row.state = link.showNotifications ? .on : .off
            menu.addItem(row)
        case .connectNotice:
            let row = row("Notify When Phone Connects", symbol) { [link] in link.notifiesOnConnect.toggle() }
            row.state = link.notifiesOnConnect ? .on : .off
            menu.addItem(row)
        case .downloads:
            menu.addItem(row("Open \(LinkModel.name(of: link.inbox))", symbol) { [link] in
                NSWorkspace.shared.open(link.inbox)
            })
        case .settings:
            menu.addItem(row("DroidDrop Settings…", symbol) { [weak self] in self?.openSettings?(false) })
        case .battery, .sendFiles, .storage, .camera, .screen, .mirror, .dex, .control, .ring:
            break // in the phone's card
        }
    }

    private func row(_ title: String, _ symbol: String?, _ action: @escaping () -> Void) -> NSMenuItem {
        let item = ActionItem(title: title, run: action)
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    private final class ActionItem: NSMenuItem {
        private let run: () -> Void
        init(title: String, run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(chosen), keyEquivalent: "")
            target = self
        }
        required init(coder: NSCoder) { fatalError("not used") }
        // The menu has to be gone before a window or a question opens.
        @objc private func chosen() { DispatchQueue.main.async(execute: run) }
    }

    // MARK: Dropping files on the icon

    @objc func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard target != nil, !files(sender).isEmpty else { return [] }
        statusItem?.button?.highlight(true)
        return .copy
    }

    @objc func draggingExited(_ sender: NSDraggingInfo?) { statusItem?.button?.highlight(false) }

    @objc func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { target != nil }

    @objc func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        statusItem?.button?.highlight(false)
        guard let target else { return false }
        return drop(files(sender), on: target)
    }

    /// Returns whether anything was sent; folders aren't.
    @discardableResult
    func drop(_ urls: [URL], on phone: LinkedPhone) -> Bool {
        if link.send(urls, to: phone) > 0 { return true }
        link.onLog?("Folders can't be sent. Compress it first.", "exclamationmark.triangle", true)
        return false
    }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Where dropped files go: a connected phone if there is one. Otherwise they wait.
    private var target: LinkedPhone? { link.phones.first { link.online.contains($0.id) } ?? link.phones.first }
}

/// The settings tab for the phone icon.
struct PhoneMenuSettings: View {
    @ObservedObject var menu: PhoneMenu

    var body: some View {
        Section {
            Toggle(isOn: $menu.isShown) {
                Text("Show a phone icon in the menu bar")
                Text("Click it for a quick menu, or drop files on it to send them to your phone.")
            }
        }
        Section {
            ForEach(Array(menu.entries.enumerated()), id: \.element.id) { index, entry in
                if let item = entry.item {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 20).foregroundStyle(entry.on ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        ControlGroup {
                            Button { menu.move(entry.id, by: -1) } label: { Image(systemName: "chevron.up") }
                                .disabled(index == 0).accessibilityLabel("Move \(item.title) up")
                            Button { menu.move(entry.id, by: 1) } label: { Image(systemName: "chevron.down") }
                                .disabled(index == menu.entries.count - 1).accessibilityLabel("Move \(item.title) down")
                        }
                        .controlSize(.small).frame(width: 60)
                        Toggle(item.title, isOn: Binding { entry.on } set: { menu.set(entry.id, on: $0) })
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
        } header: {
            HStack {
                Text("In its menu")
                Spacer()
                Button("Reset") { menu.reset() }.controlSize(.small)
            }
        } footer: {
            Text("What's about the phone is a button in its card, in this order. The rest are rows below it.")
        }
        .disabled(!menu.isShown)
    }
}
