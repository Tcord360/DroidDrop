// Uses the cable between a phone and this Mac when there is one, for everything that otherwise goes over
// Wi-Fi. Two ways lead to the app on the phone: adb when the phone allows USB debugging here, and
// Android's accessory mode when it doesn't. What goes through is the same (CableMux).

import AppKit
import CryptoKit
import Foundation

@MainActor
final class Cable: ObservableObject {
    /// Whether the cable is used at all.
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "useCable")
            isOn ? look() : stop()
        }
    }
    /// The phones that are connected over a cable, by LinkedPhone.id, with the serial of their USB connection.
    @Published private(set) var serials: [String: String] = [:]
    /// A phone that's plugged in but that this Mac doesn't know yet: the person decides.
    @Published private(set) var offered: USBPhone?
    /// A phone that has to be looked at: Android asks there whether DroidDrop may use the cable.
    @Published private(set) var waitingFor: USBPhone?

    /// Whether a paired phone says it's charging, so an unknown phone on the cable probably is that one.
    var pairedPhoneCharges: () -> Bool = { false }
    /// Where the parts of this app listen on this Mac. Called on a queue of its own.
    var port: @Sendable (String) -> UInt16? = { _ in nil }
    /// Finds a paired phone's token by its hash, to prove to the phone that this is its Mac.
    var token: @Sendable (_ hash: String) -> String? = { _ in nil }
    var onLog: ((String, String, Bool) -> Void)?

    private let macName: String
    private let isPreview: Bool
    private let usb = AndroidUSB()
    private var plugged: [USBPhone] = []
    /// What's being done about each phone that's plugged in, by serial.
    private var tasks: [String: Task<Void, Never>] = [:]
    private var links: [String: CableMux] = [:]
    /// Serials of phones that were connected before → LinkedPhone.id.
    private var known: [String: String] {
        get { AppDefaults.store.dictionary(forKey: "cablePhones") as? [String: String] ?? [:] }
        set { AppDefaults.store.set(newValue, forKey: "cablePhones") }
    }
    /// The person clicked Connect for these.
    private var chosen: Set<String> = []

    /// The abstract socket that the phone's app listens on, for adb.
    nonisolated static let phoneSocket = "localabstract:com.photosync.android.cable"

    init(preview: Bool, macName: String) {
        isPreview = preview
        self.macName = macName
        AppDefaults.store.register(defaults: ["useCable": true])
        isOn = AppDefaults.store.bool(forKey: "useCable")
        usb.onChange = { [weak self] phones in MainActor.assumeIsolated { self?.changed(phones) } }
        // Otherwise the phone would stay an accessory of an app that's gone, until it's unplugged.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    /// The USB serial of a phone that's connected over the cable; adb knows it by the same one.
    func serial(of phoneID: String) -> String? { serials[phoneID] }

    func start() { if isOn { look() } }

    private func look() {
        guard !isPreview else { return }
        usb.start()
        // For tests: treats an emulator as a phone on a cable.
        if let serial = ProcessInfo.processInfo.environment["DROIDDROP_CABLE_SERIAL"] {
            changed([USBPhone(id: 0, serial: serial, name: "Emulator", isAccessory: false, hasAdb: true, sharesInternet: false)])
        }
    }

    func stop() {
        usb.stop()
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        for (serial, link) in links {
            link.onPhone = nil
            link.onEnd = nil
            link.stop()
            if let phone = plugged.first(where: { $0.serial == serial && $0.isAccessory }) { AndroidUSB.restart(phone) }
        }
        links = [:]
        plugged = []
        serials = [:]
        offered = nil
        waitingFor = nil
    }

    /// The person wants to use the phone that's `offered`.
    func connect() {
        guard let phone = offered else { return }
        chosen.insert(phone.serial)
        offered = nil
        begin(phone)
    }

    // MARK: Phones that come and go

    private func changed(_ phones: [USBPhone]) {
        let before = plugged
        plugged = phones
        for old in before where !phones.contains(old) {
            tasks.removeValue(forKey: old.serial)?.cancel()
            if offered?.serial == old.serial { offered = nil }
        }
        for phone in phones where !before.contains(phone) && links[phone.serial] == nil { begin(phone) }
        if let w = waitingFor, !phones.contains(where: { $0.serial == w.serial }) { waitingFor = nil }
    }

    /// A phone that charges and has no other cable is most likely the one that was just plugged in.
    func phoneCharges() {
        if let phone = offered, pairedPhoneCharges() { offered = nil; begin(phone) }
    }

    private func begin(_ phone: USBPhone) {
        tasks[phone.serial]?.cancel()
        tasks[phone.serial] = Task { [weak self] in await self?.handle(phone) }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    private func handle(_ phone: USBPhone) async {
        if phone.isAccessory { return await openAccessory(phone) }
        if phone.hasAdb, await usesAdb(phone) { return await followAdb(phone) }
        guard !Task.isCancelled, !phone.sharesInternet else { return }
        guard known[phone.serial] != nil || chosen.contains(phone.serial) || pairedPhoneCharges() else { offered = phone; return }
        // A phone that's locked can refuse until it's unlocked.
        while !Task.isCancelled {
            do {
                try await Task.detached { try AndroidUSB.becomeAccessory(phone) }.value
                await pause(15) // it comes back as another one, which ends this
            } catch AndroidUSB.Problem.notSupported { return } catch {
                if chosen.contains(phone.serial) { waitingFor = phone }
                await pause(5)
            }
        }
    }

    // MARK: Over adb

    /// Whether this Mac may use USB debugging on this phone. The first time, the phone asks the person.
    private func usesAdb(_ phone: USBPhone) async -> Bool {
        guard await Adb.startServer() else { return false }
        var waited = 0.0
        while !Task.isCancelled {
            let state = await Adb.devices().first { $0.serial == phone.serial }?.state
            if state == "device" { return true }
            guard waited < (state == "unauthorized" ? 30 : 6) else { return false }
            await pause(1)
            waited += 1
        }
        return false
    }

    /// The app on the phone may start later, or start over: keeps trying for as long as the phone is plugged in.
    private func followAdb(_ phone: USBPhone) async {
        let serial = phone.serial
        var failures = 0
        while !Task.isCancelled {
            if links[serial] == nil {
                if let connection = try? await Adb.open(Self.phoneSocket, on: serial) {
                    guard !Task.isCancelled else { return connection.cancel() }
                    failures = 0
                    use(StreamCarrier(connection), phone)
                } else {
                    failures += 1
                    if failures == 2 {
                        guard let where_ = try? await Adb.shell("pm path com.photosync.android", on: serial), where_.contains("package:") else { return }
                        _ = try? await Adb.shell("am start -n com.photosync.android/.cable.CableActivity", on: serial)
                    }
                }
            }
            await pause(failures < 5 ? 2 : 15)
        }
    }

    // MARK: Over accessory mode

    private func openAccessory(_ phone: USBPhone) async {
        for attempt in 0..<6 {
            await pause(attempt == 0 ? 0.3 : 1)
            guard !Task.isCancelled, links[phone.serial] == nil else { return }
            if let carrier = try? await Task.detached(operation: { try AndroidUSB.open(phone) }).value {
                guard !Task.isCancelled else { return carrier.close() }
                use(carrier, phone)
                waitingFor = phone
                return
            }
        }
        // Left over from before, or another app has it: once more from the start.
        await Task.detached { AndroidUSB.restart(phone) }.value
    }

    // MARK: The connection

    private func use(_ carrier: CableCarrier, _ phone: USBPhone) {
        let serial = phone.serial
        let mux = CableMux(carrier)
        let name = macName
        let token = token
        mux.port = port
        mux.greeting = { hello in
            var answer: [String: Any] = ["name": name]
            if let hash = hello["paired"] as? String, let session = hello["session"] as? String, let known = token(hash) {
                answer["proof"] = Cable.proof(token: known, session: session)
            }
            return answer
        }
        mux.onPhone = { [weak self] who in MainActor.assumeIsolated { self?.phoneIs(who, serial) } }
        mux.onEnd = { [weak self, weak mux] in
            MainActor.assumeIsolated {
                guard let self, let mux, self.links[serial] === mux else { return }
                self.links[serial] = nil
                self.phoneIs(nil, serial)
                // Still plugged in, as after the Mac slept: open it again.
                if let still = self.plugged.first(where: { $0.serial == serial }), still.isAccessory { self.begin(still) }
            }
        }
        links[serial] = mux
        mux.start()
    }

    private func phoneIs(_ phone: CableMux.Phone?, _ serial: String) {
        let before = serials.first { $0.value == serial }?.key
        if let before, before != phone?.id { serials[before] = nil }
        guard let phone else { return }
        if waitingFor?.serial == serial { waitingFor = nil }
        if before == nil { onLog?("\(phone.name) is connected with a cable", "cable.connector", false) }
        serials[phone.id] = serial
        known[serial] = phone.id
    }

    /// What only this phone and its Mac can make.
    nonisolated static func proof(token: String, session: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data("droiddrop-cable-mac \(session)".utf8), using: SymmetricKey(data: Data(token.utf8)))).base64EncodedString()
    }

    /// How a phone says which token it has, without giving it away.
    nonisolated static func hash(ofToken token: String) -> String {
        Data(SHA256.hash(data: Data("droiddrop-cable-token \(token)".utf8))).base64EncodedString()
    }

    /// For tests: a connection that stands in for the cable.
    func use(test carrier: CableCarrier) {
        use(carrier, USBPhone(id: 1, serial: "test", name: "Test", isAccessory: false, hasAdb: false, sharesInternet: false))
    }

    func loadPreviewData(phoneID: String) { serials = [phoneID: "preview"] }
}
