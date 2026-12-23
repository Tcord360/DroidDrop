import AppKit
import AVFoundation
import SwiftUI

/// One tap of the trackpad.
struct VibrationTap: Hashable, Sendable {
    /// The strengths that a trackpad has; there's nothing in between.
    enum Strength: Int, CaseIterable, Sendable {
        case light = 1, medium, strong
        var name: String { self == .light ? "Light" : self == .medium ? "Medium" : "Strong" }
        var key: String { self == .light ? "A" : self == .medium ? "S" : "D" }
        /// macOS's number for it.
        var actuation: Int32 { self == .light ? 3 : self == .medium ? 4 : 6 }
    }

    /// Milliseconds from the start.
    var at: Int
    var strength = Strength.strong

    static func list(_ times: [Int]) -> [VibrationTap] { times.map { VibrationTap(at: $0) } }

    /// As it's kept in the settings. Before there were strengths, it was only the times.
    static func read(_ saved: Any?) -> [VibrationTap] {
        if let times = saved as? [Int] { return list(times) }
        return (saved as? [[Int]] ?? []).compactMap { t in
            t.count == 2 ? Strength(rawValue: t[1]).map { VibrationTap(at: t[0], strength: $0) } : nil
        }
    }
    static func saved(_ taps: [VibrationTap]) -> [[Int]] { taps.map { [$0.at, $0.strength.rawValue] } }
}

/// Finds the rhythm of a sound: a tap wherever something in it starts, stronger where it's louder.
enum SoundRhythm {
    static let seconds = 15.0
    static let most = 60

    /// Only its first 15 seconds. Empty when it can't be read or has no sound in it.
    static func taps(of file: URL) -> [VibrationTap] {
        guard let audio = try? AVAudioFile(forReading: file) else { return [] }
        let rate = audio.processingFormat.sampleRate
        let wanted = AVAudioFrameCount(min(Double(audio.length), seconds * rate))
        guard wanted > 0, let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: wanted),
              (try? audio.read(into: buffer, frameCount: wanted)) != nil, let channels = buffer.floatChannelData else { return [] }
        var mono = [Float](repeating: 0, count: Int(buffer.frameLength))
        for c in 0..<Int(audio.processingFormat.channelCount) {
            for i in mono.indices { mono[i] += channels[c][i * buffer.stride] }
        }
        return taps(in: mono, rate: rate)
    }

    static func taps(in sound: [Float], rate: Double) -> [VibrationTap] {
        let step = max(1, Int(rate / 100)), count = sound.count / step
        guard count > 1 else { return [] }
        // How loud the low and the high part are, every 10 ms: a drum under a melody counts too.
        var low = [Double](repeating: 0, count: count), high = low
        var slow = 0.0
        let k = 1 - exp(-2 * Double.pi * 200 / rate)
        for i in 0..<count {
            var l = 0.0, h = 0.0
            for j in i * step..<(i + 1) * step {
                let s = Double(sound[j])
                slow += k * (s - slow)
                l += slow * slow
                h += (s - slow) * (s - slow)
            }
            low[i] = (l / Double(step)).squareRoot()
            high[i] = (h / Double(step)).squareRoot()
        }
        let top = max(low.max()!, high.max()!)
        guard top > 0.001 else { return [] }
        func level(_ v: Double) -> Double { log1p(50 * v / top) }
        var rise = [Double](repeating: 0, count: count)
        for part in [low, high] {
            for i in 0..<count {
                let before = part[max(0, i - 3)..<i].max() ?? 0
                rise[i] += max(0, level(part[i]) - level(before))
            }
        }
        var taps: [VibrationTap] = [], last = -100
        for i in 0..<count where rise[i] >= 0.25 && i - last > 10 { // the trackpad can't tap much faster
            let around = rise[max(0, i - 40)..<min(count, i + 41)]
            guard rise[i] >= rise[max(0, i - 3)..<min(count, i + 4)].max()!, rise[i] >= 2 * around.reduce(0, +) / Double(around.count) else { continue }
            let loud = (i..<min(count, i + 6)).map { hypot(low[$0], high[$0]) }.max()! / top
            taps.append(VibrationTap(at: i * 10, strength: loud < 0.35 ? .light : loud < 0.7 ? .medium : .strong))
            last = i
            if taps.count == most { break }
        }
        return taps
    }
}

/// Where the person taps a rhythm, with a key for each strength, or looks at one that was made from a sound.
struct PatternRecorder: View {
    let title: String
    let done: ([VibrationTap]?) -> Void
    @State private var taps: [VibrationTap]
    /// When the first tap was. After a preview, or with a ready-made pattern, new taps go on where it ends.
    @State private var start: Date?
    @State private var keys: Any?
    private static let most = 100

    init(title: String = "Tap your pattern", taps: [VibrationTap] = [], done: @escaping ([VibrationTap]?) -> Void) {
        self.title = title
        self.done = done
        _taps = State(initialValue: taps)
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.headline)
            Text("Press A, S and D in the rhythm you want, or click. Each has its own strength.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(VibrationTap.Strength.allCases, id: \.self) { s in
                    Button { tap(s) } label: {
                        VStack(spacing: 4) {
                            Text(s.key).font(.title2.weight(.semibold))
                            Text(s.name).font(.callout)
                        }
                        .frame(maxWidth: .infinity).frame(height: 76)
                        .background(color(s).opacity(0.2), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            layers
            HStack {
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start Over") { TrackpadVibration.shared.stop(); taps = []; start = nil }.disabled(taps.isEmpty)
                Button { start = nil; TrackpadVibration.shared.play(taps, again: false) } label: { Label("Preview", systemImage: "play.fill") }
                    .disabled(taps.isEmpty)
                Button("Save") { done(taps) }.keyboardShortcut(.defaultAction).disabled(taps.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear(perform: listen)
        .onDisappear {
            if let keys { NSEvent.removeMonitor(keys) }
            keys = nil
        }
    }

    private func color(_ s: VibrationTap.Strength) -> Color { s == .light ? .teal : s == .medium ? .blue : .purple }

    /// A line for each strength, with its taps from left to right.
    private var layers: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(VibrationTap.Strength.allCases.reversed(), id: \.self) { s in
                HStack(spacing: 8) {
                    Text(s.name).font(.caption).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                    GeometryReader { g in
                        let length = CGFloat(max(taps.last?.at ?? 0, 2000))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.07))
                            ForEach(Array(taps.enumerated()).filter { $0.element.strength == s }, id: \.offset) { _, t in
                                Capsule().fill(color(s)).frame(width: 4).offset(x: CGFloat(t.at) / length * (g.size.width - 4))
                            }
                        }
                    }
                    .frame(height: 14)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(taps.count == 1 ? "1 tap" : "\(taps.count) taps")
    }

    private func tap(_ s: VibrationTap.Strength) {
        guard taps.count < Self.most else { return }
        let now = Date()
        let began = start ?? now.addingTimeInterval(-Double(taps.last.map { $0.at + 300 } ?? 0) / 1000)
        start = began
        taps.append(VibrationTap(at: Int(now.timeIntervalSince(began) * 1000), strength: s))
        TrackpadVibration.shared.play([VibrationTap(at: 0, strength: s)], again: false)
    }

    private func listen() {
        guard keys == nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.modifierFlags.isDisjoint(with: [.command, .control, .option]), let c = e.charactersIgnoringModifiers?.uppercased(),
                  let s = VibrationTap.Strength.allCases.first(where: { $0.key == c }) else { return e }
            let isHeld = e.isARepeat
            MainActor.assumeIsolated { if !isHeld { tap(s) } }
            return nil
        }
    }
}
