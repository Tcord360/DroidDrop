import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What an alarm does besides showing: a sound, and taps of the trackpad.
@MainActor
final class AlarmSignals: ObservableObject {
    /// A sound of macOS by its name, the path of the person's own, or empty for none.
    @Published var sound: String { didSet { save(sound, "phoneAlarmSound") } }
    /// Until the alarm leaves the screen, instead of once.
    @Published var repeats: Bool { didSet { save(repeats, "phoneAlarmSoundRepeats") } }
    @Published var vibrates: Bool { didSet { save(vibrates, "phoneAlarmVibrates") } }
    @Published var pattern: [VibrationTap] { didSet { save(VibrationTap.saved(pattern), "phoneAlarmPattern") } }
    static let patterns: [(name: String, taps: [VibrationTap])] = [
        ("Heartbeat", VibrationTap.list([0, 160, 900, 1060])), ("Steady", VibrationTap.list([0, 400, 800, 1200])), ("Rapid", VibrationTap.list([0, 90, 180, 270, 360, 450])),
        ("Phone", VibrationTap.list([0, 60, 120, 180, 240, 300, 700, 760, 820, 880, 940, 1000])), ("S O S", VibrationTap.list([0, 150, 300, 650, 950, 1250, 1600, 1750, 1900])),
    ]
    let canVibrate: Bool
    private let isPreview: Bool
    private var player: Process?
    private var round = 0

    init(preview: Bool) {
        isPreview = preview
        canVibrate = preview || TrackpadVibration.isPossible
        let d = AppDefaults.store
        sound = d.string(forKey: "phoneAlarmSound") ?? "Glass"
        repeats = d.bool(forKey: "phoneAlarmSoundRepeats")
        vibrates = d.bool(forKey: "phoneAlarmVibrates")
        let saved = VibrationTap.read(d.array(forKey: "phoneAlarmPattern"))
        pattern = saved.isEmpty ? Self.patterns[0].taps : saved
    }

    private func save(_ value: Any, _ key: String) { if !isPreview { AppDefaults.store.set(value, forKey: key) } }

    static let names: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? [])
        .filter { $0.hasSuffix(".aiff") }.map { String($0.dropLast(5)) }.sorted()

    /// What sounds when an alarm rings.
    var file: URL? {
        if sound.isEmpty { return nil }
        let own = URL(fileURLWithPath: sound.hasPrefix("/") ? sound : "/System/Library/Sounds/\(sound).aiff")
        // One that was moved or thrown away: an alarm shouldn't become silent because of that.
        return FileManager.default.isReadableFile(atPath: own.path) ? own : URL(fileURLWithPath: "/System/Library/Sounds/Glass.aiff")
    }

    func start() {
        stop()
        play(again: repeats)
        if vibrates { TrackpadVibration.shared.play(pattern, again: true) }
    }

    func stop() {
        round += 1
        player?.terminate()
        player = nil
        TrackpadVibration.shared.stop()
    }

    /// To hear or feel what was chosen.
    func trySound() { stop(); play(again: false) }
    func tryPattern() { stop(); TrackpadVibration.shared.play(pattern, again: false) }

    /// In a program of its own: macOS's sound can keep an app waiting, and it reads any kind of sound file.
    private func play(again: Bool) {
        guard let file else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        p.arguments = [file.path]
        let mine = round
        p.terminationHandler = { [weak self] ended in
            let worked = ended.terminationStatus == 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated {
                    guard let self, self.round == mine else { return }
                    self.player = nil
                    if again && worked { self.play(again: true) }
                }
            }
        }
        if (try? p.run()) != nil { player = p }
    }
}

struct AlarmSignalSettings: View {
    @ObservedObject var signals: AlarmSignals
    @State private var recording: Recording?
    @State private var silent = false
    private struct Recording: Identifiable { let id = UUID(); var title = "Tap your pattern"; var taps: [VibrationTap] = [] }
    private var ownName: String? { signals.sound.hasPrefix("/") ? URL(fileURLWithPath: signals.sound).deletingPathExtension().lastPathComponent : nil }

    var body: some View {
        Section {
            HStack {
                Picker("Alarm sound", selection: Binding(get: { signals.sound }, set: { $0 == "choose" ? choose() : pick($0) })) {
                    Text("None").tag("")
                    Divider()
                    ForEach(AlarmSignals.names, id: \.self) { Text($0).tag($0) }
                    Divider()
                    if let ownName { Text(ownName).tag(signals.sound) }
                    Text("Choose a File…").tag("choose")
                }
                Button { signals.trySound() } label: { Image(systemName: "play.fill") }
                    .disabled(signals.sound.isEmpty).accessibilityLabel("Play the sound")
            }
            Toggle("Repeat the sound while the alarm is on screen", isOn: $signals.repeats).disabled(signals.sound.isEmpty)
            if signals.canVibrate {
                Toggle(isOn: $signals.vibrates) {
                    Text("Vibrate the trackpad")
                    Text("For as long as the alarm is on screen.")
                }
                HStack {
                    Picker("Pattern", selection: Binding(get: { signals.pattern }, set: { signals.pattern = $0; signals.tryPattern() })) {
                        ForEach(AlarmSignals.patterns, id: \.name) { Text($0.name).tag($0.taps) }
                        if !AlarmSignals.patterns.contains(where: { $0.taps == signals.pattern }) { Text("Your own").tag(signals.pattern) }
                    }
                    Button { signals.tryPattern() } label: { Image(systemName: "play.fill") }.accessibilityLabel("Try the pattern")
                    Button("Record…") { signals.stop(); recording = Recording() }
                    Menu("From Sound") {
                        Button("The Alarm Sound") { if let file = signals.file { make(from: file) } }.disabled(signals.sound.isEmpty)
                        Button("Choose a File…") { if let file = askFile("Choose a sound to make a pattern from.") { make(from: file) } }
                    }
                    .fixedSize()
                }
                .disabled(!signals.vibrates)
            }
        }
        .sheet(item: $recording) { r in
            PatternRecorder(title: r.title, taps: r.taps) { taps in
                recording = nil
                signals.stop()
                if let taps { signals.pattern = taps }
            }
        }
        .alert("No pattern found in that sound", isPresented: $silent) {} message: { Text("Try another one, or record your own.") }
    }

    private func pick(_ sound: String) { signals.sound = sound; signals.trySound() }

    private func choose() { if let file = askFile("Choose a sound for alarms.") { pick(file.path) } }

    /// To look at, try and change before it's saved.
    private func make(from file: URL) {
        signals.stop()
        Task {
            let taps = await Task.detached { SoundRhythm.taps(of: file) }.value
            if taps.isEmpty { silent = true } else { recording = Recording(title: "From \(file.deletingPathExtension().lastPathComponent)", taps: taps) }
        }
    }

    private func askFile(_ message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }
}
