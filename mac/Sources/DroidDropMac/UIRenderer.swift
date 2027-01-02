import AppKit
import SwiftUI

/// Draws the menu and every settings tab to PNG files (light and dark), using sample
/// data. Run by the cloud build so the design can be reviewed without a Mac.
@MainActor
enum UIRenderer {
    static func run(outputDir: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            for scenario in Scenario.allCases {
                let model = AppModel(preview: true)
                model.loadPreviewData(scenario)
                render(MenuView().environmentObject(model)
                        .background(Color(nsColor: .windowBackgroundColor)),
                       appearance: appearance,
                       to: outputDir.appendingPathComponent("menu-\(scenario.rawValue)-\(name).png"))
            }
            for scenario in [Scenario.idle, .busy, .bluetooth] {
                let model = AppModel(preview: true)
                model.loadPreviewData(scenario)
                photograph(model.phoneMenu, appearance: appearance,
                           to: outputDir.appendingPathComponent("phone-menu-\(scenario.rawValue)-\(name).png"))
            }
            let model = AppModel(preview: true)
            model.loadPreviewData(.busy)
            render(NoteAppsView(link: model.link, phone: model.link.phones[0])
                    .background(Color(nsColor: .windowBackgroundColor)),
                   appearance: appearance,
                   to: outputDir.appendingPathComponent("note-apps-\(name).png"))
            render(MacNoteAppsView(notes: model.link.macNotes)
                    .background(Color(nsColor: .windowBackgroundColor)),
                   appearance: appearance,
                   to: outputDir.appendingPathComponent("mac-note-apps-\(name).png"))
            render(ScreenPermissionView(phone: model.link.phones[0], serial: nil, state: .ready(serial: "1", asks: true))
                    .background(Color(nsColor: .windowBackgroundColor)),
                   appearance: appearance,
                   to: outputDir.appendingPathComponent("screen-permission-\(name).png"))
            render(ConnectGmailView(link: model.link)
                    .background(Color(nsColor: .windowBackgroundColor)),
                   appearance: appearance,
                   to: outputDir.appendingPathComponent("connect-gmail-\(name).png"))
            let alarms = model.link.alarms
            if let alarm = alarms.ringing.first {
                render(AlarmCard(alarm: alarm, icon: nil, dismiss: {}, snooze: {}, close: {})
                        .frame(width: 344).padding(20).background(Color(nsColor: .windowBackgroundColor)),
                       appearance: appearance, to: outputDir.appendingPathComponent("alarm-\(name).png"))
            }
            render(PatternRecorder(title: "From Glass", taps: [(0, 3), (300, 1), (450, 1), (600, 2), (1200, 3), (1500, 1), (1650, 1), (1800, 2)].map {
                VibrationTap(at: $0.0, strength: .init(rawValue: $0.1)!)
            }) { _ in }.background(Color(nsColor: .windowBackgroundColor)),
                   appearance: appearance, to: outputDir.appendingPathComponent("pattern-\(name).png"))
            let calendars: [(String, AnyView)] = [("choose", AnyView(CalendarChooser(sync: model.link.calendars, choice: model.link.calendars.choice!))),
                                                  ("preview", AnyView(CalendarPreview(sync: model.link.calendars))),
                                                  ("review", AnyView(CalendarReviews(sync: model.link.calendars)))]
            for (part, view) in calendars {
                render(view.background(Color(nsColor: .windowBackgroundColor)), appearance: appearance,
                       to: outputDir.appendingPathComponent("calendar-\(part)-\(name).png"))
            }
            for tab in SettingsTab.allCases {
                render(SettingsPage(tab: tab).environmentObject(model)
                        .frame(width: 560)
                        .background(Color(nsColor: .windowBackgroundColor)),
                       appearance: appearance,
                       to: outputDir.appendingPathComponent("settings-\(tab.rawValue)-\(name).png"))
            }
        }
    }

    enum Scenario: String, CaseIterable {
        case idle, busy, fresh, bluetooth
    }

    /// The phone icon's menu as macOS shows it: opened for real, and a picture taken of that part of the screen.
    private static func photograph(_ phoneMenu: PhoneMenu, appearance: NSAppearance.Name, to url: URL) {
        guard let screen = NSScreen.screens.first else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: appearance)
        phoneMenu.fill(menu)
        let corner = NSPoint(x: 120, y: screen.frame.height - 120)
        NSApp.activate(ignoringOtherApps: true)
        // The menu keeps the run loop to itself until it closes, so this has to run in its mode too.
        // Temporary: move the real pointer onto the card's buttons, first briefly, then long enough.
        func move(_ x: CGFloat, _ y: CGFloat) {
            let p = CGPoint(x: x, y: y)
            CGWarpMouseCursorPosition(p)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        func shot(_ name: String) {
            let size = menu.size
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-C", "-R\(Int(corner.x) - 8),\(120 - 8),\(Int(size.width) + 16),\(Int(size.height) + 16)",
                              url.deletingPathExtension().path + "-\(name).png"]
            try? task.run()
            task.waitUntilExit()
        }
        let row: CGFloat = 120 + 47
        let steps: [(Double, () -> Void)] = [
            (0.5, { move(corner.x + 40, row) }), (0.9, { move(corner.x + 40, row + 1) }), (1.1, { shot("early") }),
            (2.4, { shot("first") }), (2.6, { move(corner.x + menu.size.width - 36, row) }), (2.8, { move(corner.x + menu.size.width - 36, row + 1) }),
            (4.6, { shot("last") }),
        ]
        for (at, step) in steps {
            RunLoop.main.add(Timer(timeInterval: at, repeats: false) { _ in MainActor.assumeIsolated { step() } }, forMode: .common)
        }
        let timer = Timer(timeInterval: 5, repeats: false) { _ in
            MainActor.assumeIsolated {
                let size = menu.size
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-R\(Int(corner.x) - 8),\(120 - 8),\(Int(size.width) + 16),\(Int(size.height) + 16)", url.path]
                try? task.run()
                task.waitUntilExit()
                print("photographed \(url.lastPathComponent) \(Int(size.width))x\(Int(size.height))")
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menu.popUp(positioning: nil, at: corner, in: nil)
    }

    private static func render<V: View>(_ view: V, appearance: NSAppearance.Name, to url: URL) {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        let window = KeyWindow(contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        let size = host.fittingSize
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4)) // let SwiftUI settle

        // Draw at 2x so the screenshot looks like a Retina display.
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)

        // Liquid Glass is drawn by the window server, so the drawing above shows only the
        // fallback-looking shapes. On macOS 26, also take a real screenshot of the window.
        if LiquidGlass.isAvailable {
            // Glass looks dimmed in inactive windows, so make this one the active window.
            window.setFrameOrigin(NSPoint(x: 80, y: 80))
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let shot = url.deletingPathExtension().appendingPathExtension("glass.png")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-o", "-l\(window.windowNumber)", shot.path]
            try? task.run()
            task.waitUntilExit()
        }
        window.orderOut(nil)
        print("rendered \(url.lastPathComponent) \(Int(size.width))x\(Int(size.height))")
    }
}

extension AppModel {
    /// Sample content for screenshots.
    func loadPreviewData(_ scenario: UIRenderer.Scenario) {
        port = 8765
        serverStatus = "Ready"
        addresses = ["192.168.1.215"]
        pairingCode = "664333"
        let now = Date()
        if scenario != .fresh {
            devices = [PairedDevice(id: "1", name: "samsung SM-S721B", token: "t", pairedAt: now.addingTimeInterval(-86400 * 3),
                                    settings: "{}", lastAddress: "192.168.1.50", lastSeen: now.addingTimeInterval(-240))]
        }
        if scenario != .fresh { link.loadPreviewData(busy: scenario == .busy) }
        if scenario == .bluetooth { link.loadPreviewDataByBluetooth() }
        switch scenario {
        case .idle, .bluetooth:
            counts = Store.Counts(total: 5640, pending: 0, imported: 5640, failed: 0, removable: 0)
            onMacCount = 0; onMacBytes = 0
            activity = [
                ActivityItem(date: now.addingTimeInterval(-120), symbol: "photo.on.rectangle", text: "Added 37 items to Photos"),
                ActivityItem(date: now.addingTimeInterval(-180), symbol: "arrow.down.circle", text: "Received 37 items from samsung SM-S721B"),
                ActivityItem(date: now.addingTimeInterval(-3600), symbol: "link", text: "Paired with samsung SM-S721B"),
            ]
            update = .available(build: 112)
        case .busy:
            counts = Store.Counts(total: 6120, pending: 412, imported: 5702, failed: 6, removable: 0)
            onMacCount = 418; onMacBytes = 2_310_000_000
            isImporting = true
            activity = [
                ActivityItem(date: now.addingTimeInterval(-20), symbol: "arrow.down.circle", text: "Received 480 items from samsung SM-S721B"),
                ActivityItem(date: now.addingTimeInterval(-60), symbol: "exclamationmark.triangle",
                             text: "Photos couldn't add IMG_2041.webp: unsupported format", isError: true),
            ]
            sleepSyncEnabled = true
            sleepChargingRule = .custom
            customMacCharging = false; customMacMinOn = true; customMacMin = 30
            customPhoneCharging = true
            update = .working("Downloading version 1.0.112…")
        case .fresh:
            counts = Store.Counts()
            activity = []
        }
    }
}

/// A borderless window that can become the key window, so screenshots show it as active.
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
