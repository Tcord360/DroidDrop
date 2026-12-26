import Foundation
import IOKit.ps

/// When a battery level is worth a notification: once when it's down to the low level, and once
/// when it has charged to the high one. It says it again only after the level moved well away.
struct BatteryAlerts {
    enum Alert { case low, high }
    static let slack = 3

    /// The levels that were said, so a changed setting counts anew.
    private var lowSaid: Int?, highSaid: Int?

    /// A level of 0 is off.
    mutating func news(percent: Int, charging: Bool, low: Int, high: Int) -> Alert? {
        if let said = lowSaid, said != low || percent >= low + Self.slack { lowSaid = nil }
        if let said = highSaid, said != high || percent <= high - Self.slack { highSaid = nil }
        if low > 0, !charging, percent <= low, lowSaid == nil { lowSaid = low; return .low }
        if high > 0, charging, percent >= high, highSaid == nil { highSaid = high; return .high }
        return nil
    }
}

/// This Mac's own battery, which the phone is told about. A Mac without one tells nothing.
enum MacBattery {
    struct Level: Equatable {
        let percent: Int
        /// On power, also when it's full.
        let charging: Bool
    }

    static func read() -> Level? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        for source in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int, let full = d[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            return Level(percent: min(100, now * 100 / full), charging: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    @MainActor private static var watchers: [() -> Void] = []

    /// Calls back when the level changes or the charger comes in or out.
    @MainActor static func watch(_ changed: @escaping @MainActor () -> Void) {
        watchers.append { MainActor.assumeIsolated { changed() } }
        guard watchers.count == 1, let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { for watcher in MacBattery.watchers { watcher() } }
        }, nil)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
}
