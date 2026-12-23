import AppKit

/// What plays on this Mac, in any app or website, for the phone to show and control.
///
/// Since macOS 15.4 only Apple's own programs may ask the system what's playing, so this runs a small library inside
/// one of those (mac/MediaRemoteAdapter). It runs only while a phone is connected that wants to know.
@MainActor
final class MacMedia: ObservableObject {
    /// The person's choice.
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "macMediaOnPhone")
            refresh()
            for id in asked { tell(id) }
        }
    }
    /// macOS doesn't tell what's playing (any more).
    @Published private(set) var isBroken = false
    /// Nil when nothing is playing. Never what this app itself shows for the phone.
    private(set) var track: MediaTrack?
    var onChange: (() -> Void)?
    /// Takes this app's own media (the phone's) away, so that a command reaches the Mac's player.
    var stepAside: (() -> Bool)?

    private let isPreview: Bool
    private let send: (LinkMessage, String) -> Void
    /// Connected phones that asked for it.
    private var asked: Set<String> = []
    /// What each of them was told last, and the pictures it has.
    private var told: [String: MediaTrack] = [:]
    private var silent: Set<String> = []
    /// The phone's media can be this Mac's Now Playing: then it matters whether something plays here.
    var isNeededHere = false { didSet { if isNeededHere != oldValue { refresh() } } }

    private var stream: MediaStream?
    private var failures = 0
    private var owner: Int32?
    private var observers: [NSObjectProtocol] = []

    init(preview: Bool, send: @escaping (LinkMessage, String) -> Void) {
        isPreview = preview
        self.send = send
        isOn = AppDefaults.store.object(forKey: "macMediaOnPhone") as? Bool ?? true
        guard !preview else { return }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stream?.stop() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, let pid, pid == self.owner else { return }
                self.owner = nil
                self.set(nil)
            }
        })
    }

    // MARK: Phones

    func onlineChanged(_ ids: Set<String>) {
        asked.formIntersection(ids)
        silent.formIntersection(ids)
        told = told.filter { ids.contains($0.key) }
        refresh()
    }

    func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        switch m.type {
        case "media-ask":
            // It may have started again, without the pictures.
            told[phone.id] = nil
            silent.remove(phone.id)
            if m.header["on"] as? Bool == true { asked.insert(phone.id) } else { asked.remove(phone.id) }
            refresh()
            if asked.contains(phone.id) { tell(phone.id) }
        case "media-do":
            guard isOn, asked.contains(phone.id), let command = (m.header["do"] as? String).flatMap(MediaCommand.init) else { return }
            run(command, at: MediaTrack.number(m.header["pos"]).map { $0 / 1000 })
        default: break
        }
    }

    private func tell(_ id: String) {
        guard isOn, let track else {
            if silent.insert(id).inserted { send(LinkMessage(["t": "media", "on": false]), id) }
            return
        }
        let before = told[id]
        // When it was silent the phone took it away, but it still has the picture.
        guard silent.remove(id) != nil || before == nil || !track.looksLike(before!) else { return }
        told[id] = track
        send(track.message(withPicture: before?.art != track.art), id)
    }

    // MARK: Commands

    private func run(_ command: MediaCommand, at position: Double?) {
        guard track != nil else { return }
        let arguments: [String]
        switch command {
        case .play: arguments = ["send", "0"]
        case .pause: arguments = ["send", "1"]
        case .next: arguments = ["send", "4"]
        case .previous: arguments = ["send", "5"]
        case .seek:
            guard let position, position >= 0, position < 1e6 else { return }
            arguments = ["seek", String(Int(position * 1_000_000))]
        }
        // macOS needs a moment to hand Now Playing back to the player.
        let wait = stepAside?() == true ? 0.4 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { MediaStream.run(arguments) }
        // The phone shows at once what it asked for. If the player did something else, it has to hear that.
        DispatchQueue.main.asyncAfter(deadline: .now() + wait + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for id in self.asked where self.told[id] != nil {
                    self.told[id]?.title = ""
                    self.tell(id)
                }
            }
        }
    }

    // MARK: Listening to macOS

    private func refresh() {
        guard !isPreview else { return }
        guard (isOn && !asked.isEmpty) || isNeededHere else {
            stream?.stop()
            stream = nil
            failures = 0
            owner = nil
            set(nil)
            return
        }
        if stream == nil { listen() }
    }

    private func listen() {
        guard let new = MediaStream() else { isBroken = true; return }
        stream = new
        let started = Date()
        new.onItem = { [weak self, weak new] item in
            MainActor.assumeIsolated {
                guard let self, let new, self.stream === new else { return }
                self.isBroken = false
                self.heard(item)
            }
        }
        new.onEnd = { [weak self, weak new] in
            MainActor.assumeIsolated {
                guard let self, let new, self.stream === new else { return }
                self.owner = nil
                self.set(nil)
                self.failures = Date().timeIntervalSince(started) > 60 ? 1 : self.failures + 1
                self.isBroken = self.failures > 2
                // Now and then, in case it was only for a moment.
                DispatchQueue.main.asyncAfter(deadline: .now() + min(600, pow(4, Double(self.failures)))) {
                    MainActor.assumeIsolated {
                        guard self.stream === new else { return }
                        self.stream = nil
                        self.refresh()
                    }
                }
            }
        }
        new.start()
    }

    private func heard(_ item: MediaStream.Item?) {
        guard let item else {
            owner = nil
            return set(nil)
        }
        // This app, showing what plays on the phone. The Mac's own player is behind it, and not playing.
        if item.pid == ProcessInfo.processInfo.processIdentifier {
            guard var t = track else { return }
            t.position = t.position()
            t.at = Date()
            t.playing = false
            return set(t)
        }
        owner = item.pid
        set(item.track)
    }

    private func set(_ new: MediaTrack?) {
        guard new != track else { return }
        track = new
        onChange?()
        for id in asked { tell(id) }
    }
}

/// The running program that says what's playing. Reads on its own queue; callbacks arrive on the main queue.
final class MediaStream: @unchecked Sendable {
    struct Item: Sendable {
        var pid: Int32?
        var track: MediaTrack
    }

    var onItem: ((Item?) -> Void)?
    var onEnd: (() -> Void)?

    private let process = Process()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "droiddrop.media")
    private var rest = Data()
    private var now: [String: Any] = [:]
    private var picture: (source: String, name: String, data: Data?)?

    private static func command(_ arguments: [String]) -> (URL, [String])? {
        let bundle = Bundle(for: Store.self)
        guard let script = bundle.url(forResource: "mediaremote-adapter", withExtension: "pl"),
              let library = bundle.url(forResource: "MediaRemoteAdapter", withExtension: "framework") else { return nil }
        return (URL(fileURLWithPath: "/usr/bin/perl"), [script.path, library.path] + arguments)
    }

    /// One command to the player.
    static func run(_ arguments: [String]) {
        guard let (program, arguments) = command(arguments) else { return }
        let p = Process()
        p.executableURL = program
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    init?() {
        guard let (program, arguments) = Self.command(["stream", "--micros", "--debounce=150"]) else { return nil }
        process.executableURL = program
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
    }

    func start() {
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil }
            self?.queue.async { data.isEmpty ? self?.ended() : self?.read(data) }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            queue.async { self.ended() }
        }
    }

    func stop() {
        onItem = nil
        onEnd = nil
        if process.isRunning { process.terminate() }
    }

    private func ended() { DispatchQueue.main.async { self.onEnd?() } }

    private func read(_ data: Data) {
        rest.append(data)
        while let end = rest.firstIndex(of: 10) {
            let line = rest[rest.startIndex..<end]
            rest = Data(rest[(end + 1)...])
            guard let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any], m["type"] as? String == "data",
                  let changes = m["payload"] as? [String: Any] else { continue }
            if m["diff"] as? Bool != true { now = [:] }
            for (key, value) in changes { now[key] = value is NSNull ? nil : value }
            let item = item()
            DispatchQueue.main.async { self.onItem?(item) }
        }
    }

    private func item() -> Item? {
        guard let title = now["title"] as? String, !title.isEmpty else { return nil }
        var t = MediaTrack()
        t.title = title
        t.artist = now["artist"] as? String ?? ""
        t.album = now["album"] as? String ?? ""
        // Safari's sound comes from a helper; its parent is the app people know.
        t.package = now["parentApplicationBundleIdentifier"] as? String ?? now["bundleIdentifier"] as? String ?? ""
        t.app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.package)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? ""
        t.playing = now["playing"] as? Bool ?? false
        t.duration = MediaTrack.number(now["durationMicros"]).flatMap { $0 > 0 && $0 < 1e12 ? $0 / 1e6 : nil }
        t.position = max(0, (MediaTrack.number(now["elapsedTimeMicros"]) ?? 0) / 1e6)
        t.at = MediaTrack.number(now["timestampEpochMicros"]).map { Date(timeIntervalSince1970: $0 / 1e6) } ?? Date()
        t.rate = MediaTrack.number(now["playbackRate"]).flatMap { $0 > 0 ? $0 : nil } ?? 1
        t.can = Self.commands(now["supportedCommands"] as? [[String: Any]], hasLength: t.duration != nil)
        if let source = now["artworkData"] as? String, !source.isEmpty {
            if picture?.source != source {
                let small = Data(base64Encoded: source, options: .ignoreUnknownCharacters).flatMap { MediaPicture.small($0, side: 480) }
                picture = (source, small.map(MediaPicture.name) ?? "", small)
            }
            t.art = picture?.name ?? ""
            t.picture = picture?.data
        }
        return Item(pid: MediaTrack.number(now["processIdentifier"]).flatMap { Int32(exactly: $0) }, track: t)
    }

    static func commands(_ list: [[String: Any]]?, hasLength: Bool) -> Set<MediaCommand> {
        guard let list, !list.isEmpty else { return hasLength ? Set(MediaCommand.allCases) : [.play, .pause, .next, .previous] }
        let on = Set(list.filter { $0["enabled"] as? Bool != false }.compactMap { ($0["id"] as? NSNumber)?.intValue })
        var can: Set<MediaCommand> = []
        // 2 is play/pause in one; the adapter's names are in MediaRemote.h.
        if on.contains(0) || on.contains(2) { can.insert(.play) }
        if on.contains(1) || on.contains(2) { can.insert(.pause) }
        if on.contains(4) { can.insert(.next) }
        if on.contains(5) { can.insert(.previous) }
        if on.contains(24), hasLength { can.insert(.seek) }
        return can
    }
}
