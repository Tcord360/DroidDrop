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
    /// Taps in milliseconds from the first one.
    @Published var pattern: [Int] { didSet { save(pattern, "phoneAlarmPattern") } }
    static let patterns: [(name: String, taps: [Int])] = [
        ("Heartbeat", [0, 160, 900, 1060]), ("Steady", [0, 400, 800, 1200]), ("Rapid", [0, 90, 180, 270, 360, 450]),
        ("Phone", [0, 60, 120, 180, 240, 300, 700, 760, 820, 880, 940, 1000]), ("S O S", [0, 150, 300, 650, 950, 1250, 1600, 1750, 1900]),
    ]
    let canVibrate = TrackpadVibration.isPossible
    private let isPreview: Bool
    private var player: Process?
    private var round = 0

    init(preview: Bool) {
        isPreview = preview
        let d = AppDefaults.store
        sound = d.string(forKey: "phoneAlarmSound") ?? "Glass"
        repeats = d.bool(forKey: "phoneAlarmSoundRepeats")
        vibrates = d.bool(forKey: "phoneAlarmVibrates")
        let saved = d.array(forKey: "phoneAlarmPattern") as? [Int] ?? []
        pattern = saved.isEmpty ? Self.patterns[0].taps : saved
    }

    private func save(_ value: Any, _ key: String) { if !isPreview { AppDefaults.store.set(value, forKey: key) } }

    static let names: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? [])
        .filter { $0.hasSuffix(".aiff") }.map { String($0.dropLast(5)) }.sorted()

    private var file: URL? {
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
    @State private var recording = false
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
                    Button("Record…") { signals.stop(); recording = true }
                }
                .disabled(!signals.vibrates)
            }
        }
        .sheet(isPresented: $recording) { PatternRecorder { taps in recording = false; if let taps { signals.pattern = taps; signals.tryPattern() } } }
    }

    private func pick(_ sound: String) { signals.sound = sound; signals.trySound() }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a sound for alarms."
        if panel.runModal() == .OK, let url = panel.url { pick(url.path) }
    }
}

/// The person taps the rhythm.
private struct PatternRecorder: View {
    let done: ([Int]?) -> Void
    @State private var taps: [Date] = []
    static let most = 40

    static func pattern(_ taps: [Date]) -> [Int] { taps.map { Int($0.timeIntervalSince(taps[0]) * 1000) } }

    var body: some View {
        VStack(spacing: 14) {
            Text("Tap your pattern").font(.headline)
            Text("Click below, or press the space bar, in the rhythm you want.").foregroundStyle(.secondary)
            Button { if taps.count < Self.most { taps.append(Date()) } } label: {
                Text(taps.isEmpty ? "Tap here" : "\(taps.count) \(taps.count == 1 ? "tap" : "taps")")
                    .font(.title3).frame(width: 280, height: 110)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            HStack {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start Over") { taps = [] }.disabled(taps.isEmpty)
                Button("Save") { done(Self.pattern(taps)) }.disabled(taps.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}
