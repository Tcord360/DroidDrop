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
        case .battery: return "At the top it works as a heading"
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
        if link.phones.count == 1 {
            for item in items { add(item, link.phones[0], to: menu) }
        } else {
            for phone in link.phones {
                let own = NSMenu()
                own.autoenablesItems = false
                for item in items where item.isPerPhone && item != .battery { add(item, phone, to: own) }
                let row = NSMenuItem(title: link.heading(phone), action: nil, keyEquivalent: "")
                if own.items.isEmpty { row.isEnabled = false } else { row.submenu = own }
                menu.addItem(row)
            }
            if items.contains(where: { !$0.isPerPhone }) { menu.addItem(.separator()) }
            for item in items where !item.isPerPhone { add(item, nil, to: menu) }
        }
        if menu.items.isEmpty { menu.addItem(row("Customize This Menu…", nil) { [weak self] in self?.openSettings?(true) }) }
    }

    private func add(_ item: PhoneMenuItem, _ phone: LinkedPhone?, to menu: NSMenu) {
        let online = phone.map { link.online.contains($0.id) } ?? true
        let fast = phone.map(link.isFast) ?? true // more than Bluetooth
        let symbol = item.symbol
        switch item {
        case .battery:
            guard let phone else { return }
            let first = menu.items.isEmpty
            if !first { menu.addItem(.separator()) }
            let row = NSMenuItem(title: link.heading(phone), action: nil, keyEquivalent: "")
            row.isEnabled = false
            menu.addItem(row)
            menu.addItem(.separator())
        case .sendFiles:
            guard let phone else { return }
            // Files wait until the phone is connected.
            menu.addItem(row(online ? "Send Files…" : "Send Files When Connected…", symbol) { [link] in link.showSendWindow(for: phone) })
        case .storage:
            guard let phone else { return }
            let opening = link.storage.states[phone.id] == .opening
            menu.addItem(row(opening ? "Opening Phone Storage…" : "Open Phone Storage", symbol, enabled: fast && !opening) { [link] in
                link.storage.open(phone)
            })
            if link.storage.isOpen(phone.id) {
                menu.addItem(row("Eject Phone Storage", "eject") { [link] in link.storage.eject(phone.id) })
            }
        case .camera:
            guard let phone else { return }
            menu.addItem(row("Open Camera Photos", symbol, enabled: fast) { [link] in link.storage.open(phone, camera: true) })
        case .screen:
            guard let phone else { return }
            menu.addItem(row("Show Phone Screen", symbol, enabled: fast) { [link] in link.phoneScreen.start(phone, mirroring: false) })
        case .mirror:
            guard let phone else { return }
            menu.addItem(row("Mirror in Full Screen", symbol, enabled: fast) { [link] in link.phoneScreen.start(phone, mirroring: true) })
        case .dex:
            guard let phone, link.mayHaveDex(phone) else { return }
            menu.addItem(row("DeX on This Mac", symbol, enabled: link.canStartDex(phone)) { [link] in link.dexScreen.start(phone) })
        case .control:
            guard let phone else { return }
            menu.addItem(row("Control Phone", symbol, enabled: online) { [link] in link.phoneControl.start(phone) })
        case .ring:
            guard let phone else { return }
            let ringing = link.ringing.contains(phone.id)
            menu.addItem(row(ringing ? "Stop Ringing" : "Ring Phone", ringing ? "bell.slash" : symbol, enabled: online) { [link] in
                link.toggleRinging(phone)
            })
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
        }
    }

    private func row(_ title: String, _ symbol: String?, enabled: Bool = true, _ action: @escaping () -> Void) -> NSMenuItem {
        let item = ActionItem(title: title, run: action)
        item.isEnabled = enabled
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
        }
        .disabled(!menu.isShown)
    }
}
