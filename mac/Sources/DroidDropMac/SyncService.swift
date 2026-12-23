import Foundation

/// The phone-facing API. Runs on network threads; reports back to the UI through `onEvent`.
///
///   GET  /ping                      → {"app":"PhotoSync","name":…}
///   POST /pair   {"code","deviceName"} → {"token","name"}
///   POST /check  {"keys":[…]}       → {"missing":[…]}           (needs X-PhotoSync-Token)
///   POST /link   {"id"}             → {"port"}                  (needs X-PhotoSync-Token; lets
///        the phone with this id pair for the encrypted connection, see LinkServer)
///   PUT  /upload  raw file body     → {"ok":true}                (needs X-PhotoSync-Token,
///        headers X-Key, X-Filename (URL-encoded), X-Mime, X-Date-Taken (epoch ms))
final class SyncService: @unchecked Sendable {
    enum Event: Sendable {
        case server(status: String, port: UInt16?)
        case paired(device: String)
        case pairingChanged
        case received(device: String, file: String)
        case restored(device: String)
        case phoneDone
    }

    static let preferredPort: UInt16 = 8765
    static let tokenHeader = "x-photosync-token"

    let store: Store
    let macName: String
    var onEvent: (@Sendable (Event) -> Void)?
    private var server: HTTPServer?
    private let link: LinkServer?
    private let portLock = NSLock()
    private var _port: UInt16?
    /// Where phones reach it, once it's listening. Safe to read from any thread.
    var port: UInt16? { portLock.lock(); defer { portLock.unlock() }; return _port }

    init(store: Store, macName: String, link: LinkServer? = nil) {
        self.store = store
        self.macName = macName
        self.link = link
    }

    func start(port: UInt16 = SyncService.preferredPort) {
        let server = HTTPServer(
            tempDir: Store.supportDir.appendingPathComponent("incoming", isDirectory: true),
            gate: { [unowned self] method, path, headers in self.gate(method, path, headers) },
            handler: { [unowned self] request in self.handle(request) }
        )
        server.onState = { [weak self] status, port in
            guard let self else { return }
            self.portLock.lock(); self._port = port; self.portLock.unlock()
            self.onEvent?(.server(status: status, port: port))
        }
        server.start(port: port, serviceName: macName)
        self.server = server
    }

    // MARK: Routing

    private func gate(_ method: String, _ path: String, _ headers: [String: String]) -> HTTPResponse? {
        let allowed: [String: Set<String>] = [
            "/ping": ["GET"], "/pair": ["POST"], "/check": ["POST"], "/upload": ["PUT", "POST"],
            "/settings": ["POST"], "/restore": ["POST"], "/done": ["POST"], "/link": ["POST"],
        ]
        guard let methods = allowed[path] else { return .error("Not found", status: 404) }
        guard methods.contains(method) else { return .error("Method not allowed", status: 405) }
        if path != "/ping" && path != "/pair" {
            guard store.device(forToken: headers[Self.tokenHeader]) != nil else {
                return .error("This phone isn't paired with this Mac", status: 401)
            }
        }
        return nil
    }

    private func handle(_ r: HTTPRequest) -> HTTPResponse {
        ActivityStamp.touch()
        if let device = store.device(forToken: r.header(Self.tokenHeader)) {
            store.noteContact(deviceId: device.id, // Over the cable it seems to come from this Mac itself.
                              address: r.remoteIPv4.flatMap { $0.hasPrefix("127.") ? nil : $0 })
        }
        switch r.path {
        case "/ping":
            var info: [String: Any] = ["app": "PhotoSync", "name": macName, "version": 1]
            if let s = store.sleepSchedule {
                info["sleepSync"] = ["intervalMinutes": s.intervalMinutes, "windowSeconds": s.windowSeconds,
                                     "requirePhoneCharging": s.requirePhoneCharging,
                                     "phoneMinBattery": s.phoneMinBattery]
            }
            if let port = link?.port { info["link"] = Int(port) }
            return .json(info)
        case "/pair": return pair(r)
        case "/check": return check(r)
        case "/upload": return upload(r)
        case "/settings": return saveSettings(r)
        case "/restore": return restore(r)
        case "/link": return openLink(r)
        case "/done":
            onEvent?(.phoneDone)
            return .json(["ok": true])
        default: return .error("Not found", status: 404)
        }
    }

    // MARK: Endpoints

    private func pair(_ r: HTTPRequest) -> HTTPResponse {
        guard let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any],
              let code = json["code"] as? String else {
            return .error("Bad request", status: 400)
        }
        let rawName = (json["deviceName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? "Android phone" : String(rawName.prefix(60))
        guard let device = store.redeemPairingCode(code.trimmingCharacters(in: .whitespaces), deviceName: name) else {
            onEvent?(.pairingChanged)
            return .error("Wrong pairing code", status: 403)
        }
        onEvent?(.paired(device: device.name))
        // Earlier installs this phone could restore from, newest first.
        let previous = store.allDevices()
            .filter { $0.id != device.id }
            .sorted { $0.pairedAt > $1.pairedAt }
            .map { d -> [String: Any] in
                ["id": d.id, "name": d.name,
                 "pairedAt": Int(d.pairedAt.timeIntervalSince1970 * 1000),
                 "hasSettings": d.settings != nil]
            }
        return .json(["token": device.token, "name": macName, "previous": previous])
    }

    private func saveSettings(_ r: HTTPRequest) -> HTTPResponse {
        guard let device = store.device(forToken: r.header(Self.tokenHeader)) else {
            return .error("Not paired", status: 401)
        }
        guard r.body.count < 16 * 1024,
              (try? JSONSerialization.jsonObject(with: r.body)) is [String: Any],
              let json = String(data: r.body, encoding: .utf8) else {
            return .error("Bad request", status: 400)
        }
        store.saveSettings(json, deviceId: device.id)
        return .json(["ok": true])
    }

    private func openLink(_ r: HTTPRequest) -> HTTPResponse {
        guard let device = store.device(forToken: r.header(Self.tokenHeader)) else {
            return .error("Not paired", status: 401)
        }
        guard let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any],
              let id = json["id"] as? String, !id.isEmpty, id.count <= 64 else {
            return .error("Bad request", status: 400)
        }
        guard let link, let port = link.port else { return .error("Not ready yet, try again in a moment", status: 503) }
        link.invite(phoneID: id, deviceID: device.id)
        return .json(["port": Int(port)])
    }

    private func restore(_ r: HTTPRequest) -> HTTPResponse {
        guard let device = store.device(forToken: r.header(Self.tokenHeader)) else {
            return .error("Not paired", status: 401)
        }
        guard let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any],
              let fromId = json["fromDeviceId"] as? String,
              let adopted = store.adopt(oldDeviceId: fromId, into: device) else {
            return .error("That phone record doesn't exist on this Mac", status: 404)
        }
        let settings = adopted.settings
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [String: Any]()
        onEvent?(.restored(device: adopted.name))
        return .json(["name": macName, "settings": settings])
    }

    private func check(_ r: HTTPRequest) -> HTTPResponse {
        guard let device = store.device(forToken: r.header(Self.tokenHeader)) else {
            return .error("Not paired", status: 401)
        }
        guard let json = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any],
              let keys = json["keys"] as? [String] else {
            return .error("Bad request", status: 400)
        }
        return .json(["missing": store.missing(keys, deviceId: device.id)])
    }

    private func upload(_ r: HTTPRequest) -> HTTPResponse {
        guard let device = store.device(forToken: r.header(Self.tokenHeader)) else {
            return .error("Not paired", status: 401)
        }
        guard let tmp = r.bodyFile,
              let key = r.header("x-key")?.removingPercentEncoding, !key.isEmpty else {
            return .error("Bad request", status: 400)
        }
        let name = Self.safeName(r.header("x-filename")?.removingPercentEncoding ?? "", fallback: "photo")
        let mime = r.header("x-mime") ?? "application/octet-stream"
        let burstId = r.header("x-burst-id")?.removingPercentEncoding.flatMap { $0.isEmpty ? nil : String($0.prefix(40)) }
        let taken = Double(r.header("x-date-taken") ?? "").flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        let fullKey = "\(device.id)/\(key)"
        // Two overlapping syncs sending the same photo: only the first one counts.
        guard store.beginUpload(key) else { return .json(["ok": true, "duplicate": true]) }
        defer { store.endUpload(key) }

        if let found = store.entry(anyDeviceFor: key) {
            if found.entry.state != .failed { return .json(["ok": true, "duplicate": true]) }
            // Re-sent after a failed import: replace the old copy.
            try? FileManager.default.removeItem(atPath: found.entry.filePath)
            if found.key != fullKey { store.remove(found.key) }
        }

        let fm = FileManager.default
        let folder = store.inboxURL.appendingPathComponent(Self.safeName(device.name, fallback: "Android"), isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let dest = Self.uniqueURL(in: folder, name: name)
            try fm.moveItem(at: tmp, to: dest)
            store.put(fullKey, Entry(
                filePath: dest.path, device: device.name, originalName: name, mime: mime,
                dateTaken: taken, receivedAt: Date(), state: .received,
                assetId: nil, error: nil, fileRemoved: false, burstId: burstId
            ))
        } catch {
            return .error("Couldn't save the file on the Mac: \(error.localizedDescription)", status: 500)
        }
        onEvent?(.received(device: device.name, file: name))
        return .json(["ok": true])
    }

    // MARK: Helpers

    static func safeName(_ s: String, fallback: String) -> String {
        var n = (s as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while n.hasPrefix(".") { n.removeFirst() }
        return n.isEmpty ? fallback : n
    }

    static func uniqueURL(in dir: URL, name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var url = dir.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return url
    }
}
