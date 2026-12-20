import Foundation

enum EntryState: String, Codable {
    case received   // file is in the inbox, not yet in Photos
    case imported   // added to Photos
    case failed     // Photos refused it (file stays in the inbox)
}

/// One photo or video received from a phone.
struct Entry: Codable {
    var filePath: String
    var device: String
    var originalName: String
    var mime: String
    var dateTaken: Date?
    var receivedAt: Date
    var state: EntryState
    var assetId: String?
    var error: String?
    var fileRemoved: Bool

    var isVideo: Bool {
        let ext = (originalName as NSString).pathExtension.lowercased()
        return mime.lowercased().hasPrefix("video/") || ["mp4", "mov", "m4v", "3gp", "mkv", "webm"].contains(ext)
    }

    /// Photos reads the date from EXIF for normal camera photos. For videos, screenshots
    /// and other files without EXIF we pass the date the phone recorded.
    var needsExplicitDate: Bool {
        if isVideo { return true }
        return !["image/jpeg", "image/heic", "image/heif", "image/x-adobe-dng", "image/dng"].contains(mime.lowercased())
    }
}

struct SleepSchedule {
    var intervalMinutes: Int
    var windowSeconds: Int
    var requirePhoneCharging: Bool
}

struct PairedDevice: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var token: String
    var pairedAt: Date
    /// The phone's own options (JSON), kept so a reinstalled app can get them back.
    var settings: String?
    /// Last address the phone connected from; the sleep helper looks for it after a wake.
    var lastAddress: String?
}

/// Thread-safe, disk-backed record of paired phones and everything received.
final class Store: @unchecked Sendable {
    struct Counts {
        var total = 0, pending = 0, imported = 0, failed = 0, removable = 0
    }

    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PhotoSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var devices: [PairedDevice] = []
    private var _pairingCode = Store.newCode()
    private var failedPairAttempts = 0
    private var _inboxURL: URL
    private var _sleepSchedule: SleepSchedule?

    private let entriesURL = Store.supportDir.appendingPathComponent("received.json")
    private let devicesURL = Store.supportDir.appendingPathComponent("devices.json")
    static let phonesURL = Store.supportDir.appendingPathComponent("phones")

    init(inboxURL: URL) {
        _inboxURL = inboxURL
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: entriesURL), let e = try? dec.decode([String: Entry].self, from: d) { entries = e }
        if let d = try? Data(contentsOf: devicesURL), let v = try? dec.decode([PairedDevice].self, from: d) { devices = v }
        writePhonesFile()
    }

    func noteAddress(_ ip: String, deviceId: String) {
        locked {
            guard let i = devices.firstIndex(where: { $0.id == deviceId }), devices[i].lastAddress != ip else { return }
            devices[i].lastAddress = ip
            saveDevices()
        }
    }

    /// One IPv4 address per line, read by the sleep helper (call with lock held, or from init).
    private func writePhonesFile() {
        let text = devices.compactMap(\.lastAddress).joined(separator: "\n") + "\n"
        try? text.write(to: Store.phonesURL, atomically: true, encoding: .utf8)
    }

    private static func newCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    // MARK: Settings mirrored for the network thread

    var inboxURL: URL {
        get { locked { _inboxURL } }
        set { locked { _inboxURL = newValue } }
    }

    /// Wake timetable while asleep, shared with phones so they sync at the right moments.
    var sleepSchedule: SleepSchedule? {
        get { locked { _sleepSchedule } }
        set { locked { _sleepSchedule = newValue } }
    }

    // MARK: Pairing

    var pairingCode: String { locked { _pairingCode } }

    /// Swaps a valid pairing code for a new long-lived device token.
    func redeemPairingCode(_ code: String, deviceName: String) -> PairedDevice? {
        locked { () -> PairedDevice? in
            guard code == _pairingCode else {
                failedPairAttempts += 1
                if failedPairAttempts >= 5 { _pairingCode = Store.newCode(); failedPairAttempts = 0 }
                return nil
            }
            let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            let device = PairedDevice(id: UUID().uuidString, name: deviceName, token: token, pairedAt: Date())
            devices.append(device)
            _pairingCode = Store.newCode()
            failedPairAttempts = 0
            saveDevices()
            return device
        }
    }

    func device(forToken token: String?) -> PairedDevice? {
        guard let token, !token.isEmpty else { return nil }
        return locked { devices.first { $0.token == token } }
    }

    func allDevices() -> [PairedDevice] { locked { devices } }

    func saveSettings(_ json: String, deviceId: String) {
        locked {
            guard let i = devices.firstIndex(where: { $0.id == deviceId }) else { return }
            devices[i].settings = json
            saveDevices()
        }
    }

    /// Hands an older phone record (its settings and its history of received photos)
    /// to a newly paired install: the old record takes over the new token.
    func adopt(oldDeviceId: String, into newDevice: PairedDevice) -> PairedDevice? {
        locked { () -> PairedDevice? in
            guard oldDeviceId != newDevice.id,
                  let old = devices.firstIndex(where: { $0.id == oldDeviceId }) else { return nil }
            devices[old].token = newDevice.token
            devices[old].name = newDevice.name
            devices[old].pairedAt = Date()
            let adopted = devices[old]
            devices.removeAll { $0.id == newDevice.id }
            saveDevices()
            return adopted
        }
    }

    func removeDevice(id: String) {
        locked { devices.removeAll { $0.id == id }; saveDevices() }
    }

    // MARK: Entries

    /// The phone's own key (folder/name|size), without the "<device id>/" prefix.
    private static func rawKey(_ fullKey: String) -> Substring {
        guard let slash = fullKey.firstIndex(of: "/") else { return Substring(fullKey) }
        return fullKey[fullKey.index(after: slash)...]
    }

    /// Keys the Mac has from no pairing at all. A photo received under an earlier pairing
    /// (a reinstall, or "Start fresh") counts as received, so it's never imported twice.
    func missing(_ keys: [String], deviceId: String) -> [String] {
        locked {
            let known = Set(entries.keys.map { Store.rawKey($0) })
            return keys.filter { !known.contains(Substring($0)) }
        }
    }

    /// An existing entry for this photo under any pairing.
    func entry(anyDeviceFor key: String) -> (key: String, entry: Entry)? {
        locked {
            entries.first { Store.rawKey($0.key) == Substring(key) }.map { (key: $0.key, entry: $0.value) }
        }
    }

    func entry(_ key: String) -> Entry? { locked { entries[key] } }

    func remove(_ key: String) {
        locked { entries[key] = nil; saveEntries() }
    }

    func put(_ key: String, _ entry: Entry) {
        locked { entries[key] = entry; saveEntries() }
    }

    func update(_ key: String, _ change: (inout Entry) -> Void) {
        locked {
            guard var e = entries[key] else { return }
            change(&e)
            entries[key] = e
            saveEntries()
        }
    }

    func updateAll(where match: (Entry) -> Bool, _ change: (inout Entry) -> Void) {
        locked {
            for (k, var e) in entries where match(e) { change(&e); entries[k] = e }
            saveEntries()
        }
    }

    /// Keys matching a condition, oldest first.
    func keys(where match: (Entry) -> Bool) -> [String] {
        locked {
            entries.filter { match($0.value) }
                .sorted { ($0.value.dateTaken ?? $0.value.receivedAt) < ($1.value.dateTaken ?? $1.value.receivedAt) }
                .map(\.key)
        }
    }

    /// Keys and paths of files that should still be in the inbox.
    func inboxFiles() -> [(key: String, path: String)] {
        locked { entries.filter { !$0.value.fileRemoved }.map { (key: $0.key, path: $0.value.filePath) } }
    }

    /// Records files that are gone from the inbox (e.g. deleted in Finder).
    func markRemoved(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        locked {
            for k in keys { entries[k]?.fileRemoved = true }
            saveEntries()
        }
    }

    func counts() -> Counts {
        locked { () -> Counts in
            var c = Counts()
            for e in entries.values {
                c.total += 1
                switch e.state {
                case .received: c.pending += 1
                case .imported: c.imported += 1; if !e.fileRemoved { c.removable += 1 }
                case .failed: c.failed += 1
                }
            }
            return c
        }
    }

    // MARK: Persistence (call with lock held)

    private func saveEntries() {
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: entriesURL, options: .atomic) }
    }

    private func saveDevices() {
        writePhonesFile()
        if let d = try? JSONEncoder().encode(devices) {
            try? d.write(to: devicesURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: devicesURL.path)
        }
    }
}
