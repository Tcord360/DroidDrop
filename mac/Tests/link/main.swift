// Runs the Mac's end of Phone and Mac by itself, for link_test.py. Commands come in on standard
// input: "send <path>", "inbox [<folder>]", "ring", "invite <phone id>", "forget", "open", "eject", "automatic on", "menu",
// "opens webApp|browser|phone", "click <note as JSON>", "app <package> on|off", "apps on|off", "apps-state",
// "mac-notes on|off", "mac-notes-state", "files [on|off]", "versions <path>", "busy on|off" (something that moves all over the screen),
// "media", "media-tell <command>", "media-mac|media-phone|media-system on|off",
// "alarms on|off", "snooze-for <minutes>", "stay <seconds>", "clock system|twelve|twentyFour", "glass regular|clear", "sound again|once|none", "signals", "alarm dismiss|snooze|swipe" (the first that rings), "alarms-state",
// "dex <phone's name>", "dex-state", "dex-event <name>", "dex-close", "dex-wireless on|off",
// "displays", "paint <width>",
// "calendar put <hours> <title>|on|merge|check|every <seconds>|wake|state" (calendars that only exist here),
// "control yes|no" (whether macOS would allow it), "control-real", "touch", "event <name>", "capture",
// "near <port>" (like "cable", for Bluetooth), "slow send|wait|cancel" (the answer about files that take long by Bluetooth), "anyway",
// "unlock", "lock-real" (locks this Mac, not just for the phone).
// It accepts every pairing request.

import AppKit
import Network

setvbuf(stdout, nil, _IOLBF, 0)
setenv("DROIDDROP_LINK_ACCEPT", "1", 1)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

/// Noise all over the screen, 60 times a second: the most a video can be asked to carry.
@MainActor final class Busy {
    private var window: NSWindow?
    private var timer: Timer?

    func show(_ on: Bool) {
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
        window = nil
        guard on, let screen = NSScreen.main else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .floating
        w.isReleasedWhenClosed = false
        w.contentView?.wantsLayer = true
        w.contentView?.layer?.magnificationFilter = .nearest
        w.orderFrontRegardless()
        window = w
        let side = 256
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let noise = Data((0..<side * side).map { _ in UInt8.random(in: 0...255) })
                w.contentView?.layer?.contents = CGImage(
                    width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                    provider: CGDataProvider(data: noise as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            }
        }
    }
}

MainActor.assumeIsolated {
    let busy = Busy()
    var painted: NSWindow?
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    AppDefaults.store = UserDefaults(suiteName: "dropdroid.linktest")!
    AppDefaults.store.removePersistentDomain(forName: "dropdroid.linktest")
    // Muted with a version from before the phone kept the choice.
    AppDefaults.store.set(try! JSONEncoder().encode([MutedApp(id: "org.muted", name: "Muted")]), forKey: "mutedPhoneApps")
    AppDefaults.store.set(false, forKey: "phoneAlarms") // on is the default
    let calendars = MadeUpCalendars("m", [CalInfo(id: "home", name: "Home", account: "iCloud")])
    let link = LinkModel(preview: false, macName: "Test Mac", folder: folder, macCalendars: calendars)
    let missed = link.alarms.missed
    link.alarms.missed = { let n = PhoneNote(missed: $0, icon: Data(), clock: link.alarms.clock); print("MISSED", n.title, $0.title, "|", n.text); missed?($0) }
    let menu = PhoneMenu(link: link, preview: false)
    link.macControl.post = { e in
        let t = e.type
        var text = ""
        if t == .keyDown || t == .keyUp {
            var n = 0; var c = [UniChar](repeating: 0, count: 40)
            e.keyboardGetUnicodeString(maxStringLength: 40, actualStringLength: &n, unicodeString: &c)
            text = "code=\(e.getIntegerValueField(.keyboardEventKeycode)) text=\(String(utf16CodeUnits: c, count: n))"
        } else if t == .scrollWheel {
            text = "y=\(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)) phase=\(e.getIntegerValueField(.scrollWheelEventScrollPhase)) momentum=\(e.getIntegerValueField(.scrollWheelEventMomentumPhase))"
        } else { text = "x=\(Int(e.location.x)) y=\(Int(e.location.y)) clicks=\(e.getIntegerValueField(.mouseEventClickState))" }
        print("EVENT type=\(t.rawValue) flags=\(e.flags.rawValue & 0xff0000) \(text)")
    }
    var allowed = false
    link.macControl.probe = { $0(allowed) }
    let real = MacControl(preview: false) { m, _ in print("REAL", m["allowed"] ?? "-") }
    link.onLog = { text, _, isError in print(isError ? "ERROR" : "LOG", text) }

    link.cable.port = { [server = link.server!] in $0 == "link" ? server.port : $0 == "echo" ? UInt16(ProcessInfo.processInfo.environment["ECHO_PORT"] ?? "") : nil }
    link.bluetooth.port = { [server = link.server!] in $0 == "link" || $0 == "photos" ? server.port : nil }
    link.cable.token = { $0 == Cable.hash(ofToken: "secret") ? "secret" : nil }

    // Not for real: a locked Mac can't do the rest of the tests. "lock-real" does it.
    var locked = false
    func pretend(_ on: Bool) {
        locked = on
        DistributedNotificationCenter.default().post(name: Notification.Name(on ? "com.apple.screenIsLocked" : "com.apple.screenIsUnlocked"), object: nil)
    }
    link.isLocked = { locked }
    link.lockMac = { pretend(true) }

    MacApps.find = { _ in nil } // whatever is on this Mac
    link.openApp = { app, page, done in
        print("OPEN app", app.lastPathComponent, page?.absoluteString ?? "-")
        done(app.lastPathComponent != "Broken.app")
    }
    link.openPage = { print("OPEN", $1 ? "browser" : "any", $0.absoluteString) }

    @MainActor func run(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "invite": link.server!.invite(phoneID: parts[1], deviceID: "device")
        case "send": link.send([URL(fileURLWithPath: parts[1])], to: link.phones[0])
        case "inbox": link.setInbox(parts.count > 1 ? URL(fileURLWithPath: parts[1], isDirectory: true) : nil)
        case "ring": link.toggleRinging(link.phones[0])
        case "open": link.storage.open(link.phones[0])
        case "eject": link.storage.eject(link.phones[0].id)
        case "automatic": link.storage.automatic = parts[1] == "on"
        case "menu":
            let m = NSMenu()
            menu.fill(m)
            // A phone's card reads as its heading and then its buttons.
            print("MENU", m.items.flatMap { item -> [String] in
                if item.isSeparatorItem { return ["-"] }
                if let card = item.view as? FirstClickHostingView<PhoneCard> {
                    return ["\(item.title) (off)"] + card.rootView.actions.map { $0.title + ($0.enabled ? "" : " (off)") }
                }
                return [item.title + (item.isEnabled ? "" : " (off)")]
            }.joined(separator: "|"))
        case "menu-off": menu.set(parts[1], on: false)
        case "menu-up": menu.move(parts[1], by: -1)
        case "gmail": link.gmailOpening = GmailOpening(rawValue: parts[1])!
        case "gmail-server": GmailLookup.server = ("127.0.0.1", UInt16(parts[1])!, false)
        case "gmail-connect":
            let p = parts[1].split(separator: " ", maxSplits: 1).map(String.init)
            Task { print("GMAIL", await link.connectGmail(p[0], password: p[1]) ?? "connected") }
        case "gmail-state": print("GMAIL-STATE", link.gmailTrouble.map { "\($0.key)=\($0.value.rawValue)" }.sorted().joined(separator: ","), "others", link.otherGmail.joined(separator: ","))
        case "gmail-disconnect": link.disconnectGmail(parts[1])
        case "mac-app": MacApps.find = { [id = parts[1]] in id.hasPrefix($0 + "=") ? URL(fileURLWithPath: "/Applications/" + id.dropFirst($0.count + 1)) : nil }
        case "twins": link.hidesTwins = parts[1] == "on"
        case "twins-state": print("TWINS sees=\(link.canSeeTwins) hidden=\(link.hiddenTwins)")
        case "native": // as another app on this Mac would show it
            if let h = try? JSONSerialization.jsonObject(with: Data(parts[1].utf8)) as? [String: Any], let note = PhoneNote(LinkMessage(h)), let phone = link.phones.first {
                link.notifier.show(note, from: phone, severalPhones: false)
            }
        case "icons": link.ownIcons = parts[1] == "on"
        case "opens": link.noteOpening = NoteOpening(rawValue: parts[1])!
        case "click":
            let header = try! JSONSerialization.jsonObject(with: Data(parts[1].utf8)) as! [String: Any]
            link.open(PhoneNote(LinkMessage(header))!.link, from: link.phones[0].id)
        case "app":
            let p = parts[1].split(separator: " ")
            link.setApp(String(p[0]), p[1] == "on", on: link.phones[0])
        case "apps": link.setAllApps(parts[1] == "on", on: link.phones[0])
        case "mac-notes": link.macNotes.isOn = parts[1] == "on"
        case "mac-notes-state": print("MACNOTES", link.macNotes.state)
        case "apps-state":
            print("APPS", (link.apps[link.phones[0].id] ?? []).map { "\($0.id)=\($0.on)" }.joined(separator: ","), link.mutedApps.count)
        case "alarms": link.alarms.isOn = parts[1] == "on"
        case "signals": print("SIGNALS follows=\(NativeBanners.isAllowed) vibrates=\(link.alarms.signals.canVibrate)")
        case "sound": link.alarms.signals.repeats = parts[1] == "again"; link.alarms.signals.sound = parts[1] == "none" ? "" : "Tink"
        case "glass": link.alarms.glass = GlassKind(rawValue: parts[1])!
        case "clock": link.alarms.clock = AlarmTime(rawValue: parts[1])!; print("CLOCK", link.alarms.shown.first?.text(link.alarms.clock) ?? "-")
        case "stay": link.alarms.stay = Int(parts[1])!
        case "snooze-for": link.alarms.minutes = Int(parts[1])!
        case "alarm":
            if let a = link.alarms.shown.first, parts[1] == "swipe" { link.alarms.hide?(a.key); link.alarms.left(a.key) }
            else if let a = link.alarms.shown.first { parts[1] == "snooze" ? link.alarms.snooze(a.id, on: a.phoneID) : link.alarms.dismiss(a.id, on: a.phoneID) }
        case "alarms-state": print("ALARMS", link.alarms.shown.map { "\($0.title)\($0.stuck ? "!" : "")" }.joined(separator: ","))
        case "control": allowed = parts[1] == "yes"
        case "control-real":
            // On its own, against macOS itself.
            let before = CGEvent(source: nil)!.location
            print("PREFLIGHT", CGPreflightPostEventAccess(), AXIsProcessTrusted())
            real.handle(LinkMessage(["t": "control-start"]), from: link.phones[0])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated {
                    real.handle(LinkMessage(["t": "input", "k": "move", "x": 40, "y": 30]), from: link.phones[0])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        let after = CGEvent(source: nil)!.location
                        print("MOVED", Int(after.x - before.x), Int(after.y - before.y))
                    }
                }
            }
        case "touch": link.phoneControl.start(link.phones[0])
        case "capture": print("CAPTURE", link.phoneControl.state, NSApp.isActive)
        case "release": link.phoneControl.letGo(); print("CAPTURE", link.phoneControl.state)
        case "event":
            let w = NSApp.windows.first { $0.isVisible && $0.title.hasPrefix("Control ") }
            @MainActor func key(_ code: UInt16, _ s: String, _ plain: String, _ flags: NSEvent.ModifierFlags = []) {
                NSApp.postEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: w?.windowNumber ?? 0,
                                                 context: nil, characters: s, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code)!, atStart: false)
            }
            @MainActor func mouse(_ type: NSEvent.EventType) {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0, windowNumber: w?.windowNumber ?? 0,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
            }
            switch parts[1] {
            case "move":
                let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left)!
                e.setIntegerValueField(.mouseEventDeltaX, value: 7); e.setIntegerValueField(.mouseEventDeltaY, value: -3)
                NSApp.postEvent(NSEvent(cgEvent: e)!, atStart: false)
            case "click": mouse(.leftMouseDown); mouse(.leftMouseUp)
            case "right": mouse(.rightMouseDown); mouse(.rightMouseUp)
            case "text": key(0, "a", "a"); key(36, "\r", "\r"); key(53, "\u{1b}", "\u{1b}"); key(4, "h", "h", .command)
            default: break
            }
        case "screen": link.phoneScreen.start(link.phones[0])
        case "screen-state": print("SCREEN", link.phoneScreen.state, link.phoneScreen.canControl, link.phoneScreen.pictures, Int(link.phoneScreen.size.width))
        case "screen-close": link.phoneScreen.stop()
        case "mirror": link.phoneScreen.start(link.phones[0], mirroring: true)
        case "mirror-state": print("MIRROR", link.phoneScreen.state, link.phoneScreen.isMirroring, link.phoneScreen.pictures, Int(link.phoneScreen.size.width), link.phoneScreen.fingersSeen)
        case "dex":
            AppDefaults.store.set(false, forKey: "dexFullScreen")
            link.dexScreen.start(link.phones.first { $0.name == parts[1] } ?? LinkedPhone(id: "dex", name: parts[1], key: Data(), pairedAt: Date(), deviceID: ""))
        case "dex-wireless": link.dexScreen.wireless = parts[1] == "on"
        case "dex-cabled": link.dexScreen.cabled(link.phones[0], serial: parts[1])
        case "dex-state": print("DEX", link.dexScreen.state, link.dexScreen.pictures, Int(link.dexScreen.size.width), link.dexScreen.way,
                                link.dexScreen.isLocked ? "locked" : "open", link.dexScreen.isControlling ? "controls" : "free")
        case "dex-close": link.dexScreen.stop()
        case "dex-event":
            let w = NSApp.windows.first { $0.isVisible && $0.title.hasPrefix("DeX on ") }
            @MainActor func key(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
                NSApp.postEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: w?.windowNumber ?? 0, context: nil,
                                                 characters: type == .flagsChanged ? "" : "c", charactersIgnoringModifiers: type == .flagsChanged ? "" : "c",
                                                 isARepeat: false, keyCode: code)!, atStart: false)
            }
            switch parts[1] {
            case "copy": key(.flagsChanged, 55, .command); key(.keyDown, 8, .command); key(.flagsChanged, 55)
            case "click":
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSApp.postEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0, windowNumber: w?.windowNumber ?? 0,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                }
            case "release": key(.keyDown, 53, .command)
            case "release-both": key(.flagsChanged, 59, [.control, .command])
            default: break
            }
        case "busy": busy.show(parts[1] == "on")
        case "displays": // where they are, and what their pixels are
            print("DISPLAYS", ExtraDisplay.active().map { id in
                let b = CGDisplayBounds(id), m = CGDisplayCopyDisplayMode(id)
                return "\(Int(b.minX)),\(Int(b.minY)),\(Int(b.width))x\(Int(b.height))@\(m?.pixelWidth ?? 0)x\(m?.pixelHeight ?? 0)"
            }.joined(separator: " "))
        case "paint": // a window that fills the display with this width in points
            guard let screen = NSScreen.screens.first(where: { Int($0.frame.width) == Int(parts[1]) }) else { return print("PAINTED no") }
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isReleasedWhenClosed = false
            w.backgroundColor = .red
            w.orderFrontRegardless()
            painted?.orderOut(nil)
            painted = w
            print("PAINTED yes")
        case "may-capture": print("MAYCAPTURE", CGPreflightScreenCaptureAccess())
        case "files": print("FILES", link.macFiles.state); if parts.count > 1 { link.macFiles.decide(parts[1] == "on") }
        case "versions": print("VERSIONS", (NSFileVersion.otherVersionsOfItem(at: URL(fileURLWithPath: parts[1])) ?? []).map { (try? String(contentsOf: $0.url, encoding: .utf8)) ?? "-" })
        case "media": // what this Mac thinks is playing, on both sides
            func say(_ t: MediaTrack?) -> String { t.map { "\($0.title)/\($0.playing ? "playing" : "paused")/\(Int($0.position()))/\($0.picture?.count ?? 0)" } ?? "-" }
            print("MEDIA mac=\(say(link.macMedia.track)) phone=\(say(link.phoneMedia.shown?.track)) broken=\(link.macMedia.isBroken)")
        case "media-tell": link.phoneMedia.tell(MediaCommand(rawValue: parts[1])!)
        case "media-mac": link.macMedia.isOn = parts[1] == "on"
        case "media-phone": link.phoneMedia.isOn = parts[1] == "on"
        case "media-system": link.phoneMedia.inSystem = parts[1] == "on"
        case "cable": // the stand-in phone listens on this port, as if that were the cable
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(parts[1])!, using: .tcp)
            c.start(queue: .global())
            link.cable.use(test: StreamCarrier(c))
        case "near":
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(parts[1])!, using: .tcp)
            c.start(queue: .global())
            link.bluetooth.use(StreamCarrier(c))
        case "slow":
            let answer: LinkModel.SlowAnswer = parts[1] == "send" ? .send : parts[1] == "wait" ? .wait : .cancel
            link.askSlow = { files, size, _ in print("ASKED", files.count, size, Bluetooth.time(for: size)); return answer }
        case "anyway": link.transfers.filter(link.waitsForWifi).forEach(link.sendAnyway)
        case "screen-look": Task { print("SCREEN", await ScreenPermission.look(for: nil)) }
        case "screen-asks": Task { print("SCREEN", await ScreenPermission.set(asks: parts[1] == "yes", on: "R5CX")) }
        case "cable-state": print("CABLE", link.cable.serials)
        case "cable-usb": print("USB", AndroidUSB.phones())
        case "calendar":
            let words = parts[1].split(separator: " ", maxSplits: 2).map(String.init)
            switch words[0] {
            case "put": calendars.put(words[2], CalTime.day(of: Date()) + Int64(words[1])! * 3_600_000)
            case "on": link.calendars.isOn = true
            case "merge": link.calendars.merge()
            case "check": link.calendars.check()
            case "every": link.calendars.every = TimeInterval(words[1])!
            case "wake": NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
            default: print("CALENDAR", "\(link.calendars.state)".prefix(while: { $0 != "(" }), calendars.titles.joined(separator: ","), link.calendars.plan.reviews.count,
                           calendars.list.map(\.name).joined(separator: ","))
            }
        case "macbattery":
            let words = parts[1].split(separator: " ").compactMap { Int($0) }
            link.macPowerChanged(MacBattery.Level(percent: words[0], charging: words[1] == 1))
        case "unlock": pretend(false)
        case "lock-real":
            MacLock.lock()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { print("LOCKED", MacLock.isLocked) }
        case "forget": link.deviceRemoved("device")
        case "state":
            print("STATE port=\(link.server!.port ?? 0) phones=\(link.phones.count) online=\(link.online.count)",
                  "battery=\(link.battery.values.first.map { "\($0.percent),\($0.charging)" } ?? "-") ringing=\(link.ringing.count)",
                  "storage=\(link.storage.states.values.first.map { "\($0)" } ?? "-")")
        default: break
        }
    }
    link.batteryAlerted = { print("ALERT", $0 == .low ? "low" : "high", $1) }
    Thread.detachNewThread {
        while let line = readLine() { DispatchQueue.main.async { MainActor.assumeIsolated { run(line) } } }
        exit(0)
    }
}
app.run()
