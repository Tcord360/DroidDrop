import XCTest
@testable import DroidDropMac

final class StoreTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("StoreTests-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() -> Store { Store(inboxURL: dir.appendingPathComponent("inbox"), directory: dir, pairingCode: "111111") }

    private func entry(_ name: String, _ state: EntryState = .received) -> Entry {
        Entry(filePath: "/tmp/\(name)", device: "Phone", originalName: name, mime: "image/jpeg", dateTaken: Date(),
              receivedAt: Date(), state: state, assetId: nil, error: nil, fileRemoved: false)
    }

    func testPairingAndLockout() {
        let s = makeStore()
        XCTAssertNil(s.redeemPairingCode("000000", deviceName: "x"))
        let d = s.redeemPairingCode("111111", deviceName: "Pixel")
        XCTAssertNotNil(d)
        XCTAssertEqual(s.device(forToken: d!.token)?.name, "Pixel")
        XCTAssertNil(s.device(forToken: "nope"))
    }

    func testDedupeAcrossPairings() {
        let s = makeStore()
        s.put("devA/DCIM/a.jpg|10", entry("a.jpg"))
        XCTAssertEqual(s.missing(["DCIM/a.jpg|10", "DCIM/b.jpg|20"], deviceId: "devB"), ["DCIM/b.jpg|20"])
        XCTAssertEqual(s.entry(anyDeviceFor: "DCIM/a.jpg|10")?.key, "devA/DCIM/a.jpg|10")
        s.remove("devA/DCIM/a.jpg|10")
        XCTAssertEqual(s.missing(["DCIM/a.jpg|10"], deviceId: "devB"), ["DCIM/a.jpg|10"])
    }

    func testHistorySurvivesRestartAndCrash() throws {
        do {
            let s = makeStore()
            for i in 0..<50 { s.put("dev/k\(i)|1", entry("k\(i)")) }
            s.update("dev/k3|1") { $0.state = .imported }
            s.remove("dev/k4|1")
        }
        // Simulate a crash in the middle of writing a journal line.
        let journal = dir.appendingPathComponent("received.journal")
        if let h = try? FileHandle(forWritingTo: journal) { _ = try? h.seekToEnd(); try h.write(contentsOf: Data("{\"k\":\"dev/broken".utf8)); try h.close() }

        let s2 = makeStore()
        XCTAssertEqual(s2.counts().total, 49)
        XCTAssertEqual(s2.entry("dev/k3|1")?.state, .imported)
        XCTAssertNil(s2.entry("dev/k4|1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path), "journal folded into the main file")
        XCTAssertEqual(s2.missing(["k10|1", "zzz|1"], deviceId: "other"), ["zzz|1"])
    }

    func testRestoreHandsOverHistory() {
        let s = makeStore()
        let old = s.redeemPairingCode("111111", deviceName: "Phone")!
        s.saveSettings("{\"cameraOnly\":true}", deviceId: old.id)
        s.put("\(old.id)/DCIM/x.jpg|5", entry("x.jpg"))
        let fresh = s.redeemPairingCode("111111", deviceName: "Phone")!
        let adopted = s.adopt(oldDeviceId: old.id, into: fresh)
        XCTAssertEqual(adopted?.id, old.id)
        XCTAssertEqual(adopted?.token, fresh.token)
        XCTAssertEqual(s.allDevices().count, 1)
        XCTAssertNil(s.device(forToken: old.token))
        XCTAssertEqual(s.device(forToken: fresh.token)?.settings, "{\"cameraOnly\":true}")
    }

    func testUploadClaimIsExclusive() {
        let s = makeStore()
        XCTAssertTrue(s.beginUpload("k"))
        XCTAssertFalse(s.beginUpload("k"))
        s.endUpload("k")
        XCTAssertTrue(s.beginUpload("k"))
    }

    func testManyEntriesStayFast() {
        let s = makeStore()
        measure {
            for i in 0..<2_000 { s.put("dev/bulk\(i)-\(UUID().uuidString)|1", entry("b")) }
            _ = s.missing((0..<2_000).map { "nope\($0)" }, deviceId: "x")
        }
    }

    func testIntelMacsGetTheirFamilyName() {
        XCTAssertEqual(MacInfo.family(of: "MacBookAir9,1"), "MacBook Air")
        XCTAssertEqual(MacInfo.family(of: "iMac20,2"), "iMac")
        XCTAssertEqual(MacInfo.family(of: "VirtualMac2,1"), "Mac")
    }

    @MainActor
    func testRenamedInboxKeepsItsPhotos() throws {
        let fm = FileManager.default
        let old = dir.appendingPathComponent("PhotoSync Inbox"), new = dir.appendingPathComponent("DroidDrop Inbox")
        try fm.createDirectory(at: old.appendingPathComponent("Phone"), withIntermediateDirectories: true)
        try Data("photo".utf8).write(to: old.appendingPathComponent("Phone/a.jpg"))
        do {
            let s = makeStore()
            var inside = entry("a.jpg"); inside.filePath = old.path + "/Phone/a.jpg"
            s.put("dev/a|5", inside)
            s.put("dev/b|5", entry("b.jpg")) // somewhere else
        }
        let suite = "StoreTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }

        // A folder of the user's own choice stays.
        d.set("/tmp/elsewhere", forKey: "inbox")
        AppModel.renameInbox(old, to: new, d)
        XCTAssertTrue(fm.fileExists(atPath: old.path))

        d.set(old.path, forKey: "inbox")
        AppModel.renameInbox(old, to: new, d)
        XCTAssertEqual(d.string(forKey: "inbox"), new.path)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        for _ in 0..<2 { // also when it starts again
            let s = Store(inboxURL: new, directory: dir, pairingCode: "111111", renamedInbox: (old, new))
            let path = try XCTUnwrap(s.entry("dev/a|5")?.filePath)
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "photo")
            XCTAssertEqual(s.entry("dev/b|5")?.filePath, "/tmp/b.jpg")
        }
    }
}
