// Runs clipboard sync by itself, for clip_test.py, with the real clipboard. It accepts every
// pairing request; SIGUSR1 turns it off and on, like the switch in Settings.

import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
signal(SIGUSR1, SIG_IGN)
let flip = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)

MainActor.assumeIsolated {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let defaults = UserDefaults(suiteName: "droiddrop.cliptest")!
    defaults.removePersistentDomain(forName: "droiddrop.cliptest")
    let sync = ClipSync(defaults: defaults, folder: folder)
    sync.startOrStop()
    sync.startPairing()
    flip.setEventHandler {
        MainActor.assumeIsolated {
            sync.isOn.toggle()
            print(sync.isOn ? "ON" : "OFF")
        }
    }
    flip.resume()
    var lastEvent = ""
    let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
        MainActor.assumeIsolated {
            if let request = sync.pairRequest {
                print("CODE \(request.code)")
                sync.answerPairing(accept: true)
            }
            if sync.lastEvent != lastEvent { lastEvent = sync.lastEvent; print("EVENT \(lastEvent)") }
        }
    }
    RunLoop.main.add(timer, forMode: .common)
}
app.run()
