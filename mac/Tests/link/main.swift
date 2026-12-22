// Runs the Mac's end of Phone and Mac by itself, for link_test.py. Commands come in on standard
// input: "send <path>", "ring", "invite <phone id>", "forget", "open", "eject", "automatic on", "menu".
// It accepts every pairing request.

import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
setenv("PHOTOSYNC_LINK_ACCEPT", "1", 1)
if CommandLine.arguments[1] == "--eject" {
    try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: CommandLine.arguments[2]))
    print("ejected it")
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

MainActor.assumeIsolated {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    AppDefaults.store = UserDefaults(suiteName: "dropdroid.linktest")!
    AppDefaults.store.removePersistentDomain(forName: "dropdroid.linktest")
    let link = LinkModel(preview: false, macName: "Test Mac", folder: folder)
    let menu = PhoneMenu(link: link, preview: false)
    link.onLog = { text, _, isError in print(isError ? "ERROR" : "LOG", text) }

    @MainActor func run(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "invite": link.server!.invite(phoneID: parts[1], deviceID: "device")
        case "send": link.send([URL(fileURLWithPath: parts[1])], to: link.phones[0])
        case "ring": link.toggleRinging(link.phones[0])
        case "open": link.storage.open(link.phones[0])
        case "eject": link.storage.eject(link.phones[0].id)
        case "automatic": link.storage.automatic = parts[1] == "on"
        case "menu":
            let m = NSMenu()
            menu.fill(m)
            print("MENU", m.items.map { $0.isSeparatorItem ? "-" : $0.title + ($0.isEnabled ? "" : " (off)") }.joined(separator: "|"))
        case "menu-off": menu.set(parts[1], on: false)
        case "menu-up": menu.move(parts[1], by: -1)
        case "forget": link.deviceRemoved("device")
        case "state":
            print("STATE port=\(link.server!.port ?? 0) phones=\(link.phones.count) online=\(link.online.count)",
                  "battery=\(link.battery.values.first.map { "\($0.percent),\($0.charging)" } ?? "-") ringing=\(link.ringing.count)",
                  "storage=\(link.storage.states.values.first.map { "\($0)" } ?? "-")")
        default: break
        }
    }
    Thread.detachNewThread {
        while let line = readLine() { DispatchQueue.main.async { MainActor.assumeIsolated { run(line) } } }
        exit(0)
    }
}
app.run()
