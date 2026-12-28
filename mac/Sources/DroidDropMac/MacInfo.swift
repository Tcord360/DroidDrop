import AppKit
import IOKit

/// What the phone shows about this Mac. Made only when a paired phone asks for it.
enum MacInfo {
    @MainActor static func message() -> [String: Any] {
        var m: [String: Any] = ["t": "mac", "model": model, "system": system,
                                "memory": Int64(clamping: ProcessInfo.processInfo.physicalMemory), "screens": screens, "dex": true, "mirror": true]
        if let chip = sysctl("machdep.cpu.brand_string") { m["chip"] = chip }
        if let disk { m["disk"] = disk.total; m["free"] = disk.free }
        return m
    }

    /// "MacBook Air (13-inch, M3, 2024)". Intel Macs don't have this name on board: then it's "MacBook Air".
    static var model: String {
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if product != 0 {
            defer { IOObjectRelease(product) }
            if let data = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data {
                let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
                if !name.isEmpty { return name }
            }
        }
        return family(of: sysctl("hw.model") ?? "")
    }

    /// "MacBookAir9,1" is a MacBook Air.
    static func family(of identifier: String) -> String {
        let families = ["MacBookAir": "MacBook Air", "MacBookPro": "MacBook Pro", "MacBook": "MacBook",
                        "Macmini": "Mac mini", "MacPro": "Mac Pro", "iMacPro": "iMac Pro", "iMac": "iMac"]
        return families[String(identifier.prefix { $0.isLetter })] ?? "Mac"
    }

    private static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }

    /// In bytes. Free space counts what macOS would clear away by itself, like Finder does.
    private static var disk: (total: Int64, free: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, total > 0 else { return nil }
        return (Int64(total), max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0)))
    }

    /// The built-in screen first.
    @MainActor private static var screens: [[String: Any]] {
        let all: [[String: Any]] = NSScreen.screens.prefix(6).compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            let mm = CGDisplayScreenSize(id), pixels = nativePixels(id)
            var s: [String: Any] = ["name": screen.localizedName, "builtin": CGDisplayIsBuiltin(id) != 0,
                                    "width": pixels.width, "height": pixels.height]
            let inches = (mm.width * mm.width + mm.height * mm.height).squareRoot() / 25.4
            if inches > 5, inches < 150 { s["inches"] = (inches * 10).rounded() / 10 }
            return s
        }
        return all.filter { $0["builtin"] as? Bool == true } + all.filter { $0["builtin"] as? Bool != true }
    }

    /// The panel's own resolution, also when macOS shows things larger or smaller.
    private static func nativePixels(_ id: CGDirectDisplayID) -> (width: Int, height: Int) {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        let native = modes.filter { $0.ioFlags & 0x0200_0000 != 0 }.max { $0.pixelWidth < $1.pixelWidth } // kDisplayModeNativeFlag
        if let mode = native ?? CGDisplayCopyDisplayMode(id) { return (mode.pixelWidth, mode.pixelHeight) }
        return (CGDisplayPixelsWide(id), CGDisplayPixelsHigh(id))
    }

    private static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var value = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return String(decoding: value.prefix { $0 != 0 }, as: UTF8.self)
    }
}
