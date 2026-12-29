// Straight to the phone without any network, for when Wi-Fi, a hotspot and the cable are all gone. It's slow
// (some 40 KB a second), so only Phone and Mac's own connection and the clipboard use it, never photos or
// screens. This Mac says that it's there and on which channel; the phone opens that (cable/Bluetooth.kt).
// What goes through is the same as over the cable (CableMux), encrypted as always with the key both have.

import CoreBluetooth
import Foundation
import os

@MainActor
final class Bluetooth: ObservableObject {
    /// The phone shows what's in the way, so these names go to it.
    enum State: String {
        case off, on
        /// macOS asks the person, or hasn't said anything yet.
        case ask
        case denied, unpowered
        /// This Mac has no Bluetooth that can do it.
        case none
        /// macOS didn't open the channel or didn't announce it, which it may well do another time.
        case failed
        /// An older MacMod's, which macOS doesn't let use Bluetooth.
        case missing
    }

    /// The person's choice, here or on the phone. Off at first, so macOS only asks about Bluetooth once someone wants it.
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "useBluetooth")
            isOn ? start() : stop()
        }
    }
    @Published private(set) var state = State.off { didSet { if state != oldValue { onState?() } } }

    /// Where the parts of this app listen on this Mac. Called on a queue of its own.
    var port: @Sendable (String) -> UInt16? = { _ in nil }
    var onState: (() -> Void)?

    /// About what Bluetooth carries between a phone and a Mac, in bytes per second.
    nonisolated static let speed: Int64 = 40_000
    /// Files up to this size just go. More takes long enough to ask first.
    nonisolated static let smallFile: Int64 = 1_000_000

    private let isPreview: Bool
    private var radio: BluetoothRadio?
    private var links: [CableMux] = []

    init(preview: Bool) {
        isPreview = preview
        isOn = !preview && AppDefaults.store.bool(forKey: "useBluetooth")
    }

    func start() {
        guard isOn, !isPreview, radio == nil else { return }
        // Without this text, macOS ends an app that only touches Bluetooth.
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else { return state = .missing }
        state = .ask
        let radio = BluetoothRadio()
        self.radio = radio
        radio.onState = { [weak self, weak radio] state in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, let radio, self.radio === radio { self.state = state } } }
        }
        radio.onPhone = { [weak self, weak radio] carrier in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let self, let radio, self.radio === radio { self.use(carrier) } else { carrier.close() } }
            }
        }
        radio.start()
    }

    private func stop() {
        radio?.stop()
        radio = nil
        links.forEach { $0.stop() }
        state = .off
    }

    /// A phone opened a connection. Anyone nearby can, so there aren't many, and they lead to little; from there on they
    /// have to prove that they're a paired phone, as over Wi-Fi.
    func use(_ carrier: CableCarrier) {
        guard links.count < 4 else { return carrier.close() }
        let mux = CableMux(carrier, slow: true)
        mux.port = { [port] name in name == "link" || name == "clip" ? port(name) : nil }
        mux.onEnd = { [weak self, weak mux] in MainActor.assumeIsolated { self?.links.removeAll { $0 === mux } } }
        links.append(mux)
        mux.start()
    }

    func loadPreviewData() { isOn = true; state = .on }

    /// "about 2 minutes", for that many bytes.
    nonisolated static func time(for bytes: Int64) -> String {
        let minutes = Int((Double(bytes) / Double(speed) / 60).rounded())
        if minutes <= 1 { return "about a minute" }
        if minutes <= 10 { return "about \(minutes) minutes" }
        if minutes < 58 { return "about \((minutes + 2) / 5 * 5) minutes" }
        let hours = max(1, (minutes + 30) / 60)
        return hours == 1 ? "about an hour" : "about \(hours) hours"
    }
}

/// CoreBluetooth's side of it: announces this Mac and hands over the connections that phones open. Runs on a queue of its own.
final class BluetoothRadio: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    /// What this Mac announces: this, with the number of its channel in the last four digits. So the phone doesn't have to ask
    /// for the channel, which between Android and macOS often fails.
    static let service = "D201DD09-7A5E-4B0C-9D1F-6C1B5A3E"
    static func announced(_ channel: UInt16) -> String { service + String(format: "%04X", channel) }

    // Set before start().
    var onState: ((Bluetooth.State) -> Void)?
    var onPhone: ((CableCarrier) -> Void)?

    private static let log = Logger(subsystem: "com.photosync.mac", category: "bluetooth")
    private let queue = DispatchQueue(label: "droiddrop.bluetooth")
    private var manager: CBPeripheralManager?
    private var channel: CBL2CAPPSM?

    func start() { queue.async { self.manager = CBPeripheralManager(delegate: self, queue: self.queue) } }

    func stop() {
        queue.async {
            guard let manager = self.manager else { return }
            self.manager = nil
            if manager.state == .poweredOn {
                manager.stopAdvertising()
                if let channel = self.channel { manager.unpublishL2CAPChannel(channel) }
            }
            manager.delegate = nil
        }
    }

    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        Self.log.notice("state \(manager.state.rawValue)")
        switch manager.state {
        case .poweredOn:
            onState?(.ask)
            // The one from before Bluetooth went off may still be open, and macOS only has so many.
            if let old = channel { manager.unpublishL2CAPChannel(old); channel = nil; manager.stopAdvertising() }
            // Encryption here would mean pairing in System Settings. What goes over it is encrypted already.
            manager.publishL2CAPChannel(withEncryption: false)
        case .poweredOff: onState?(.unpowered)
        case .unauthorized: onState?(CBManager.authorization == .notDetermined ? .ask : .denied)
        case .unsupported: onState?(.none)
        default: break // it says more in a moment
        }
    }

    func peripheralManager(_ manager: CBPeripheralManager, didPublishL2CAPChannel channel: CBL2CAPPSM, error: Error?) {
        if let error {
            Self.log.error("no channel: \(error.localizedDescription, privacy: .public)")
            onState?(.failed)
            return
        }
        self.channel = channel
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: Self.announced(channel))]])
    }

    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: Error?) {
        if let error { Self.log.error("can't announce: \(error.localizedDescription, privacy: .public)") }
        onState?(error == nil ? .on : .failed)
    }

    func peripheralManager(_ manager: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel, error == nil else {
            Self.log.error("a phone couldn't connect: \(error?.localizedDescription ?? "-", privacy: .public)")
            return
        }
        Self.log.notice("a phone connected")
        if let phone = channel.peer as? CBCentral { manager.setDesiredConnectionLatency(.low, for: phone) }
        onPhone?(BluetoothCarrier(channel))
    }
}

/// The bytes of one connection over Bluetooth. Its streams need a thread that stays.
final class BluetoothCarrier: NSObject, CableCarrier, StreamDelegate, @unchecked Sendable {
    private let channel: CBL2CAPChannel
    private let lock = NSLock()
    private var loop: CFRunLoop?
    private var closed = false
    private var writing: [(data: Data, done: @Sendable (Bool) -> Void)] = []

    // Only used on the thread.
    private var received: (@Sendable (Data) -> Void)?
    private var ended: (@Sendable () -> Void)?
    private var written = 0
    /// The start of a greeting has to come in one piece (CableFrame.startsOver).
    private var first: Data? = Data()

    init(_ channel: CBL2CAPChannel) { self.channel = channel }

    func start(received: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) {
        self.received = received
        self.ended = ended
        let thread = Thread { [self] in run() }
        thread.name = "droiddrop.bluetooth"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func run() {
        guard let input = channel.inputStream, let output = channel.outputStream else { return finish() }
        lock.lock(); loop = CFRunLoopGetCurrent(); lock.unlock()
        for stream in [input, output] as [Stream] {
            stream.delegate = self
            stream.schedule(in: .current, forMode: .default)
            stream.open()
        }
        while !isClosed { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 5)); pump() }
        for stream in [input, output] as [Stream] {
            stream.delegate = nil
            stream.close()
            stream.remove(from: .current, forMode: .default)
        }
        finish()
    }

    private func finish() {
        lock.lock()
        closed = true
        let left = writing
        writing = []
        lock.unlock()
        left.forEach { $0.done(false) }
        ended?()
        ended = nil
        received = nil
    }

    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    func write(_ data: Data, done: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        let isOver = self.closed, thread = self.loop
        if !isOver { writing.append((data, done)) }
        lock.unlock()
        if isOver { done(false) } else { wake(thread) }
    }

    func close() {
        lock.lock(); closed = true; let thread = self.loop; lock.unlock()
        wake(thread)
    }

    /// Ends the thread's wait, so it looks at what there is to do.
    private func wake(_ loop: CFRunLoop?) {
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(loop) }
        CFRunLoopWakeUp(loop)
    }

    func stream(_ stream: Stream, handle event: Stream.Event) {
        switch event {
        case .hasBytesAvailable: read()
        case .hasSpaceAvailable: pump()
        case .endEncountered, .errorOccurred: close()
        default: break
        }
    }

    private func read() {
        guard let input = channel.inputStream else { return }
        var buffer = [UInt8](repeating: 0, count: 16384)
        while !isClosed, input.hasBytesAvailable {
            let n = input.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { if n < 0 { close() }; return }
            var piece = Data(buffer[0..<n])
            if let before = first {
                piece = before + piece
                if piece.count < CableFrame.header + CableFrame.magic.count { first = piece; continue }
                first = nil
            }
            received?(piece)
        }
    }

    private func pump() {
        guard let output = channel.outputStream else { return }
        while !isClosed, output.hasSpaceAvailable {
            lock.lock(); let next = writing.first; lock.unlock()
            guard let next else { return }
            let n = next.data.withUnsafeBytes { output.write($0.bindMemory(to: UInt8.self).baseAddress! + written, maxLength: next.data.count - written) }
            guard n > 0 else { if n < 0 { close() }; return }
            written += n
            guard written == next.data.count else { continue }
            written = 0
            lock.lock(); writing.removeFirst(); lock.unlock()
            next.done(true)
        }
    }
}
