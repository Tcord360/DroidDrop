import Foundation
import IOKit

/// Makes the trackpad tap in a rhythm. Apple's public way only works while a finger is on it, so this uses the
/// system's own one. On a Mac without such a trackpad nothing happens.
final class TrackpadVibration: @unchecked Sendable {
    static let shared = TrackpadVibration()
    private typealias Create = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias Open = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private let queue = DispatchQueue(label: "droiddrop.trackpad")
    private let library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
    private var motors: [CFTypeRef] = []
    private var round = 0

    private func function<T>(_ name: String, _ type: T.Type) -> T? {
        library.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }

    private static func devices() -> [UInt64] {
        var found: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &found) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(found) }
        var ids: [UInt64] = []
        while case let service = IOIteratorNext(found), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ name: String) -> CFTypeRef? { IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            if property("ActuationSupported") as? Bool == true, let id = property("Multitouch ID") as? UInt64 { ids.append(id) }
        }
        return ids
    }

    /// Whether this Mac has a trackpad that can do it.
    static var isPossible: Bool { !devices().isEmpty }

    /// With `again`, until `stop`.
    func play(_ taps: [VibrationTap], again: Bool) {
        queue.async { [self] in
            round += 1
            let mine = round
            guard let create = function("MTActuatorCreateFromDeviceID", Create.self), let open = function("MTActuatorOpen", Open.self),
                  let actuate = function("MTActuatorActuate", Actuate.self), let last = taps.map(\.at).max() else { return }
            if motors.isEmpty { motors = Self.devices().compactMap { create($0)?.takeRetainedValue() }.filter { open($0) == 0 } }
            guard !motors.isEmpty else { return }
            func go(_ start: DispatchTime) {
                for t in taps {
                    queue.asyncAfter(deadline: start + .milliseconds(t.at)) { [self] in
                        if round == mine { motors.forEach { _ = actuate($0, t.strength.actuation, 0, 0, 0) } }
                    }
                }
                if again { queue.asyncAfter(deadline: start + .milliseconds(last + 900)) { [self] in if round == mine { go(.now()) } } }
            }
            go(.now())
        }
    }

    func stop() { queue.async { [self] in round += 1 } }
}
