import AppKit
import MediaPlayer

/// What plays on the phones, to see and control here: in the menu, and in macOS's own media player. That's Now Playing in
/// Control Center and the menu bar (from macOS 27.3 on as a Live Activity), with the media keys. macOS has one place
/// there, which stays with this Mac's own player while that plays, or when it was the last to play.
@MainActor
final class PhoneMedia: ObservableObject {
    /// The person's choice.
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "phoneMediaOnMac")
            if !isOn { tracks = [:] }
            for id in online { ask(id) }
            refresh()
        }
    }
    /// In macOS's own player too, not only in the menu.
    @Published var inSystem: Bool {
        didSet {
            guard !isPreview, inSystem != oldValue else { return }
            AppDefaults.store.set(inSystem, forKey: "phoneMediaInMenuBar")
            refresh()
        }
    }
    @Published private var tracks: [String: MediaTrack] = [:]
    /// What's there for macOS's own player: what plays, or was playing a moment ago.
    @Published private(set) var shown: (phone: String, track: MediaTrack)?

    /// Paused this long, it leaves macOS's own player.
    private static let patience: TimeInterval = 600
    /// This Mac's own player has to be silent for this long: it can pause for a moment between two songs, and it takes a
    /// moment to hear about it at all.
    private static let quiet: TimeInterval = 2

    /// What this Mac itself plays.
    var macTrack: MediaTrack? {
        didSet {
            guard macTrack != oldValue else { return }
            if oldValue?.playing == true, !macPlays { macStopped = Date() }
            refresh()
        }
    }
    private var macPlays: Bool { macTrack?.playing == true }
    private var macStopped = Date.distantPast
    /// Since when it's known what this Mac plays.
    private var knownSince = Date.distantPast
    /// Whether it matters what this Mac plays.
    var onNeed: ((Bool) -> Void)?
    private var isNeeded = false

    private let isPreview: Bool
    private let send: (LinkMessage, String) -> Void
    private let system = SystemNowPlaying()
    private var online: Set<String> = []
    /// Per phone the last one with a picture; the phone sends each picture once.
    private var known: [String: MediaTrack] = [:]
    private var lastPlayed: [String: Date] = [:]
    private var timer: Timer?

    init(preview: Bool, folder: URL = Store.supportDir, send: @escaping (LinkMessage, String) -> Void) {
        isPreview = preview
        self.send = send
        let d = AppDefaults.store
        isOn = d.object(forKey: "phoneMediaOnMac") as? Bool ?? true
        inSystem = d.object(forKey: "phoneMediaInMenuBar") as? Bool ?? true
        if !preview { Self.removeOldPlayer(folder) }
        system.onCommand = { [weak self] in self?.tell($0, at: $1) }
    }

    /// Before macOS's own player there was a small app with a Live Activity of its own.
    private static func removeOldPlayer(_ folder: URL) {
        for old in NSRunningApplication.runningApplications(withBundleIdentifier: "com.photosync.mac.nowplaying") { old.terminate() }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("Now Playing", isDirectory: true))
    }

    // MARK: Phones

    /// What plays on this phone. Nil when it only repeats what this Mac plays, like Spotify does on every device.
    func track(on phone: String) -> MediaTrack? {
        guard let t = tracks[phone] else { return nil }
        // Right after a pause here the phone can still say that it plays, but not for long.
        if macPlays || !t.playing, let macTrack, macTrack.title.caseInsensitiveCompare(t.title) == .orderedSame { return nil }
        return t
    }

    func onlineChanged(_ ids: Set<String>) {
        let new = ids.subtracting(online)
        online = ids
        for id in tracks.keys where !ids.contains(id) { tracks[id] = nil }
        known = known.filter { ids.contains($0.key) }
        for id in new { ask(id) }
        refresh()
    }

    private func ask(_ id: String) {
        known[id] = nil
        send(LinkMessage(["t": "media-ask", "on": isOn]), id)
    }

    func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        guard isOn else { return }
        let track = MediaTrack(m, known: known[phone.id])
        if let track { known[phone.id] = track }
        if track?.playing == true || tracks[phone.id]?.playing == true { lastPlayed[phone.id] = Date() }
        tracks[phone.id] = track
        refresh()
    }

    /// Controls what's shown, wherever the person clicked.
    func tell(_ command: MediaCommand, at position: Double? = nil) {
        guard let phone = shown?.phone else { return }
        tell(command, at: position, on: phone)
    }

    func tell(_ command: MediaCommand, at position: Double? = nil, on phone: String) {
        guard var t = tracks[phone] else { return }
        var m: [String: Any] = ["t": "media-do", "do": command.rawValue]
        if let position { m["pos"] = Int(position * 1000) }
        send(LinkMessage(m), phone)
        // Shown at once; the phone says how it really is.
        t.position = position ?? t.position()
        t.at = Date()
        switch command {
        case .play: t.playing = true
        case .pause: t.playing = false
        case .seek: break
        case .next, .previous: return
        }
        lastPlayed[phone] = Date()
        tracks[phone] = t
        refresh()
    }

    /// Gives Control Center back to this Mac's own player. Says whether there was anything to give.
    func stepAside() -> Bool {
        let before = system.show(nil)
        // Its player needs a moment to start.
        knownSince = Date()
        refresh()
        return before
    }

    // MARK: What's shown

    private func refresh() {
        guard !isPreview else { return }
        let now = Date()
        let recent = tracks.filter { $0.value.playing || now.timeIntervalSince(lastPlayed[$0.key] ?? .distantPast) < Self.patience }
        // Also for one that only repeats this Mac's, because that takes knowing what this Mac plays.
        if isNeeded != !recent.isEmpty {
            isNeeded.toggle()
            if isNeeded { knownSince = now }
            onNeed?(isNeeded)
        }
        let candidates = recent.filter { track(on: $0.key) != nil }
        // Stay with the same phone unless another one is the only one that plays.
        let ranked = candidates.map { phone, track in
            (phone: phone, track: track, rank: (track.playing ? 1 : 0, phone == shown?.phone ? 1 : 0, lastPlayed[phone] ?? .distantPast))
        }
        shown = ranked.max { $0.rank < $1.rank }.map { ($0.phone, $0.track) }

        let wait = Self.quiet - now.timeIntervalSince(max(macStopped, knownSince))
        var there: MediaTrack?
        if inSystem, !macPlays, let shown, shown.track.playing || (lastPlayed[shown.phone] ?? .distantPast) > macStopped {
            if wait <= 0 { there = shown.track }
        }
        system.show(there)

        timer?.invalidate()
        timer = nil
        let again: TimeInterval? = wait > 0 && shown != nil ? wait + 0.05 : isNeeded && !recent.contains { $0.value.playing } ? Self.patience + 1 : nil
        if let again {
            timer = Timer.scheduledTimer(withTimeInterval: again, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func loadPreviewData(phoneID: String) {
        var t = MediaTrack()
        (t.title, t.artist, t.app, t.playing) = ("Clair de Lune", "Claude Debussy", "Spotify", true)
        (t.position, t.duration, t.can) = (72, 301, Set(MediaCommand.allCases))
        tracks = [phoneID: t]
        shown = (phoneID, t)
    }
}

/// The phone's media as this Mac's Now Playing: macOS's own player, the media keys and headphones control it.
@MainActor
private final class SystemNowPlaying {
    var onCommand: ((MediaCommand, Double?) -> Void)?
    private var isShown = false
    private var targets: [(MPRemoteCommand, Any)] = []
    private var art: (name: String, artwork: MPMediaItemArtwork?) = ("", nil)

    /// Says whether something was there before.
    @discardableResult
    func show(_ track: MediaTrack?) -> Bool {
        let before = isShown
        let center = MPNowPlayingInfoCenter.default()
        guard let track else {
            guard isShown else { return false }
            isShown = false
            center.playbackState = .stopped
            center.nowPlayingInfo = nil
            for (command, target) in targets { command.removeTarget(target) }
            targets = []
            return before
        }
        if !isShown {
            isShown = true
            listen()
        }
        if art.name != track.art || (art.artwork == nil && track.picture != nil) {
            art = (track.art, track.picture.flatMap(Self.artwork))
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist, MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: track.position(), MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: track.playing ? track.rate : 0,
        ]
        if let duration = track.duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        else { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        if let artwork = art.artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        center.playbackState = track.playing ? .playing : .paused
        let commands = MPRemoteCommandCenter.shared()
        commands.nextTrackCommand.isEnabled = track.can.contains(.next)
        commands.previousTrackCommand.isEnabled = track.can.contains(.previous)
        commands.changePlaybackPositionCommand.isEnabled = track.can.contains(.seek)
        playing = track.playing
        return before
    }
    private var playing = false

    private func listen() {
        let c = MPRemoteCommandCenter.shared()
        add(c.playCommand) { _ in (.play, nil) }
        add(c.pauseCommand) { _ in (.pause, nil) }
        add(c.togglePlayPauseCommand) { [weak self] _ in (self?.playing == true ? .pause : .play, nil) }
        add(c.nextTrackCommand) { _ in (.next, nil) }
        add(c.previousTrackCommand) { _ in (.previous, nil) }
        add(c.changePlaybackPositionCommand) { ($0 as? MPChangePlaybackPositionCommandEvent).map { (.seek, $0.positionTime) } }
    }

    private func add(_ command: MPRemoteCommand, _ what: @escaping @MainActor (MPRemoteCommandEvent) -> (MediaCommand, Double?)?) {
        let target = command.addTarget { [weak self] event in
            // macOS calls this on the main thread, but doesn't promise it.
            let work = { MainActor.assumeIsolated { if let (command, position) = what(event) { self?.onCommand?(command, position) } } }
            if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
            return .success
        }
        targets.append((command, target))
    }

    /// Outside the main actor, because macOS asks for the picture on a thread of its own.
    private nonisolated static func artwork(_ data: Data) -> MPMediaItemArtwork? {
        guard let image = NSImage(data: data), image.size.width > 0 else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
