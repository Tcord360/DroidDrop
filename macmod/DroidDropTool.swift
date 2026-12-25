// DroidDrop as a MacMod's plug-in: the Mac app's own receiver, Photos import and menu, driven by
// MacMod's. The Android app talks to it exactly as it does to the DroidDrop app: same network
// protocol, same pairing, same saved phones. Built by macmod/build_module.sh.

import AppKit
import SwiftUI

@MainActor
@objc(MMDroidDropTool)
final class DroidDropTool: NSObject, MacModPlugin, NSPopoverDelegate {
    static let id = "photosync"
    let toolID = DroidDropTool.id
    /// The running tool, for the panel's buttons.
    static weak var current: DroidDropTool?

    let title = "DroidDrop"
    let symbol = "drop.fill"
    let blurb = "Receives photos from your Android phone over Wi-Fi and adds them to Photos."
    let canStopLive = false

    private var model: AppModel?
    private var popover: NSPopover?
    /// Click and key monitors that close the panel while it's open.
    private var monitors: [Any] = []

    override init() {
        // Share settings with the stand-alone DroidDrop app; MacMod's handles updates and login.
        AppDefaults.store = UserDefaults(suiteName: "com.photosync.mac") ?? .standard
        AppDefaults.embedded = true
        super.init()
        Self.current = self
        OpenSettingsButton<EmptyView>.openOverride = {
            MainActor.assumeIsolated {
                DroidDropTool.current?.closePanel()
                ModHost.openSettings(DroidDropTool.id)
            }
        }
    }

    func attach(host: MacModHost) {
        ModHost.host = host
        // Not while DroidDrop is off: then the old Clipboard Sync tool can go on.
        if UserDefaults.standard.bool(forKey: "tool.\(Self.id).enabled") { ClipMove.takeOver() }
        NotificationCenter.default.addObserver(self, selector: #selector(toolsChanged), name: Notification.Name("MacModsToolsChanged"), object: nil)
    }

    @objc private func toolsChanged() { model?.clip.startOrStop() }

    func start() {
        if model == nil { model = AppModel() }
    }

    /// The receiver can't be shut down cleanly while running; MacMod's restarts to turn it off.
    func stop() {
        closePanel()
    }

    var statusText: String {
        guard let model else { return "Off" }
        guard model.port != nil else { return model.serverStatus }
        if model.isImporting || model.counts.pending > 0 { return "Adding \(formatCount(model.counts.pending)) to Photos…" }
        if let ip = model.addresses.first { return "Ready · \(ip)" }
        return "Ready for phones"
    }

    var needsAttention: Bool {
        guard let model else { return false }
        return (model.photosDenied && model.importToPhotos) || model.counts.failed > 0
    }

    func buildMenu(_ menu: NSMenu) {
        for phone in model?.link.phones ?? [] { menu.addItem(ModMenu.disabled(model?.link.heading(phone) ?? phone.name)) }
        menu.addItem(ModMenu.disabled(statusText))
        if let model {
            let c = model.pairingCode
            let code = c.count == 6 ? "\(c.prefix(3)) \(c.suffix(3))" : c
            menu.addItem(ModMenu.disabled("Pairing code: \(code)"))
            menu.addItem(ModMenu.disabled("\(formatCount(model.counts.imported)) photos & videos received"))
        }
        menu.addItem(.separator())
        menu.addItem(ModMenu.item("Show DroidDrop Panel…", target: self, action: #selector(showPanel)))
        for phone in model?.link.phones ?? [] {
            // Files wait until the phone is connected.
            let title = model?.link.online.contains(phone.id) == true ? "Send Files to \(phone.name)…" : "Send Files to \(phone.name) When Connected…"
            let item = ModMenu.item(title, target: self, action: #selector(sendFiles))
            item.representedObject = phone.id
            menu.addItem(item)
            if model?.link.isFast(phone) == true {
                let storage = ModMenu.item("Open \(phone.name)'s Storage", target: self, action: #selector(openStorage))
                storage.representedObject = phone.id
                menu.addItem(storage)
                let screen = ModMenu.item("Show \(phone.name)'s Screen", target: self, action: #selector(showScreen))
                screen.representedObject = phone.id
                menu.addItem(screen)
            }
            if model?.link.online.contains(phone.id) == true {
                let control = ModMenu.item("Control \(phone.name)", target: self, action: #selector(controlPhone))
                control.representedObject = phone.id
                menu.addItem(control)
            }
            if model?.link.mayHaveDex(phone) == true {
                let dex = ModMenu.item("Samsung DeX from \(phone.name)", target: self, action: #selector(showDex))
                dex.representedObject = phone.id
                dex.isEnabled = model?.link.canStartDex(phone) == true
                menu.addItem(dex)
            }
        }
        if let clip = model?.clip { menu.addItem(clipboardItem(clip)) }
        menu.addItem(ModMenu.item("Open Inbox Folder", target: self, action: #selector(openInbox)))
    }

    private func clipboardItem(_ clip: ClipSync) -> NSMenuItem {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ModMenu.disabled(clip.statusText))
        menu.addItem(.separator())
        let on = ModMenu.item("Sync Clipboard", target: self, action: #selector(toggleClipboard))
        on.state = clip.isOn ? .on : .off
        menu.addItem(on)
        let send = ModMenu.item("Send Clipboard Now", target: self, action: #selector(sendClipboard))
        send.isEnabled = !clip.online.isEmpty
        menu.addItem(send)
        menu.addItem(.separator())
        menu.addItem(ModMenu.item(clip.phones.isEmpty ? "Pair a Phone…" : "Clipboard Settings…", target: self, action: #selector(clipboardSettings)))
        let item = NSMenuItem(title: "Clipboard", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @objc private func toggleClipboard() { model?.clip.isOn.toggle() }
    @objc private func sendClipboard() { model?.clip.sendNow() }

    @objc private func clipboardSettings() {
        guard let model else { return }
        if model.clip.phones.isEmpty { model.clip.startPairing() }
        model.settingsTab = .clipboard
        ModHost.openSettings(Self.id)
    }

    @objc private func sendFiles(_ item: NSMenuItem) {
        guard let link = model?.link, let phone = link.phones.first(where: { $0.id == item.representedObject as? String }) else { return }
        link.showSendWindow(for: phone)
    }

    @objc private func openStorage(_ item: NSMenuItem) {
        guard let link = model?.link, let phone = link.phones.first(where: { $0.id == item.representedObject as? String }) else { return }
        link.storage.open(phone)
    }

    @objc private func showScreen(_ item: NSMenuItem) {
        guard let link = model?.link, let phone = link.phones.first(where: { $0.id == item.representedObject as? String }) else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { link.phoneScreen.start(phone) } }
    }

    @objc private func showDex(_ item: NSMenuItem) {
        guard let link = model?.link, let phone = link.phones.first(where: { $0.id == item.representedObject as? String }) else { return }
        // The menu has to be gone before the window takes the pointer.
        DispatchQueue.main.async { MainActor.assumeIsolated { link.dexScreen.start(phone) } }
    }

    @objc private func controlPhone(_ item: NSMenuItem) {
        guard let link = model?.link, let phone = link.phones.first(where: { $0.id == item.representedObject as? String }) else { return }
        // The menu has to be gone before the window takes the pointer.
        DispatchQueue.main.async { MainActor.assumeIsolated { link.phoneControl.start(phone) } }
    }

    @objc private func openInbox() { model?.openInbox() }

    @objc private func showPanel() {
        guard let model else { return }
        // Wait for the menu to close, then hang the panel under the menu bar icon.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pop = self.popover ?? NSPopover()
                pop.behavior = .transient
                pop.delegate = self
                pop.animates = true
                // Size the popover to the panel before showing it; otherwise it opens at a default
                // size and the top of the panel is cut off.
                let host = NSHostingController(rootView: MenuView().environmentObject(model))
                host.sizingOptions = [.preferredContentSize]
                pop.contentViewController = host
                host.view.layoutSubtreeIfNeeded()
                let size = host.view.fittingSize
                if size.width > 0, size.height > 0 { pop.contentSize = size }
                self.popover = pop
                NSApp.activate(ignoringOtherApps: true)
                if let button = ModHost.statusButton {
                    pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                    self.installMonitors()
                } else {
                    // Menu bar icon hidden: show the panel in a small window instead.
                    let window = NSWindow(contentViewController: NSHostingController(rootView: MenuView().environmentObject(model)))
                    window.title = "DroidDrop"
                    window.styleMask = [.titled, .closable]
                    window.isReleasedWhenClosed = false
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
    }

    func closePanel() {
        removeMonitors()
        if let pop = popover, pop.isShown { pop.close() }
    }

    /// The panel belongs to MacMod's (a menu bar app), so the system doesn't always close it on an
    /// outside click. Close it ourselves: a click outside the panel, a click on the menu bar icon
    /// (eaten, so the menu doesn't open on top), a click in another app, or Esc.
    private func installMonitors() {
        removeMonitors()
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self] event in
            let consume: Bool = MainActor.assumeIsolated {
                guard let self, let pop = self.popover, pop.isShown else { return false }
                if event.type == .keyDown {
                    guard event.keyCode == 53 else { return false }   // Esc
                    self.closePanel()
                    return true
                }
                let panelWindow = pop.contentViewController?.view.window
                if let w = event.window, w === panelWindow { return false }
                let onIcon = event.window != nil && event.window === ModHost.statusButton?.window
                self.closePanel()
                return onIcon
            }
            return consume ? nil : event
        }) { monitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }) { monitors.append(global) }
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated { removeMonitors() }
    }

    func makeSettingsController() -> NSViewController {
        guard let model else { return NSViewController() }
        model.refresh(scanDisk: true)
        return NSHostingController(rootView: SettingsView().environmentObject(model))
    }
}
