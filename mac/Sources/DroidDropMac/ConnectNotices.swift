import Foundation

/// Which phones coming online are worth a notification. A connection that drops for a moment
/// (Wi-Fi, the phone dozing) and comes right back isn't one.
struct ConnectNotices {
    static let quiet: TimeInterval = 60

    private var online: Set<String> = []
    private var left: [String: Date] = [:]

    mutating func news(online now: Set<String>, at time: Date) -> Set<String> {
        for id in online.subtracting(now) { left[id] = time }
        let came = now.subtracting(online).filter { id in
            left[id].map { time.timeIntervalSince($0) >= Self.quiet } ?? true
        }
        online = now
        return came
    }
}
