import AppKit
import MediaPlayer

/// What plays on the phones, to see and control here: in the menu, in Control Center and with the media keys, and in
/// the menu bar (MediaActivity).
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
    @Published var inMenuBar: Bool {
        didSet {
            guard !isPreview, inMenuBar != oldValue else { return }
            AppDefaults.store.set(inMenuBar, forKey: "phoneMediaInMenuBar")
            refresh()
        }
    }
    @Published private(set) var tracks: [String: MediaTrack] = [:]
    /// What's in the menu bar and in Control Center: what plays, or was playing a moment ago.
    @Published private(set) var shown: (phone: String, track: MediaTrack)?

    /// Paused this long, it leaves the menu bar.
    static var patience: TimeInterval = 600

    let activity: MediaActivity
    /// Something plays on this Mac itself: that keeps Control Center and the media keys.
    var macPlays = false { didSet { if macPlays != oldValue { refresh() } } }
    var onNeed: ((Bool) -> Void)?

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
        inMenuBar = d.object(forKey: "phoneMediaInMenuBar") as? Bool ?? true
        activity = MediaActivity(folder: folder, preview: preview)
        activity.onCommand = { [weak self] in self?.tell($0, at: $1) }
        system.onCommand = { [weak self] in self?.tell($0, at: $1) }
    }

    // MARK: Phones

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
    func stepAside() -> Bool { system.show(nil) }

    // MARK: What's shown

    private func refresh() {
        guard !isPreview else { return }
        let now = Date()
        let candidates = tracks.filter { $0.value.playing || now.timeIntervalSince(lastPlayed[$0.key] ?? .distantPast) < Self.patience }
        // Stay with the same phone unless another one is the only one that plays.
        let best = candidates.max { a, b in
            func rank(_ c: (key: String, value: MediaTrack)) -> (Int, Int, Date) {
                (c.value.playing ? 1 : 0, c.key == shown?.phone ? 1 : 0, lastPlayed[c.key] ?? .distantPast)
            }
            return rank(a) < rank(b)
        }
        shown = best.map { ($0.key, $0.value) }
        onNeed?(shown != nil)
        system.show(macPlays ? nil : shown?.track)
        activity.show(inMenuBar ? shown?.track : nil)

        timer?.invalidate()
        timer = nil
        if let shown, !shown.track.playing {
            timer = Timer.scheduledTimer(withTimeInterval: Self.patience + 1, repeats: false) { [weak self] _ in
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
        activity.loadPreviewData(t)
    }
}

/// The phone's media as this Mac's Now Playing: Control Center, the media keys and headphones control it.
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
