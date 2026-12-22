import ActivityKit
import AppIntents
import Foundation

struct NowPlaying: ActivityAttributes {
    /// All of it together has to stay under 4 KB.
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var app: String
        var playing: Bool
        /// Where it is now, and when "now" was.
        var position: Double
        var at: Date
        var duration: Double?
        var rate: Double
        var can: [String]
        /// A tiny JPEG.
        var picture: Data?

        /// From where to where the progress bar runs by itself, while it plays.
        var span: ClosedRange<Date>? {
            guard let duration, duration > 0, rate > 0 else { return nil }
            let start = at.addingTimeInterval(-position / rate)
            return start...start.addingTimeInterval(duration / rate)
        }
    }
}

/// A button in the Live Activity. macOS runs it in the app, not in the extension.
struct MediaButtonIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Control the phone's media"
    static let isDiscoverable = false

    @Parameter(title: "Command") var command: String

    init() {}
    init(_ command: String) { self.command = command }

    func perform() async throws -> some IntentResult {
        Clicks.save(command)
        return .result()
    }
}

/// Hands clicks to DroidDrop, in the folder this app is in (MediaActivity.swift).
enum Clicks {
    static var folder: URL { Bundle.main.bundleURL.deletingLastPathComponent() }

    static func save(_ command: String) {
        let file = folder.appendingPathComponent("do/\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString).json")
        try? JSONSerialization.data(withJSONObject: ["do": command]).write(to: file, options: .atomic)
        tell()
    }

    static func tell() {
        DistributedNotificationCenter.default().postNotificationName(.init("com.photosync.nowplaying.said"), object: nil, userInfo: nil, deliverImmediately: true)
    }
}
