import XCTest
@testable import DroidDropMac

/// Runs the real HTTP server and talks to it like a phone does.
final class SyncServiceTests: XCTestCase {
    var dir: URL!
    var store: Store!
    var service: SyncService!
    var port: UInt16 = 0

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("SyncTests-\(UUID().uuidString)")
        store = Store(inboxURL: dir.appendingPathComponent("inbox"), directory: dir, pairingCode: "222222")
        service = SyncService(store: store, macName: "Test Mac \(UUID().uuidString.prefix(6))")
        let ready = expectation(description: "server ready")
        let box = PortBox()
        service.onEvent = { event in
            if case let .server(_, p) = event, let p, box.set(p) { ready.fulfill() }
        }
        service.start(port: 0)
        await fulfillment(of: [ready], timeout: 10)
        port = box.port
    }

    final class PortBox: @unchecked Sendable {
        private let lock = NSLock(); private(set) var port: UInt16 = 0
        func set(_ p: UInt16) -> Bool { lock.lock(); defer { lock.unlock() }; if port != 0 { return false }; port = p; return true }
    }

    private func call(_ method: String, _ path: String, token: String? = nil, json: [String: Any]? = nil,
                      body: Data? = nil, headers: [String: String] = [:]) async throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        r.httpMethod = method
        if let token { r.setValue(token, forHTTPHeaderField: "X-PhotoSync-Token") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let json { r.httpBody = try JSONSerialization.data(withJSONObject: json) }
        if let body { r.httpBody = body }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((resp as! HTTPURLResponse).statusCode, obj)
    }

    func testFullPhoneConversation() async throws {
        let (pingCode, ping) = try await call("GET", "/ping")
        XCTAssertEqual(pingCode, 200)
        XCTAssertEqual(ping["app"] as? String, "PhotoSync")

        let (bad, _) = try await call("POST", "/pair", json: ["code": "999999", "deviceName": "P"])
        XCTAssertEqual(bad, 403)
        let (ok, pair) = try await call("POST", "/pair", json: ["code": "222222", "deviceName": "Pixel"])
        XCTAssertEqual(ok, 200)
        let token = try XCTUnwrap(pair["token"] as? String)

        let (unauth, _) = try await call("POST", "/check", token: "wrong", json: ["keys": ["a"]])
        XCTAssertEqual(unauth, 401)

        let key = "DCIM/Camera/IMG 1.jpg|4"
        let (_, check) = try await call("POST", "/check", token: token, json: ["keys": [key]])
        XCTAssertEqual(check["missing"] as? [String], [key])

        let headers = ["X-Key": key.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!,
                       "X-Filename": "IMG%201.jpg", "X-Mime": "image/jpeg", "X-Date-Taken": "1734600000000"]
        let (up, _) = try await call("PUT", "/upload", token: token, body: Data([1, 2, 3, 4]), headers: headers)
        XCTAssertEqual(up, 200)
        let saved = dir.appendingPathComponent("inbox/Pixel/IMG 1.jpg")
        XCTAssertEqual(try Data(contentsOf: saved), Data([1, 2, 3, 4]))

        let (_, dup) = try await call("PUT", "/upload", token: token, body: Data([1, 2, 3, 4]), headers: headers)
        XCTAssertEqual(dup["duplicate"] as? Bool, true)
        let (_, check2) = try await call("POST", "/check", token: token, json: ["keys": [key]])
        XCTAssertEqual(check2["missing"] as? [String], [])

        let (done, _) = try await call("POST", "/done", token: token, json: [:])
        XCTAssertEqual(done, 200)

        // Over the cable, phones come from this Mac itself. That isn't where to find them on Wi-Fi.
        let phone = try XCTUnwrap(store.allDevices().first)
        XCTAssertNotNil(phone.lastSeen)
        XCTAssertNil(phone.lastAddress)
        store.noteContact(deviceId: phone.id, address: "192.168.1.50")
        _ = try await call("POST", "/check", token: token, json: ["keys": [key]])
        XCTAssertEqual(store.allDevices().first?.lastAddress, "192.168.1.50")
    }

    func testBigUploadIsStreamedToDisk() async throws {
        let (_, pair) = try await call("POST", "/pair", json: ["code": "222222", "deviceName": "Big"])
        let token = pair["token"] as! String
        let big = Data((0..<20_000_000).map { UInt8($0 % 251) })
        let (code, _) = try await call("PUT", "/upload", token: token, body: big,
                                       headers: ["X-Key": "DCIM/v.mp4%7C20000000", "X-Filename": "v.mp4", "X-Mime": "video/mp4"])
        XCTAssertEqual(code, 200)
        let saved = dir.appendingPathComponent("inbox/Big/v.mp4")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: saved.path)[.size] as? Int), 20_000_000)
    }

    func testBurstFramesRememberTheirBurst() async throws {
        let (_, pair) = try await call("POST", "/pair", json: ["code": "222222", "deviceName": "Burst"])
        let token = pair["token"] as! String
        let (code, _) = try await call("PUT", "/upload", token: token, body: Data([9, 9]),
            headers: ["X-Key": "DCIM/Camera/20261221_091500_002.jpg%7C2", "X-Filename": "20261221_091500_002.jpg",
                      "X-Mime": "image/jpeg", "X-Burst-Id": "20261221_091500"])
        XCTAssertEqual(code, 200)
        let entry = store.entry(anyDeviceFor: "DCIM/Camera/20261221_091500_002.jpg|2")?.entry
        XCTAssertEqual(entry?.burstId, "20261221_091500")
        XCTAssertTrue(AppModel.burstAlbumName("20261221_091500").hasPrefix("Burst "))
        XCTAssertTrue(AppModel.burstAlbumName("20261221_091500").contains("2026"))
    }
}
