import Foundation

/// Finds notifications that this Mac also shows by itself, such as a chat message that comes in on both.
/// macOS doesn't share notifications between apps, so this compares with the banners on the screen, in memory only.
struct TwinNotes {
    /// One of macOS's banners, from any app.
    struct Banner: Equatable {
        var id: String
        var app: String
        var title: String
        var text: String
    }

    /// How long a banner is remembered. The phone can be later than the Mac.
    static let memory: TimeInterval = 60
    /// How long the phone's notification waits for the Mac's own.
    static let patience: TimeInterval = 3

    private var banners: [(at: Date, banner: Banner)] = []
    private var ours: [(at: Date, what: String)] = []

    /// What we show ourselves is no twin of the next one that says the same.
    mutating func shown(title: String, text: String, at now: Date = Date()) {
        ours = ours.filter { now.timeIntervalSince($0.at) < Self.memory } + [(now, Self.plain(title + text))]
    }

    /// Remembers a banner that isn't one of ours. Says whether it's new.
    mutating func saw(_ b: Banner, at now: Date = Date()) -> Bool {
        banners.removeAll { now.timeIntervalSince($0.at) >= Self.memory }
        guard !banners.contains(where: { $0.banner.id == b.id && $0.banner.text == b.text }) else { return false }
        let what = Self.plain(b.title + b.text)
        guard !ours.contains(where: { now.timeIntervalSince($0.at) < Self.memory && $0.what == what }) else { return false }
        banners.append((now, b))
        return true
    }

    func hasTwin(app: String, title: String, text: String, at now: Date = Date()) -> Bool {
        banners.contains { now.timeIntervalSince($0.at) < Self.memory && Self.isSame($0.banner, app: app, title: title, text: text) }
    }

    static func isSame(_ b: Banner, app: String, title: String, text: String) -> Bool {
        let theirs = plain(b.text), mine = plain(text), theirTitle = plain(b.title), myTitle = plain(title)
        guard !theirs.isEmpty, !mine.isEmpty else { return false }
        let sameTitle = theirTitle == myTitle
        // Apps shorten a text, or put who wrote it in front ("Anna: Hello").
        guard theirs == mine || (min(theirs.count, mine.count) >= (sameTitle ? 1 : 8) && (theirs.contains(mine) || mine.contains(theirs))) else { return false }
        let shorter = min(theirTitle.count, myTitle.count)
        return sameTitle || (shorter >= 3 && (theirTitle.contains(myTitle) || myTitle.contains(theirTitle)))
            || (plain(b.app) == plain(app) && min(theirs.count, mine.count) >= 8)
    }

    /// Letters and numbers only: apps differ in spaces, invisible signs and dots.
    private static func plain(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0.properties.isEmojiPresentation }.map(Character.init)) }
}
