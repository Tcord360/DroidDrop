import AVFoundation
import XCTest
@testable import DroidDropMac

final class VibrationPatternTests: XCTestCase {
    private let rate = 8000.0

    /// Bells: each starts at its time, as loud as said, and fades.
    private func bells(_ hits: [(at: Double, loud: Double)], seconds: Double) -> [Float] {
        var sound = [Float](repeating: 0, count: Int(seconds * rate))
        for hit in hits {
            for i in Int(hit.at * rate)..<sound.count {
                let t = Double(i) / rate - hit.at
                sound[i] += Float(hit.loud * 0.5 * exp(-8 * t) * sin(2 * Double.pi * 800 * t))
            }
        }
        return sound
    }

    func testATapForEachBellAsStrongAsItIsLoud() throws {
        let sound = bells([(0.2, 1), (0.6, 0.5), (0.8, 0.2), (1.4, 1)], seconds: 2)
        let expected: [VibrationTap] = [.init(at: 200), .init(at: 600, strength: .medium), .init(at: 800, strength: .light), .init(at: 1400)]
        XCTAssertEqual(SoundRhythm.taps(in: sound, rate: rate), expected)

        // The same from a file, in stereo.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sound.count))!
        buffer.frameLength = buffer.frameCapacity
        for i in sound.indices { buffer.floatChannelData![0][i] = sound[i]; buffer.floatChannelData![1][i] = sound[i] }
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        XCTAssertEqual(SoundRhythm.taps(of: file), expected)
    }

    func testNothingInSilenceOrInAFileThatIsNoSound() {
        XCTAssertEqual(SoundRhythm.taps(in: [Float](repeating: 0, count: 8000), rate: rate), [])
        XCTAssertEqual(SoundRhythm.taps(of: URL(fileURLWithPath: "/etc/hosts")), [])
    }

    @MainActor func testEverySoundOfMacOSHasAPattern() {
        for name in AlarmSignals.names {
            let taps = SoundRhythm.taps(of: URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff"))
            XCTAssertFalse(taps.isEmpty, name)
            print("PATTERN \(name): \(taps.map { "\($0.at)\($0.strength.key)" }.joined(separator: " "))")
        }
    }

    func testKeepsPatternsFromBeforeThereWereStrengths() {
        XCTAssertEqual(VibrationTap.read([0, 160]), [.init(at: 0), .init(at: 160)])
        let taps: [VibrationTap] = [.init(at: 0, strength: .light), .init(at: 90, strength: .medium)]
        XCTAssertEqual(VibrationTap.read(VibrationTap.saved(taps)), taps)
        XCTAssertEqual(VibrationTap.read(nil), [])
    }
}
