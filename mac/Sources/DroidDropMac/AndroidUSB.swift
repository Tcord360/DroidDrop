// Android phones on this Mac's USB ports, for those that don't allow USB debugging: Android's accessory
// mode gives an app on the phone and an app here a pair of pipes, without drivers or developer options.
// https://source.android.com/docs/core/interaction/accessories/aoa

import Foundation
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib

/// A phone on a cable, as macOS sees it. It comes back as another one after it changed modes.
struct USBPhone: Equatable, Identifiable {
    let id: UInt64          // IOKit's number for this appearance
    let serial: String
    let name: String
    /// It waits for an app on this Mac to talk to an app on the phone.
    let isAccessory: Bool
    /// USB debugging is on.
    let hasAdb: Bool
    /// It gives this Mac its internet connection, which changing modes would cut off.
    let sharesInternet: Bool
}

/// Tells which phones are plugged in. Main thread only.
final class AndroidUSB {
    var onChange: (([USBPhone]) -> Void)?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var last: [USBPhone]?
    private var checks: [DispatchWorkItem] = []
    private var timer: Timer?

    func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let changed: IOServiceMatchingCallback = { me, iterator in
            AndroidUSB.empty(iterator)
            guard let me else { return }
            Unmanaged<AndroidUSB>.fromOpaque(me).takeUnretainedValue().checkSoon()
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            if IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOUSBHostDevice"), changed, me, &iterator) == KERN_SUCCESS {
                Self.empty(iterator) // it only reports once it has been read to the end
                iterators.append(iterator)
            }
        }
        check()
        // macOS can hold back a phone for as long as it asks whether the accessory may connect, and tells no one when it's done.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        checks.forEach { $0.cancel() }
        checks = []
        iterators.forEach { IOObjectRelease($0) }
        iterators = []
        if let port { IONotificationPortDestroy(port) }
        port = nil
        last = nil
    }

    private static func empty(_ iterator: io_iterator_t) {
        while case let next = IOIteratorNext(iterator), next != 0 { IOObjectRelease(next) }
    }

    /// What a phone can do shows up a moment after the phone itself.
    private func checkSoon() {
        check()
        checks.forEach { $0.cancel() }
        checks = [0.3, 0.8, 1.5, 3].map { delay in
            let look = DispatchWorkItem { [weak self] in self?.check() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: look)
            return look
        }
    }

    private func check() {
        let now = Self.phones()
        guard now != last else { return }
        last = now
        onChange?(now)
    }

    // MARK: Looking

    /// Serials of phones that were connected before. Main thread only.
    nonisolated(unsafe) static var known: Set<String> = []

    static func phones() -> [USBPhone] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [USBPhone] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let phone = phone(service) { found.append(phone) }
        }
        return found.sorted { $0.id < $1.id }
    }

    private static func phone(_ service: io_service_t) -> USBPhone? {
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
              let vendor = number(service, "idVendor"), let product = number(service, "idProduct"), vendor != 0x05AC,
              let serial = text(service, "USB Serial Number") ?? text(service, "kUSBSerialNumberString"), !serial.isEmpty
        else { return nil }
        let parts = interfaces(service)
        defer { parts.forEach { IOObjectRelease($0) } }
        let kinds = parts.map { USBKind(number($0, "bInterfaceClass"), number($0, "bInterfaceSubClass"), number($0, "bInterfaceProtocol"),
                                        text($0, "kUSBString") ?? text($0, "USB Interface Name")) }
        // One that was connected before is a phone, also when it's set to only charge and shows nothing it can do.
        guard let found = USBKind.phone(vendor: vendor, product: product, kinds)
                ?? (known.contains(serial) ? (isAccessory: false, hasAdb: false, sharesInternet: false) : nil) else { return nil }
        let name = text(service, "USB Product Name") ?? text(service, "kUSBProductString") ?? "Android phone"
        return USBPhone(id: id, serial: serial, name: name.replacingOccurrences(of: "_", with: " "),
                        isAccessory: found.isAccessory, hasAdb: found.hasAdb, sharesInternet: found.sharesInternet)
    }

    private static func interfaces(_ device: io_service_t) -> [io_service_t] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [io_service_t] = []
        while case let child = IOIteratorNext(iterator), child != 0 {
            if IOObjectConformsTo(child, "IOUSBHostInterface") != 0 { found.append(child) } else { IOObjectRelease(child) }
        }
        return found
    }

    private static func number(_ entry: io_service_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }

    private static func text(_ entry: io_service_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    }

    private static func service(_ id: UInt64) -> io_service_t? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        return s == 0 ? nil : s
    }

    // MARK: Changing modes. These wait for the phone: not for the main thread.

    enum Problem: LocalizedError {
        case gone, noAccess(Int32), notSupported
        var errorDescription: String? {
            switch self {
            case .gone: return "The phone was unplugged"
            case .noAccess(let code): return "macOS or the phone doesn't let the cable be used (\(String(UInt32(bitPattern: code), radix: 16)))"
            case .notSupported: return "This phone can't connect to apps over a cable"
            }
        }
    }

    /// What the phone looks for: res/xml/cable.xml in the Android app has the same names.
    private static let introduction = [(0, "DroidDrop"), (1, "DroidDrop for Mac"), (2, "Connects this phone to your Mac over the cable"),
                                       (3, "1"), (4, "https://github.com/Tcord360/DroidDrop/releases/latest"), (5, "1")]

    /// Asks the phone to go on as an accessory. It disappears, and comes back as one within a few seconds.
    static func becomeAccessory(_ phone: USBPhone) throws {
        let device = try USBDevice(phone.id)
        defer { device.close() }
        var version: [UInt8] = [0, 0]
        try device.request(type: 0xC0, 51, index: 0, &version)
        guard version[0] >= 1 || version[1] >= 1 else { throw Problem.notSupported }
        for (index, words) in introduction {
            var bytes = Array(words.utf8) + [0]
            try device.request(type: 0x40, 52, index: UInt16(index), &bytes)
        }
        var none: [UInt8] = []
        try device.request(type: 0x40, 53, index: 0, &none)
    }

    /// Has the phone start over, as if it was just plugged in.
    static func restart(_ phone: USBPhone) {
        guard let device = try? USBDevice(phone.id) else { return }
        device.restart()
        device.close()
    }

    /// The pipes to a phone in accessory mode.
    static func open(_ phone: USBPhone) throws -> CableCarrier {
        guard let service = service(phone.id) else { throw Problem.gone }
        defer { IOObjectRelease(service) }
        let parts = interfaces(service)
        defer { parts.forEach { IOObjectRelease($0) } }
        guard let part = parts.first(where: { number($0, "bInterfaceClass") == 255 && number($0, "bInterfaceSubClass") == 255 }) else { throw Problem.gone }
        return try USBCarrier(part)
    }

    // MARK: IOKit's plug-ins

    fileprivate static let plugInID = CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4, 0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)
    fileprivate static let deviceClient = CFUUIDGetConstantUUIDWithBytes(nil, 0x9D, 0xC7, 0xB7, 0x80, 0x9E, 0xC0, 0x11, 0xD4, 0xA5, 0x4F, 0x00, 0x0A, 0x27, 0x05, 0x28, 0x61)
    fileprivate static let deviceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xC8, 0x09, 0xB8, 0xD8, 0x08, 0x84, 0x11, 0xD7, 0xBB, 0x96, 0x00, 0x03, 0x93, 0x3E, 0x3E, 0x3E)
    fileprivate static let interfaceClient = CFUUIDGetConstantUUIDWithBytes(nil, 0x2D, 0x97, 0x86, 0xC6, 0x9E, 0xF3, 0x11, 0xD4, 0xAD, 0x51, 0x00, 0x0A, 0x27, 0x05, 0x28, 0x61)
    fileprivate static let interfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xC6, 0x3D, 0x3C, 0x92, 0x08, 0x84, 0x11, 0xD7, 0x96, 0x92, 0x00, 0x03, 0x93, 0x3E, 0x3E, 0x3E)

    fileprivate static func plugIn<T>(_ service: io_service_t, _ client: CFUUID?, _ id: CFUUID?, as: T.Type) throws -> UnsafeMutablePointer<UnsafeMutablePointer<T>?> {
        var plug: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let made = IOCreatePlugInInterfaceForService(service, client, plugInID, &plug, &score)
        guard made == KERN_SUCCESS, let plug, let functions = plug.pointee else { throw Problem.noAccess(made) }
        defer { _ = functions.pointee.Release(plug) }
        var out: UnsafeMutableRawPointer?
        _ = functions.pointee.QueryInterface(plug, CFUUIDGetUUIDBytes(id), &out)
        guard let out else { throw Problem.noAccess(kIOReturnUnsupported) }
        return out.assumingMemoryBound(to: UnsafeMutablePointer<T>?.self)
    }

    /// The device itself, for questions that aren't for one of its parts.
    private final class USBDevice {
        private let device: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface197>?>
        private var functions: IOUSBDeviceInterface197 { device.pointee!.pointee }
        private let opened: IOReturn

        init(_ id: UInt64) throws {
            guard let service = AndroidUSB.service(id) else { throw Problem.gone }
            defer { IOObjectRelease(service) }
            device = try AndroidUSB.plugIn(service, AndroidUSB.deviceClient, AndroidUSB.deviceID, as: IOUSBDeviceInterface197.self)
            // Another app may have it open. Asking the phone something often works even then.
            opened = device.pointee!.pointee.USBDeviceOpenSeize(device)
        }

        func request(type: UInt8, _ request: UInt8, index: UInt16, _ bytes: inout [UInt8]) throws {
            let result = bytes.withUnsafeMutableBytes { b in
                var r = IOUSBDevRequestTO(bmRequestType: type, bRequest: request, wValue: 0, wIndex: index, wLength: UInt16(b.count),
                                          pData: b.baseAddress, wLenDone: 0, noDataTimeout: 1000, completionTimeout: 2000)
                return functions.DeviceRequestTO(device, &r)
            }
            guard result == kIOReturnSuccess else { throw Problem.noAccess(result) }
        }

        func restart() { _ = functions.USBDeviceReEnumerate(device, 0) }

        func close() {
            if opened == kIOReturnSuccess { _ = functions.USBDeviceClose(device) }
            _ = functions.Release(device)
        }
    }

    /// Two pipes, each with a thread that waits for it.
    private final class USBCarrier: CableCarrier, @unchecked Sendable {
        /// The phone's driver reads and writes this much at a time.
        private static let piece = 16384
        private let interface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface197>?>
        private var functions: IOUSBInterfaceInterface197 { interface.pointee!.pointee }
        private var input: UInt8 = 0
        private var output: UInt8 = 0
        private let writer = DispatchQueue(label: "droiddrop.usb.write")
        private let reader = DispatchQueue(label: "droiddrop.usb.read")
        private let lock = NSLock()
        private var closed = false

        init(_ service: io_service_t) throws {
            interface = try AndroidUSB.plugIn(service, AndroidUSB.interfaceClient, AndroidUSB.interfaceID, as: IOUSBInterfaceInterface197.self)
            let opened = interface.pointee!.pointee.USBInterfaceOpen(interface)
            guard opened == kIOReturnSuccess else {
                _ = interface.pointee!.pointee.Release(interface)
                throw Problem.noAccess(opened)
            }
            var count: UInt8 = 0
            _ = functions.GetNumEndpoints(interface, &count)
            for pipe in 1...max(1, count) {
                var direction: UInt8 = 0, number: UInt8 = 0, kind: UInt8 = 0, interval: UInt8 = 0
                var size: UInt16 = 0
                guard functions.GetPipeProperties(interface, pipe, &direction, &number, &kind, &size, &interval) == kIOReturnSuccess,
                      kind == 2 else { continue } // bulk
                if direction == 1 { input = pipe } else if direction == 0 { output = pipe }
            }
            guard input != 0, output != 0 else {
                _ = functions.USBInterfaceClose(interface)
                _ = functions.Release(interface)
                throw Problem.notSupported
            }
            _ = functions.ClearPipeStallBothEnds(interface, input)
            _ = functions.ClearPipeStallBothEnds(interface, output)
        }

        private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

        func start(received: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) {
            reader.async { [self] in
                var buffer = [UInt8](repeating: 0, count: Self.piece)
                while !isClosed {
                    var size = UInt32(Self.piece)
                    guard functions.ReadPipe(interface, input, &buffer, &size) == kIOReturnSuccess else { break }
                    if size > 0 { received(Data(buffer[0..<Int(size)])) }
                }
                close()
                ended()
                // Whatever was being written has given up by now, or will soon.
                writer.async { [self] in
                    _ = functions.USBInterfaceClose(interface)
                    _ = functions.Release(interface)
                }
            }
        }

        func write(_ data: Data, done: @escaping @Sendable (Bool) -> Void) {
            writer.async { [self] in
                guard !isClosed else { return done(false) }
                var bytes = [UInt8](data)
                let result = functions.WritePipeTO(interface, output, &bytes, UInt32(bytes.count), 15_000, 20_000)
                if result != kIOReturnSuccess, !isClosed { _ = functions.ClearPipeStallBothEnds(interface, output) }
                done(result == kIOReturnSuccess)
            }
        }

        func close() {
            lock.lock()
            let first = !closed
            closed = true
            lock.unlock()
            guard first else { return }
            _ = functions.AbortPipe(interface, input)
            _ = functions.AbortPipe(interface, output)
        }
    }
}

/// What one part of a USB device is for.
struct USBKind {
    let kind: Int, sub: Int, proto: Int
    let name: String?
    init(_ kind: Int?, _ sub: Int?, _ proto: Int?, _ name: String? = nil) {
        self.kind = kind ?? 0; self.sub = sub ?? 0; self.proto = proto ?? 0; self.name = name
    }

    var isAdb: Bool { kind == 255 && sub == 66 && proto == 1 }
    private var isFiles: Bool { kind == 6 || name?.uppercased().contains("MTP") == true }
    private var isInternet: Bool { (kind == 224 && sub == 1 && proto == 3) || (kind == 2 && [2, 6, 13].contains(sub)) }

    /// Nil when it's something else, like a disk or a keyboard. A camera can look like a phone here; it won't answer.
    static func phone(vendor: Int, product: Int, _ parts: [USBKind]) -> (isAccessory: Bool, hasAdb: Bool, sharesInternet: Bool)? {
        let accessory = vendor == 0x18D1 && [0x2D00, 0x2D01, 0x2D04, 0x2D05].contains(product)
        let adb = parts.contains(where: \.isAdb)
        let internet = parts.contains(where: \.isInternet)
        guard accessory || adb || parts.contains(where: \.isFiles) else { return nil }
        // Samsung phones always have a modem part too (2, 2), which isn't their internet sharing.
        return (accessory, adb, internet && parts.contains { $0.kind == 224 || $0.sub == 13 || $0.sub == 6 })
    }
}
