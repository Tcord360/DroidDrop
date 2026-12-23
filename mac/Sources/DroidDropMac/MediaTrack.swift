import AppKit
import CryptoKit

/// What a player can be told to do. The raw values go over the network.
enum MediaCommand: String, CaseIterable {
    case play, pause, next, previous, seek
}

/// Something that plays, or is paused, on the Mac or on a phone.
struct MediaTrack: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    /// The app's name, and its id there: a bundle id on the Mac, a package on the phone.
    var app = ""
    var package = ""
    var playing = false
    /// Seconds from the start at the moment `at`.
    var position: Double = 0
    var at = Date()
    /// Nil for live streams and when the player doesn't say.
    var duration: Double?
    var rate: Double = 1
    var can: Set<MediaCommand> = []
    /// The picture as a small JPEG, and a name for it that changes when the picture does.
    var art = ""
    var picture: Data?

    func position(at now: Date = Date()) -> Double {
        let p = playing ? position + now.timeIntervalSince(at) * rate : position
        return max(0, min(p, duration ?? .greatestFiniteMagnitude))
    }

    /// Whether the other side would see a difference, apart from the time going by.
    func looksLike(_ other: MediaTrack) -> Bool {
        var a = self, b = other
        a.position = 0; b.position = 0
        a.at = .distantPast; b.at = .distantPast
        return a == b && abs(position() - other.position()) < 1.5
    }

    /// `withPicture` is false when the other side has it already.
    func message(withPicture: Bool) -> LinkMessage {
        var m: [String: Any] = ["t": "media", "on": true, "title": String(title.prefix(300)), "artist": String(artist.prefix(300)),
                                "album": String(album.prefix(300)), "app": app, "pkg": package, "playing": playing,
                                "pos": Int(position() * 1000), "rate": rate, "can": can.map(\.rawValue).sorted(), "art": art]
        if let duration { m["dur"] = Int(duration * 1000) }
        return LinkMessage(m, payload: withPicture ? picture ?? Data() : Data())
    }

    init() {}

    /// Nil when the message says that nothing is playing. `known` has the picture when the message only names it.
    init?(_ m: LinkMessage, known: MediaTrack?) {
        let h = m.header
        guard h["on"] as? Bool == true, let title = h["title"] as? String, !title.isEmpty else { return nil }
        self.title = title
        artist = h["artist"] as? String ?? ""
        album = h["album"] as? String ?? ""
        app = h["app"] as? String ?? ""
        package = h["pkg"] as? String ?? ""
        playing = h["playing"] as? Bool ?? false
        position = max(0, Self.number(h["pos"]) ?? 0) / 1000
        duration = Self.number(h["dur"]).flatMap { $0 > 0 ? $0 / 1000 : nil }
        rate = Self.number(h["rate"]).flatMap { $0 > 0 && $0 <= 16 ? $0 : nil } ?? 1
        can = Set((h["can"] as? [String] ?? []).compactMap(MediaCommand.init))
        art = h["art"] as? String ?? ""
        if !m.payload.isEmpty { picture = m.payload } else if !art.isEmpty, known?.art == art { picture = known?.picture }
    }

    static func number(_ value: Any?) -> Double? {
        guard let n = (value as? NSNumber)?.doubleValue, n.isFinite else { return nil }
        return n
    }
}

enum MediaPicture {
    /// A JPEG of at most `side` pixels, to send to a phone or keep in a Live Activity.
    static func small(_ data: Data, side: Int, quality: Double = 0.8) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    static func name(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
