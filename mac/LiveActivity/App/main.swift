import ActivityKit
import AppKit

// Shows what plays on the phone as a Live Activity in the Mac's menu bar. DroidDrop starts this app when something plays
// and says in "now.json", next to it, what that is; MediaActivity.swift has the other end.

@MainActor
final class NowPlayingApp: NSObject, NSApplicationDelegate {
    private var activity: Activity<NowPlaying>?
    private var watching: Task<Void, Never>?
    private var session = ""
    /// The person took it away: not again until something new starts.
    private var isDismissed = false
    private var last: NowPlaying.ContentState?
    private var hostEnds: DispatchSourceProcess?
    private var host: Int32 = 0
    private var quit: DispatchWorkItem?

    func applicationDidFinishLaunching(_ n: Notification) {
        DistributedNotificationCenter.default().addObserver(forName: .init("com.photosync.nowplaying.look"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.look() }
        }
        Task {
            // Left over from a crash.
            for old in Activity<NowPlaying>.activities { await old.end(nil, dismissalPolicy: .immediate) }
            look()
        }
    }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { look(); return false }

    private func look() {
        guard let data = try? Data(contentsOf: Clicks.folder.appendingPathComponent("now.json")),
              let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let new = m["session"] as? String else { return leave() }
        if new != session {
            session = new
            isDismissed = false
            last = nil
        }
        watch((m["host"] as? NSNumber)?.int32Value ?? 0)
        guard let t = m["track"] as? [String: Any], host > 0, kill(host, 0) == 0 || errno == EPERM else { return leave() }
        quit?.cancel()
        quit = nil
        let state = NowPlaying.ContentState(
            title: t["title"] as? String ?? "", artist: t["artist"] as? String ?? "", app: t["app"] as? String ?? "",
            playing: t["playing"] as? Bool ?? false, position: t["position"] as? Double ?? 0,
            at: Date(timeIntervalSince1970: t["at"] as? Double ?? Date().timeIntervalSince1970), duration: t["duration"] as? Double,
            rate: t["rate"] as? Double ?? 1, can: t["can"] as? [String] ?? [], picture: (t["picture"] as? String).flatMap { Data(base64Encoded: $0) })
        guard state != last else { return }
        last = state
        show(state)
    }

    private func show(_ state: NowPlaying.ContentState) {
        guard !isDismissed else { return }
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            Task { await activity.update(content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return answer("Live Activities are off in System Settings") }
        do {
            let new = try Activity.request(attributes: NowPlaying(), content: content, pushType: nil)
            activity = new
            answer(nil)
            watching = Task { [weak self] in
                for await s in new.activityStateUpdates {
                    guard let self, self.activity?.id == new.id else { return }
                    if s == .dismissed { self.activity = nil; self.isDismissed = true; return }
                    // macOS ends them after eight hours.
                    if s == .ended { self.activity = nil; if let last = self.last { self.show(last) }; return }
                }
            }
        } catch {
            answer(error.localizedDescription)
        }
    }

    private func answer(_ problem: String?) {
        var m: [String: Any] = ["session": session]
        m["problem"] = problem
        try? JSONSerialization.data(withJSONObject: m).write(to: Clicks.folder.appendingPathComponent("answer.json"), options: .atomic)
        Clicks.tell()
        // DroidDrop shows it in another way then.
        if problem != nil { leave() }
    }

    /// Without DroidDrop nobody would take it away.
    private func watch(_ pid: Int32) {
        guard pid > 0, pid != host else { return }
        host = pid
        hostEnds?.cancel()
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.leave() } }
        source.resume()
        hostEnds = source
    }

    /// Takes it away, and quits when nothing new comes soon.
    private func leave() {
        let old = activity
        activity = nil
        last = nil
        watching?.cancel()
        quit?.cancel()
        let later = DispatchWorkItem { NSApp.terminate(nil) }
        quit = later
        Task {
            if let old { await old.end(nil, dismissalPolicy: .immediate) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: later)
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { NowPlayingApp() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
