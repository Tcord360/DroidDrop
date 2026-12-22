import AppKit
import SwiftUI

/// What plays on the phone, in the menu bar.
///
/// From macOS 27.3 on that's a real Live Activity. Those belong to an app with an extension of its own, which a plug-in of
/// MacMod's can't have, so a small app inside this one (mac/LiveActivity) shows it. On older versions, or when macOS
/// doesn't allow it, there's an ordinary menu bar item with the same controls.
@MainActor
final class MediaActivity: NSObject, ObservableObject {
    enum Way: Equatable {
        case item
        /// Asked macOS; no answer yet.
        case asking
        case live
    }

    var onCommand: ((MediaCommand, Double?) -> Void)?
    @Published private(set) var way: Way
    /// Why it isn't a Live Activity although this macOS has them.
    @Published private(set) var problem: String?
    @Published private(set) var track: MediaTrack?

    private let live: LiveActivityApp?
    private var item: NSStatusItem?
    private var popover: NSPopover?
    private var patience: DispatchWorkItem?

    static var hasLiveActivities: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    init(folder: URL, preview: Bool) {
        live = !preview && Self.hasLiveActivities ? LiveActivityApp(folder: folder) : nil
        way = live == nil ? .item : .asking
        super.init()
        live?.onCommand = { [weak self] in self?.onCommand?($0, $1) }
        live?.onAnswer = { [weak self] in self?.answered($0) }
    }

    func show(_ new: MediaTrack?) {
        guard new != track else { return }
        let starts = track == nil
        track = new
        // Something may have changed in System Settings since last time.
        if starts, live != nil { way = .asking }
        if new == nil {
            patience?.cancel()
            patience = nil
        }
        live?.show(new)
        if starts, way == .asking {
            let late = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.way == .asking, self.track != nil else { return }
                    self.answered("macOS didn't answer")
                }
            }
            patience = late
            DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: late)
        }
        refreshItem()
    }

    /// Nil: it's there.
    private func answered(_ why: String?) {
        patience?.cancel()
        problem = why
        way = why == nil ? .live : .item
        refreshItem()
    }

    func loadPreviewData(_ track: MediaTrack) { self.track = track }

    // MARK: The ordinary menu bar item

    private func refreshItem() {
        guard way == .item, let track else {
            popover?.close()
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        let item = item ?? makeItem()
        self.item = item
        guard let button = item.button else { return }
        button.image = picture(track)
        button.title = " " + (track.title.count > 24 ? track.title.prefix(23).trimmingCharacters(in: .whitespaces) + "…" : track.title)
        button.appearsDisabled = !track.playing
        button.toolTip = [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " – ")
        button.setAccessibilityLabel("On your phone: \(button.toolTip ?? "")")
    }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "DroidDropMedia"
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(clicked)
        return item
    }

    private var drawn: (name: String, image: NSImage)?
    private func picture(_ track: MediaTrack) -> NSImage? {
        guard let data = track.picture, let source = NSImage(data: data) else {
            return NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        }
        if let drawn, drawn.name == track.art { return drawn.image }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { box in
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).addClip()
            let s = source.size, side = min(s.width, s.height)
            source.draw(in: box, from: NSRect(x: (s.width - side) / 2, y: (s.height - side) / 2, width: side, height: side), operation: .copy, fraction: 1)
            return true
        }
        drawn = (track.art, image)
        return image
    }

    @objc private func clicked() {
        guard let button = item?.button else { return }
        if let popover, popover.isShown { return popover.close() }
        let p = NSPopover()
        p.behavior = .transient
        let host = NSHostingController(rootView: MediaPanel(activity: self))
        host.sizingOptions = [.preferredContentSize]
        p.contentViewController = host
        popover = p
        NSApp.activate(ignoringOtherApps: true)
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}

/// Talks to the small app that shows the Live Activity. They share a folder: "now.json" says what plays, "answer.json"
/// whether macOS shows it, and "do" holds a file for each button that was clicked.
@MainActor
private final class LiveActivityApp {
    var onCommand: ((MediaCommand, Double?) -> Void)?
    var onAnswer: ((String?) -> Void)?

    private static let name = "DroidDrop Now Playing"
    private nonisolated static let toApp = Notification.Name("com.photosync.nowplaying.look")
    private nonisolated static let fromApp = Notification.Name("com.photosync.nowplaying.said")
    private let source: URL
    private let folder: URL
    private var observer: NSObjectProtocol?
    private var isShown = false
    private var session = ""
    private var picture: (name: String, data: Data?) = ("", nil)

    init?(folder: URL) {
        guard let source = Bundle(for: Store.self).url(forResource: Self.name, withExtension: "app") else { return nil }
        self.source = source
        self.folder = folder.appendingPathComponent("Now Playing", isDirectory: true)
        observer = DistributedNotificationCenter.default().addObserver(forName: Self.fromApp, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    func show(_ track: MediaTrack?) {
        guard track != nil || isShown else { return }
        let starts = !isShown
        isShown = track != nil
        if starts { session = UUID().uuidString }
        var m: [String: Any] = ["session": session, "host": Int(ProcessInfo.processInfo.processIdentifier)]
        if let track {
            var t: [String: Any] = ["title": String(track.title.prefix(120)), "artist": String(track.artist.prefix(120)), "app": String(track.app.prefix(60)),
                                    "playing": track.playing, "position": track.position(), "at": Date().timeIntervalSince1970,
                                    "rate": track.rate, "can": track.can.map(\.rawValue).sorted()]
            if let duration = track.duration { t["duration"] = duration }
            // A Live Activity can hold 4 KB in all.
            if picture.name != track.art || picture.data == nil {
                picture = (track.art, track.picture.flatMap { data in
                    [(72, 0.6), (64, 0.45), (48, 0.4)].lazy.compactMap { MediaPicture.small(data, side: $0.0, quality: $0.1) }.first { $0.count <= 1900 }
                })
            }
            if let data = picture.data { t["picture"] = data.base64EncodedString() }
            m["track"] = t
        }
        do {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("do"), withIntermediateDirectories: true)
            if starts { try? FileManager.default.removeItem(at: folder.appendingPathComponent("answer.json")) }
            try JSONSerialization.data(withJSONObject: m).write(to: folder.appendingPathComponent("now.json"), options: .atomic)
        } catch {
            onAnswer?(error.localizedDescription)
            return
        }
        if starts { launch() } else {
            DistributedNotificationCenter.default().postNotificationName(Self.toApp, object: nil, userInfo: nil, deliverImmediately: true)
        }
    }

    /// Opens a copy outside this app, because macOS only finds extensions in apps that stand on their own.
    private func launch() {
        let source = source, app = folder.appendingPathComponent(Self.name + ".app")
        Task.detached(priority: .userInitiated) { [weak self] in
            let fm = FileManager.default
            do {
                if !fm.contentsEqual(atPath: source.path, andPath: app.path) {
                    for old in NSRunningApplication.runningApplications(withBundleIdentifier: "com.photosync.mac.nowplaying") { old.terminate() }
                    try? fm.removeItem(at: app)
                    try fm.copyItem(at: source, to: app)
                    // It came with this app, which the person opened already.
                    let clean = Process()
                    clean.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                    clean.arguments = ["-dr", "com.apple.quarantine", app.path]
                    clean.standardError = FileHandle.nullDevice
                    try clean.run()
                    clean.waitUntilExit()
                }
                let how = NSWorkspace.OpenConfiguration()
                how.activates = false
                how.addsToRecentItems = false
                _ = try await NSWorkspace.shared.openApplication(at: app, configuration: how)
                // It may have been running already.
                DistributedNotificationCenter.default().postNotificationName(Self.toApp, object: nil, userInfo: nil, deliverImmediately: true)
            } catch {
                let why = error.localizedDescription
                await self?.failed(why)
            }
        }
    }

    private func failed(_ why: String) { onAnswer?(why) }

    private func read() {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: folder.appendingPathComponent("answer.json")),
           let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any], m["session"] as? String == session {
            onAnswer?(m["problem"] as? String)
        }
        let clicks = folder.appendingPathComponent("do", isDirectory: true)
        for name in ((try? fm.contentsOfDirectory(atPath: clicks.path)) ?? []).sorted() where name.hasSuffix(".json") {
            let file = clicks.appendingPathComponent(name)
            let made = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date ?? .distantPast
            let data = try? Data(contentsOf: file)
            try? fm.removeItem(at: file)
            guard Date().timeIntervalSince(made) < 10, let data, let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let command = (m["do"] as? String).flatMap(MediaCommand.init) else { continue }
            onCommand?(command, nil)
        }
    }
}
