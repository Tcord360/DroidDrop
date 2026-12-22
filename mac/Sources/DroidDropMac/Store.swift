import Foundation

enum EntryState: String, Codable {
    case received   // file is in the inbox, not yet in Photos
    case imported   // added to Photos
    case failed     // Photos refused it (file stays in the inbox)
}

/// One photo or video received from a phone.
struct Entry: Codable, Equatable {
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
    /** Set for burst frames the phone wants grouped: "20261221_091500". */
    var burstId: String? = nil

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
    var phoneMinBattery: Int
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
    /// Last time the phone talked to this Mac.
    var lastSeen: Date?
}

/// Thread-safe, disk-backed record of paired phones and everything received.
///
/// The history can hold tens of thousands of entries, so changes are appended to a
/// small journal file instead of rewriting everything each time; the journal is folded
/// into the main file now and then (and when the app quits).
final class Store: @unchecked Sendable {
    struct Counts: Equatable {
        var total = 0, pending = 0, imported = 0, failed = 0, removable = 0
    }

    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PhotoSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static var phonesURL: URL { supportDir.appendingPathComponent("phones") }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    /// The phone's own key (folder/name|size) → full key ("<device id>/<key>").
    private var rawIndex: [String: String] = [:]
    private var devices: [PairedDevice] = []
    private var inFlight = Set<String>()
    private var _pairingCode: String
    private let fixedPairingCode: String?
    private var failedPairAttempts = 0
    private var _inboxURL: URL
    private var _sleepSchedule: SleepSchedule?

    private let directory: URL
    private var entriesURL: URL { directory.appendingPathComponent("received.json") }
    private var journalURL: URL { directory.appendingPathComponent("received.journal") }
    private var devicesURL: URL { directory.appendingPathComponent("devices.json") }
    private var phonesFileURL: URL { directory.appendingPathComponent("phones") }
    private var journal: FileHandle?
    private var journalLines = 0
    private static let compactAfter = 5_000

    /// `pairingCode` fixes the pairing code (used by automated tests).
    /// `renamedInbox`: files it knows in the old folder are in the new one, once the old one is gone.
    init(inboxURL: URL, directory: URL = Store.supportDir, pairingCode: String? = nil, renamedInbox: (old: URL, new: URL)? = nil) {
        _inboxURL = inboxURL
        self.directory = directory
        fixedPairingCode = pairingCode
        _pairingCode = pairingCode ?? Store.randomCode()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: entriesURL), let e = try? dec.decode([String: Entry].self, from: d) { entries = e }
        replayJournal()
        var moved = false
        if let r = renamedInbox, !FileManager.default.fileExists(atPath: r.old.path) {
            let old = r.old.path + "/"
            for (key, entry) in entries where entry.filePath.hasPrefix(old) {
                entries[key]!.filePath = r.new.path + "/" + entry.filePath.dropFirst(old.count)
                moved = true
            }
        }
        for k in entries.keys { rawIndex[String(Store.rawKey(k))] = k }
        if let d = try? Data(contentsOf: devicesURL), let v = try? dec.decode([PairedDevice].self, from: d) { devices = v }
        writePhonesFile()
        if journalLines > 0 || moved { compact() }
    }

    private func nextCode() -> String { fixedPairingCode ?? Store.randomCode() }
    private static func randomCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }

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
                if failedPairAttempts >= 5 { _pairingCode = nextCode(); failedPairAttempts = 0 }
                return nil
            }
            let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            let device = PairedDevice(id: UUID().uuidString, name: deviceName, token: token,
                                      pairedAt: Date(), lastSeen: Date())
            devices.append(device)
            _pairingCode = nextCode()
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

    /// Records that a phone was just in touch (and from where). Saved at most once a minute.
    func noteContact(deviceId: String, address: String?) {
        locked {
            guard let i = devices.firstIndex(where: { $0.id == deviceId }) else { return }
            let now = Date()
            let addressChanged = address != nil && devices[i].lastAddress != address
            let stale = now.timeIntervalSince(devices[i].lastSeen ?? .distantPast) > 60
            if let address { devices[i].lastAddress = address }
            devices[i].lastSeen = now
            if addressChanged || stale { saveDevices() }
        }
    }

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
            devices[old].lastSeen = Date()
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
    static func rawKey(_ fullKey: String) -> Substring {
        guard let slash = fullKey.firstIndex(of: "/") else { return Substring(fullKey) }
        return fullKey[fullKey.index(after: slash)...]
    }

    /// Keys the Mac has from no pairing at all. A photo received under an earlier pairing
    /// (a reinstall, or "Start fresh") counts as received, so it's never imported twice.
    func missing(_ keys: [String], deviceId: String) -> [String] {
        locked { keys.filter { rawIndex[$0] == nil } }
    }

    /// An existing entry for this photo under any pairing.
    func entry(anyDeviceFor key: String) -> (key: String, entry: Entry)? {
        locked {
            guard let full = rawIndex[key], let e = entries[full] else { return nil }
            return (key: full, entry: e)
        }
    }

    /// Claims a photo for one upload at a time, so two overlapping syncs can't both deliver it.
    func beginUpload(_ key: String) -> Bool { locked { inFlight.insert(key).inserted } }
    func endUpload(_ key: String) { locked { _ = inFlight.remove(key) } }

    func entry(_ key: String) -> Entry? { locked { entries[key] } }

    func remove(_ key: String) {
        locked { setEntry(nil, for: key) }
    }

    func put(_ key: String, _ entry: Entry) {
        locked { setEntry(entry, for: key) }
    }

    func update(_ key: String, _ change: (inout Entry) -> Void) {
        locked {
            guard var e = entries[key] else { return }
            change(&e)
            setEntry(e, for: key)
        }
    }

    func updateAll(where match: (Entry) -> Bool, _ change: (inout Entry) -> Void) {
        locked {
            for (k, var e) in entries where match(e) { change(&e); setEntry(e, for: k) }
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

    func hasPending() -> Bool { locked { entries.values.contains { $0.state == .received } } }
    func hasPendingBursts() -> Bool { locked { entries.values.contains { $0.state == .received && $0.burstId != nil } } }

    /// Keys and paths of files that should still be in the inbox.
    func inboxFiles() -> [(key: String, path: String)] {
        locked { entries.filter { !$0.value.fileRemoved }.map { (key: $0.key, path: $0.value.filePath) } }
    }

    /// Records files that are gone from the inbox (e.g. deleted in Finder).
    func markRemoved(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        locked {
            for k in keys {
                guard var e = entries[k] else { continue }
                e.fileRemoved = true
                setEntry(e, for: k)
            }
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

    /// Folds the journal into the main file. Called on quit; safe to call any time.
    func flush() { locked { if journalLines > 0 { compact() } } }

    // MARK: Persistence (call with lock held)

    private struct JournalLine: Codable {
        let k: String
        let e: Entry?   // nil = removed
    }

    private func setEntry(_ entry: Entry?, for key: String) {
        let raw = String(Store.rawKey(key))
        if let entry {
            entries[key] = entry
            rawIndex[raw] = key
        } else {
            entries[key] = nil
            if rawIndex[raw] == key { rawIndex[raw] = nil }
        }
        appendJournal(JournalLine(k: key, e: entry))
    }

    private func appendJournal(_ line: JournalLine) {
        guard var data = try? JSONEncoder().encode(line) else { return }
        data.append(0x0A)
        if journal == nil {
            if !FileManager.default.fileExists(atPath: journalURL.path) {
                FileManager.default.createFile(atPath: journalURL.path, contents: nil)
            }
            journal = try? FileHandle(forWritingTo: journalURL)
            _ = try? journal?.seekToEnd()
        }
        try? journal?.write(contentsOf: data)
        journalLines += 1
        if journalLines >= Store.compactAfter { compact() }
    }

    private func replayJournal() {
        guard let data = try? Data(contentsOf: journalURL) else { return }
        let dec = JSONDecoder()
        for line in data.split(separator: 0x0A) {
            // A half-written last line (crash mid-write) is simply skipped.
            guard let j = try? dec.decode(JournalLine.self, from: Data(line)) else { continue }
            entries[j.k] = j.e
            journalLines += 1
        }
    }

    private func compact() {
        guard let d = try? JSONEncoder().encode(entries), (try? d.write(to: entriesURL, options: .atomic)) != nil else { return }
        try? journal?.close()
        journal = nil
        try? FileManager.default.removeItem(at: journalURL)
        journalLines = 0
    }

    private func saveDevices() {
        writePhonesFile()
        if let d = try? JSONEncoder().encode(devices) {
            try? d.write(to: devicesURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: devicesURL.path)
        }
    }

    /// One IPv4 address per line, read by the sleep helper.
    private func writePhonesFile() {
        let text = devices.compactMap(\.lastAddress).joined(separator: "\n") + "\n"
        try? text.write(to: phonesFileURL, atomically: true, encoding: .utf8)
    }
}
