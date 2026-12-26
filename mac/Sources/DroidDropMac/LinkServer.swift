// The encrypted, always-open connection to phones: notifications, files, battery and ringing.
// Phones learn the port from /ping and ask to connect with /link (SyncService); everything after
// that goes over this connection. README.md lists the messages.
//
// Everything here runs on one private queue; callbacks arrive on the main queue.

import CryptoKit
import Foundation
import Network

struct LinkedPhone: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var key: Data
    var pairedAt: Date
    /// The phone's record for photos (PairedDevice.id), so unpairing removes both.
    var deviceID: String
}

/// A phone that wants to connect; both screens show `code`.
struct LinkRequest: Identifiable, Equatable {
    let id: UUID
    let name: String
    let code: String
}

/// A file on its way to or from a phone.
struct LinkTransfer: Identifiable, Equatable {
    enum State: Equatable { case waiting, moving, done, failed(String) }
    let id: String
    let phoneID: String
    let name: String
    let size: Int64
    let toPhone: Bool
    var moved: Int64 = 0
    var state = State.waiting
    /// Whether it may go over Bluetooth. Otherwise it waits for something faster.
    var mayBeSlow = true
}

/// Something that has a connection of its own, like video. Called on the server's queue.
protocol LinkStream: AnyObject {
    /// `send` calls back once the network took the message. `close` hangs up.
    func opened(send: @escaping (LinkMessage, (() -> Void)?) -> Void, close: @escaping () -> Void)
    func received(_ message: LinkMessage)
    func closed()
}

final class LinkServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 8768
    /// Largest message accepted once a phone has proven who it is.
    static let maxFrame = 4 * 1024 * 1024
    static let chunkSize = 512 * 1024
    /// Over Bluetooth, files go in small pieces with little underway, so a notification doesn't end up behind a whole file.
    static let slowChunk = 16 * 1024, slowUnderway: Int64 = 48 * 1024

    // Set before start(); called on the main queue.
    var onOnline: ((_ online: Set<String>, _ byBluetooth: Set<String>) -> Void)?
    var onPairRequest: ((LinkRequest?) -> Void)?
    var onPaired: ((LinkedPhone) -> Void)?
    var onMessage: ((LinkMessage, LinkedPhone) -> Void)?
    var onTransfer: ((LinkTransfer) -> Void)?
    /// A complete file from a phone, still in the temporary folder. Answer with `confirmFile`.
    var onFile: ((LinkTransfer, URL) -> Void)?
    /// Connections the phone opens without being asked, by name. Called on the server's queue.
    var onStream: ((_ name: String) -> LinkStream?)?

    private let queue = DispatchQueue(label: "dropdroid.link")
    private let macID: String
    private let macName: String
    private let tempDir: URL
    private var phones: [String: LinkedPhone] = [:]
    private var listener: NWListener?
    private var links: [UUID: Link] = [:]
    /// Phones that asked to connect over the paired photo connection → until when, and their record.
    private var invited: [String: (until: Date, deviceID: String)] = [:]
    private var outbox: [String: [Outgoing]] = [:]
    /// Files that arrived; a phone that missed the confirmation sends them again.
    private var received: Set<String> = []
    private var sweeper: DispatchSourceTimer?
    /// Phones whose storage is open on this Mac → where macOS connects to it.
    private var doors: [String: Door] = [:]
    /// Connections from macOS that wait for the phone to pick them up, by the id the phone was given.
    private var visitors: [String: Visitor] = [:]
    /// Streams that wait for the phone to connect, by the id it was given.
    private var awaited: [String: (phoneID: String, stream: LinkStream, until: Date)] = [:]

    /// Where the other names lead that a phone may ask for in a connection that can change ways.
    var steadyPort: @Sendable (String) -> UInt16? = { _ in nil }
    private lazy var steady = SteadyServer(queue: queue, port: { [weak self] name in name == "link" ? self?.port : self?.steadyPort(name) },
                                           address: { [weak self] in self?.port })

    private let portLock = NSLock()
    private var _port: UInt16?
    /// Where phones connect, once it's listening. Safe to read from any thread.
    var port: UInt16? {
        get { portLock.lock(); defer { portLock.unlock() }; return _port }
        set { portLock.lock(); _port = newValue; portLock.unlock() }
    }

    init(macID: String, macName: String, phones: [LinkedPhone], tempDir: URL) {
        self.macID = macID
        self.macName = macName
        self.tempDir = tempDir
        for p in phones { self.phones[p.id] = p }
        try? FileManager.default.removeItem(at: tempDir) // left over from an interrupted transfer
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    // MARK: Control

    func start(port: UInt16? = LinkServer.defaultPort) {
        queue.async { self.listen(on: port) }
    }

    func stop() {
        queue.async {
            self.sweeper?.cancel()
            self.sweeper = nil
            self.listener?.cancel()
            self.listener = nil
            self.port = nil
            for link in Array(self.links.values) { self.drop(link) }
            for id in Array(self.doors.keys) { self.shutDoor(id) }
            self.steady.stop()
        }
    }

    /// Lets this phone pair during the next two minutes. The person still compares the codes.
    func invite(phoneID: String, deviceID: String) {
        queue.async { self.invited[phoneID] = (Date().addingTimeInterval(120), deviceID) }
    }

    /// The person compared the codes on this Mac.
    func answerPairing(_ id: UUID, accept: Bool) {
        queue.async {
            guard let link = self.links[id], case .confirming = link.stage else { return }
            guard accept else { return self.drop(link) }
            link.macAccepted = true
            self.send(LinkMessage(["t": "confirm"]), over: link)
            self.finishPairing(link)
        }
    }

    func forget(_ phoneID: String) {
        queue.async {
            self.phones[phoneID] = nil
            self.outbox[phoneID] = nil
            self.shutDoor(phoneID)
            for link in Array(self.links.values) where link.phoneID == phoneID { self.drop(link) }
            self.steady.stop(phoneID)
        }
    }

    /// Sends a message if the phone is connected right now.
    func send(_ header: [String: Any], to phoneID: String) { send(LinkMessage(header), to: phoneID) }

    func send(_ message: LinkMessage, to phoneID: String) {
        queue.async {
            guard let link = self.live(phoneID) else { return }
            self.send(message, over: link)
        }
    }

    /// Queues a file. It goes as soon as the phone is connected, over Bluetooth only with `mayBeSlow`.
    func sendFile(_ url: URL, to phoneID: String, mayBeSlow: Bool = true) {
        queue.async {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let transfer = LinkTransfer(id: UUID().uuidString, phoneID: phoneID, name: url.lastPathComponent,
                                        size: Int64(size), toPhone: true, mayBeSlow: mayBeSlow)
            self.outbox[phoneID, default: []].append(Outgoing(url: url, transfer: transfer))
            self.report(transfer)
            self.sendNextFile(to: phoneID)
        }
    }

    /// The person doesn't want to wait for something faster after all.
    func sendAnyway(_ transferID: String, to phoneID: String) {
        queue.async {
            guard let i = self.outbox[phoneID]?.firstIndex(where: { $0.transfer.id == transferID }) else { return }
            self.outbox[phoneID]![i].transfer.mayBeSlow = true
            self.report(self.outbox[phoneID]![i].transfer)
            self.sendNextFile(to: phoneID)
        }
    }

    /// Tells the phone what became of a file it sent.
    func confirmFile(_ transfer: LinkTransfer, error: String?) {
        queue.async {
            var t = transfer
            if let error { t.state = .failed(error) } else {
                t.state = .done
                self.received.insert(t.id)
            }
            self.report(t)
            guard let link = self.live(t.phoneID) else { return }
            self.answerFile(t.id, error: error, over: link)
        }
    }

    // MARK: Storage

    /// Opens a port that only this Mac can reach and passes everything on to the phone's WebDAV server
    /// (DavServer.kt), encrypted, each connection over one of its own. `base` is the address the phone
    /// insists on, so nothing else on this Mac can guess its way in. `ready` gets the port.
    func openStorage(of phoneID: String, base: String, ready: @escaping (UInt16?) -> Void) {
        queue.async {
            self.shutDoor(phoneID)
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            guard let listener = try? NWListener(using: parameters) else { return ready(nil) }
            self.doors[phoneID] = Door(listener: listener, base: base)
            var answered = false
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready where !answered: answered = true; ready(listener?.port?.rawValue)
                case .failed where !answered: answered = true; ready(nil)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.receiveVisitor($0, for: phoneID) }
            listener.start(queue: self.queue)
        }
    }

    func closeStorage(of phoneID: String) {
        queue.async { self.shutDoor(phoneID) }
    }

    private func shutDoor(_ phoneID: String) {
        doors.removeValue(forKey: phoneID)?.listener.cancel()
        for link in Array(links.values) where link.phoneID == phoneID {
            if case .tunnel = link.stage { drop(link) }
        }
        for (id, v) in visitors where v.phoneID == phoneID { visitors[id] = nil; v.connection.cancel() }
    }

    private func receiveVisitor(_ connection: NWConnection, for phoneID: String) {
        let id = UUID().uuidString
        // A phone that just lost its connection usually is back within seconds.
        visitors[id] = Visitor(connection: connection, phoneID: phoneID, until: Date().addingTimeInterval(12))
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.visitors[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        askForTunnel(id)
    }

    private func askForTunnel(_ id: String) {
        guard let v = visitors[id], let door = doors[v.phoneID], let link = live(v.phoneID) else { return }
        send(LinkMessage(["t": "storage-open", "id": id, "base": door.base]), over: link)
    }

    /// The phone may open a connection with this id, for the next few minutes.
    func expect(_ stream: LinkStream, id: String, from phoneID: String) {
        queue.async { self.awaited[id] = (phoneID, stream, Date().addingTimeInterval(180)) }
    }

    func stopAwaiting(_ id: String) {
        queue.async { self.awaited[id] = nil }
    }

    /// The phone called back: from now on this connection only carries bytes between macOS and the phone.
    private func beginTunnel(_ id: String, from phone: LinkedPhone, _ link: Link) {
        let expected = awaited[id].flatMap { $0.phoneID == phone.id ? $0.stream : nil }
        if let stream = expected ?? onStream?(id) {
            if expected != nil { awaited[id] = nil }
            link.stage = .stream(phone, stream)
            link.deadline = .distantFuture
            stream.opened(send: { [weak self, weak link] message, then in
                self?.queue.async {
                    guard let self, let link, self.links[link.id] != nil else { return }
                    self.send(message, over: link, then: then)
                }
            }, close: { [weak self, weak link] in
                self?.queue.async { if let self, let link { self.drop(link) } }
            })
            return
        }
        guard let v = visitors[id], v.phoneID == phone.id else { return drop(link) }
        visitors[id] = nil
        link.stage = .tunnel(phone, v.connection)
        link.deadline = .distantFuture
        v.connection.stateUpdateHandler = { [weak self, weak link] state in
            guard let self, let link else { return }
            switch state {
            case .failed, .cancelled: self.drop(link)
            default: break
            }
        }
        pumpToPhone(v.connection, link)
    }

    private func pumpToPhone(_ visitor: NWConnection, _ link: Link) {
        visitor.receive(minimumIncompleteLength: 1, maximumLength: Self.chunkSize) { [weak self, weak link] data, _, done, error in
            guard let self, let link, self.links[link.id] != nil else { return }
            guard let data, !data.isEmpty else {
                if done || error != nil { self.drop(link) } else { self.pumpToPhone(visitor, link) }
                return
            }
            self.send(LinkMessage(["t": "data"], payload: data), over: link) { [weak self, weak link] in
                guard let self, let link, self.links[link.id] != nil else { return }
                if done { self.drop(link) } else { self.pumpToPhone(visitor, link) }
            }
        }
    }

    private func dropTunnels(_ phoneID: String) {
        for link in Array(links.values) where link.isTunnel && link.phoneID == phoneID { drop(link) }
    }

    // MARK: Listening

    private func listen(on port: UInt16?) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            if let port, port != 0, let p = NWEndpoint.Port(rawValue: port) {
                listener = try NWListener(using: parameters, on: p)
            } else {
                listener = try NWListener(using: parameters)
            }
        } catch {
            if port != nil { listen(on: nil) }
            return
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .ready: self.port = listener.port?.rawValue
            case .failed:
                self.port = nil
                listener.cancel()
                // The port is taken: any other will do. Otherwise the network is gone; try again later.
                self.queue.asyncAfter(deadline: .now() + (port != nil ? 0 : 10)) { [weak self] in
                    guard let self, self.listener === listener else { return }
                    self.listen(on: nil)
                }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        self.listener = listener
        listener.start(queue: queue)

        if sweeper == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 5, repeating: 5)
            timer.setEventHandler { [weak self] in self?.sweep() }
            timer.resume()
            sweeper = timer
        }
    }

    private func accept(_ connection: NWConnection) {
        // Unknown visitors only get a few seconds and a few places.
        guard links.values.filter({ !$0.isKnown }).count < 16 else { return connection.cancel() }
        let link = Link(connection)
        links[link.id] = link
        connection.stateUpdateHandler = { [weak self, weak link] state in
            guard let self, let link else { return }
            switch state {
            case .failed, .cancelled: self.drop(link)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(link)
    }

    /// Drops visitors that never said who they are and phones that went quiet.
    private func sweep() {
        let now = Date()
        for link in Array(links.values) where link.deadline < now { drop(link) }
        steady.sweep()
        for (id, a) in awaited where a.until < now { awaited[id] = nil }
        for (id, v) in visitors where v.until < now { visitors[id] = nil; v.connection.cancel() }
        // A sleeping phone goes quiet. While its storage is open, wake it now and then to hear it's still there.
        for link in links.values where link.isLive && link.deadline.timeIntervalSince(now) < 50 && now.timeIntervalSince(link.asked) > 12 {
            guard let id = link.phoneID, doors[id] != nil else { continue }
            link.asked = now
            send(LinkMessage(["t": "ping"]), over: link)
        }
    }

    private func drop(_ link: Link, replaced: Bool = false) {
        guard links.removeValue(forKey: link.id) != nil else { return }
        link.connection.stateUpdateHandler = nil
        link.connection.cancel()
        for file in link.incoming.values { discard(file, because: "The connection was lost") }
        link.incoming = [:]
        if case .stream(_, let stream) = link.stage { stream.closed() }
        if case .tunnel(_, let visitor) = link.stage {
            // Whatever the phone sent last still goes out.
            visitor.stateUpdateHandler = nil
            visitor.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in visitor.cancel() })
        }
        if link.isLive {
            if !replaced {
                if let id = link.phoneID { dropTunnels(id) }
                reportOnline()
            }
            // What was on its way starts over when the phone is back.
            if let id = link.phoneID, let first = outbox[id]?.first, first.transfer.state == .moving {
                outbox[id]?[0].transfer.state = .waiting
                outbox[id]?[0].transfer.moved = 0
                report(outbox[id]![0].transfer)
            }
        }
        if link.isPairing { reportPairRequest() }
    }

    private func live(_ phoneID: String) -> Link? {
        links.values.first { $0.isLive && $0.phoneID == phoneID }
    }

    // MARK: Messages

    private func receive(_ link: Link) {
        link.connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self, weak link] data, _, _, _ in
            guard let self, let link, self.links[link.id] != nil else { return }
            guard let data, data.count == 4 else { return self.drop(link) }
            let length = data.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= (link.isKnown ? Self.maxFrame : 4096) else { return self.drop(link) }
            link.connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self, weak link] data, _, _, _ in
                guard let self, let link, self.links[link.id] != nil else { return }
                guard let data, data.count == length else { return self.drop(link) }
                do {
                    try self.handle(data, from: link)
                } catch {
                    return self.drop(link)
                }
                if self.links[link.id] != nil, !link.isBusy { self.receive(link) }
            }
        }
    }

    private func handle(_ frame: Data, from link: Link) throws {
        switch link.stage {
        case .new:
            let m = try plain(frame)
            switch m["t"] as? String {
            case "hello": try hello(m, link)
            case "pair": try beginPairing(m, link)
            case "steady":
                // From here on it's part of a connection that can change ways, and ends at one of this app's ports.
                guard let id = m["id"] as? String, let phone = phones[id] else { return refuse(link, "unknown-phone") }
                links[link.id] = nil
                steady.attach(m, phone: phone, link.connection)
            default: throw LinkCryptoError.badFrame
            }

        case .committed(let commitment, let id, let name, let mine, let macNonce):
            let m = try plain(frame)
            guard m["t"] as? String == "pair-open", let phoneKey = m.bytes("pk"), let phoneNonce = m.bytes("n"),
                  LinkCrypto.commitment(phoneKey: phoneKey, phoneNonce: phoneNonce) == commitment,
                  let deviceID = invited[id]?.deviceID
            else { throw LinkCryptoError.badCommitment }
            let macKey = mine.publicKey.x963Representation
            let key = try LinkCrypto.pairKey(mine: mine, phoneKey: phoneKey, macKey: macKey,
                                             phoneNonce: phoneNonce, macNonce: macNonce)
            let code = LinkCrypto.code(phoneKey: phoneKey, macKey: macKey, phoneNonce: phoneNonce, macNonce: macNonce)
            link.channel = LinkChannel(pairKey: key, phoneNonce: phoneNonce, macNonce: macNonce)
            link.stage = .confirming(LinkedPhone(id: id, name: name, key: key, pairedAt: Date(), deviceID: deviceID), code)
            link.deadline = Date().addingTimeInterval(120)
            reportPairRequest()

        case .confirming:
            guard try link.open(frame).type == "confirm" else { throw LinkCryptoError.badFrame }
            link.phoneAccepted = true
            finishPairing(link)

        case .greeted(let phone):
            // Only the paired phone can make this first encrypted message.
            let ready = try link.open(frame)
            guard ready.type == "ready" else { throw LinkCryptoError.badFrame }
            if let id = ready.header["tunnel"] as? String { return beginTunnel(id, from: phone, link) }
            // One connection per phone: a new one replaces what's left of the old one.
            // It may have moved to or from the cable; what has a connection of its own, like video, just goes on.
            for old in Array(links.values) where old.isLive && old.phoneID == phone.id { drop(old, replaced: true) }
            link.isSlow = ready.header["way"] as? String == "bluetooth"
            link.stage = .live(phone)
            link.touch()
            reportOnline()
            sendNextFile(to: phone.id)
            for (id, v) in visitors where v.phoneID == phone.id { askForTunnel(id) }

        case .stream(let phone, let stream):
            live(phone.id)?.touch()
            stream.received(try link.open(frame))

        case .tunnel(let phone, let visitor):
            let m = try link.open(frame)
            live(phone.id)?.touch()
            // The next piece is read once macOS took this one.
            link.isBusy = true
            visitor.send(content: m.payload, completion: .contentProcessed { [weak self, weak link] error in
                guard let self, let link, self.links[link.id] != nil else { return }
                link.isBusy = false
                if error == nil { self.receive(link) } else { self.drop(link) }
            })

        case .live(let phone):
            let m = try link.open(frame)
            link.touch()
            switch m.type {
            case "ping": send(LinkMessage(["t": "pong"]), over: link)
            case "pong": break
            case "file-begin": beginFile(m, from: phone, link)
            case "file-data": fileData(m, link)
            case "file-end": endFile(m, link)
            case "file-got": fileGot(m, link)
            case "file-ok": finishOutgoing(m.header["id"] as? String, phone.id, error: nil)
            case "file-error":
                finishOutgoing(m.header["id"] as? String, phone.id,
                               error: m.header["error"] as? String ?? "The phone couldn't save it")
            default: DispatchQueue.main.async { self.onMessage?(m, phone) }
            }

        case .done:
            break  // the phone is about to hang up
        }
    }

    private func hello(_ m: [String: Any], _ link: Link) throws {
        guard let id = m["id"] as? String, let phoneNonce = m.bytes("n"), phoneNonce.count == 16
        else { throw LinkCryptoError.badFrame }
        guard let phone = phones[id] else { return refuse(link, "unknown-phone") }
        let macNonce = LinkCrypto.randomBytes(16)
        sendPlain(["t": "hello-ok", "n": macNonce.base64EncodedString()], over: link)
        link.channel = LinkChannel(pairKey: phone.key, phoneNonce: phoneNonce, macNonce: macNonce)
        link.stage = .greeted(phone)
        send(LinkMessage(["t": "ready", "name": macName]), over: link)
    }

    private func beginPairing(_ m: [String: Any], _ link: Link) throws {
        guard let id = m["id"] as? String, !id.isEmpty, id.count <= 64, let commitment = m.bytes("c")
        else { throw LinkCryptoError.badFrame }
        guard let invitation = invited[id], invitation.until > Date() else { return refuse(link, "not-pairing") }
        guard !links.values.contains(where: \.isPairing) else { return refuse(link, "busy") }
        let name = String((m["name"] as? String ?? "Phone").prefix(60))
        let mine = P256.KeyAgreement.PrivateKey()
        let macNonce = LinkCrypto.randomBytes(16)
        link.stage = .committed(commitment, id, name, mine, macNonce)
        sendPlain(["t": "pair-key", "id": macID, "name": macName,
                   "pk": mine.publicKey.x963Representation.base64EncodedString(),
                   "n": macNonce.base64EncodedString()], over: link)
    }

    private func finishPairing(_ link: Link) {
        guard case .confirming(let phone, _) = link.stage, link.macAccepted, link.phoneAccepted else { return }
        phones[phone.id] = phone
        invited[phone.id] = nil
        // The phone hangs up and comes back with its new key.
        link.stage = .done
        link.deadline = Date().addingTimeInterval(5)
        DispatchQueue.main.async { self.onPaired?(phone) }
        reportPairRequest()
    }

    // MARK: Files from the phone

    private func beginFile(_ m: LinkMessage, from phone: LinkedPhone, _ link: Link) {
        guard let id = m.header["id"] as? String, link.incoming[id] == nil else { return }
        if received.contains(id) { return answerFile(id, error: nil, over: link) }
        let size = (m.header["size"] as? NSNumber)?.int64Value ?? 0
        let name = SyncService.safeName(m.header["name"] as? String ?? "", fallback: "File")
        let transfer = LinkTransfer(id: id, phoneID: phone.id, name: name, size: size, toPhone: false, state: .moving)
        let url = tempDir.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            return answerFile(id, error: "The Mac can't write to its disk", over: link)
        }
        link.incoming[id] = Incoming(handle: handle, url: url, transfer: transfer, tells: m.header["ack"] as? Bool == true)
        report(transfer)
    }

    private func fileData(_ m: LinkMessage, _ link: Link) {
        guard let id = m.header["id"] as? String, var file = link.incoming[id] else { return }
        do { try file.handle.write(contentsOf: m.payload) } catch {
            link.incoming[id] = nil
            discard(file, because: error.localizedDescription)
            return answerFile(id, error: "The Mac couldn't save it: \(error.localizedDescription)", over: link)
        }
        file.transfer.moved += Int64(m.payload.count)
        link.incoming[id] = file
        report(file.transfer)
        if file.tells { send(LinkMessage(["t": "file-got", "id": id, "got": file.transfer.moved]), over: link) }
    }

    private func endFile(_ m: LinkMessage, _ link: Link) {
        guard let id = m.header["id"] as? String, let file = link.incoming.removeValue(forKey: id) else { return }
        guard file.transfer.moved == file.transfer.size else {
            discard(file, because: "The file arrived incomplete")
            return answerFile(id, error: "The file arrived incomplete", over: link)
        }
        try? file.handle.close()
        DispatchQueue.main.async { self.onFile?(file.transfer, file.url) }
    }

    private func discard(_ file: Incoming, because reason: String) {
        try? file.handle.close()
        try? FileManager.default.removeItem(at: file.url)
        var t = file.transfer
        t.state = .failed(reason)
        report(t)
    }

    private func answerFile(_ id: String, error: String?, over link: Link) {
        var header = ["t": error == nil ? "file-ok" : "file-error", "id": id]
        header["error"] = error
        send(LinkMessage(header), over: link)
    }

    // MARK: Files to the phone

    private func sendNextFile(to phoneID: String) {
        guard let link = live(phoneID), let queued = outbox[phoneID], queued.first?.transfer.state != .moving,
              let i = queued.firstIndex(where: { $0.transfer.state == .waiting && ($0.transfer.mayBeSlow || !link.isSlow) }) else { return }
        // The one that's underway is always the first.
        let next = outbox[phoneID]!.remove(at: i)
        outbox[phoneID]!.insert(next, at: 0)
        guard let handle = try? FileHandle(forReadingFrom: next.url) else {
            return finishOutgoing(next.transfer.id, phoneID, error: "The file can't be read any more")
        }
        // Measured now: the file may have changed while it waited.
        let size = Int64((try? handle.seekToEnd()) ?? 0)
        try? handle.seek(toOffset: 0)
        outbox[phoneID]![0].transfer = LinkTransfer(id: next.transfer.id, phoneID: phoneID, name: next.transfer.name,
                                                    size: size, toPhone: true, state: .moving, mayBeSlow: next.transfer.mayBeSlow)
        report(outbox[phoneID]![0].transfer)
        var begin: [String: Any] = ["t": "file-begin", "id": next.transfer.id, "name": next.transfer.name, "size": size]
        if link.isSlow { begin["ack"] = true }
        link.fileGot = 0
        link.goOn = nil
        send(LinkMessage(begin), over: link)
        sendChunk(of: next.transfer.id, from: handle, left: size, over: link, to: phoneID)
    }

    /// One piece at a time: the next goes once the network took this one.
    private func sendChunk(of id: String, from handle: FileHandle, left: Int64, over link: Link, to phoneID: String) {
        guard links[link.id] != nil, outbox[phoneID]?.first?.transfer.id == id else { return }
        guard left > 0 else { return send(LinkMessage(["t": "file-end", "id": id]), over: link) }
        guard let data = try? handle.read(upToCount: Int(min(Int64(link.isSlow ? Self.slowChunk : Self.chunkSize), left))), !data.isEmpty else {
            // Shorter than it was: the phone sees that it's incomplete and says so.
            return send(LinkMessage(["t": "file-end", "id": id]), over: link)
        }
        send(LinkMessage(["t": "file-data", "id": id], payload: data), over: link) { [weak self, weak link] in
            guard let self, let link, self.outbox[phoneID]?.first?.transfer.id == id else { return }
            self.outbox[phoneID]![0].transfer.moved += Int64(data.count)
            self.report(self.outbox[phoneID]![0].transfer)
            let next = { [weak self, weak link] in
                guard let self, let link else { return }
                self.sendChunk(of: id, from: handle, left: left - Int64(data.count), over: link, to: phoneID)
            }
            link.fileSent = self.outbox[phoneID]![0].transfer.moved
            if link.isSlow, link.fileSent - link.fileGot > Self.slowUnderway { link.goOn = next } else { next() }
        }
    }

    private func fileGot(_ m: LinkMessage, _ link: Link) {
        link.fileGot = max(link.fileGot, (m.header["got"] as? NSNumber)?.int64Value ?? 0)
        guard let next = link.goOn, link.fileSent - link.fileGot <= Self.slowUnderway else { return }
        link.goOn = nil
        next()
    }

    private func finishOutgoing(_ id: String?, _ phoneID: String, error: String?) {
        guard let id, var transfer = outbox[phoneID]?.first?.transfer, transfer.id == id else { return }
        outbox[phoneID]!.removeFirst()
        transfer.state = error.map { .failed($0) } ?? .done
        report(transfer)
        sendNextFile(to: phoneID)
    }

    // MARK: Sending

    private func send(_ message: LinkMessage, over link: Link, then: (() -> Void)? = nil) {
        guard let frame = try? link.channel?.seal(message.encoded()) else { return }
        write(frame, over: link, then: then)
    }

    private func sendPlain(_ json: [String: Any], over link: Link) {
        write((try? JSONSerialization.data(withJSONObject: json)) ?? Data(), over: link)
    }

    private func write(_ frame: Data, over link: Link, then: (() -> Void)? = nil) {
        var out = Data()
        withUnsafeBytes(of: UInt32(frame.count).bigEndian) { out.append(contentsOf: $0) }
        link.connection.send(content: out + frame, completion: .contentProcessed { [weak self, weak link] error in
            if error == nil { then?() } else if let self, let link { self.drop(link) }
        })
    }

    private func refuse(_ link: Link, _ reason: String) {
        sendPlain(["t": "error", "code": reason], over: link)
        link.stage = .done
        link.deadline = Date().addingTimeInterval(2)
    }

    private func plain(_ frame: Data) throws -> [String: Any] {
        guard let m = try JSONSerialization.jsonObject(with: frame) as? [String: Any] else { throw LinkCryptoError.badFrame }
        return m
    }

    // MARK: Reporting

    private func report(_ transfer: LinkTransfer) {
        DispatchQueue.main.async { self.onTransfer?(transfer) }
    }

    private func reportOnline() {
        let live = links.values.filter(\.isLive)
        let ids = Set(live.compactMap(\.phoneID)), slow = Set(live.filter(\.isSlow).compactMap(\.phoneID))
        DispatchQueue.main.async { self.onOnline?(ids, slow) }
    }

    private func reportPairRequest() {
        var request: LinkRequest?
        for link in links.values {
            if case .confirming(let phone, let code) = link.stage, !link.macAccepted {
                request = LinkRequest(id: link.id, name: phone.name, code: code)
            }
        }
        DispatchQueue.main.async { self.onPairRequest?(request) }
    }

    // MARK: One connection

    private struct Incoming {
        let handle: FileHandle
        let url: URL
        var transfer: LinkTransfer
        /// The phone waits to hear how much arrived.
        let tells: Bool
    }

    private struct Outgoing {
        let url: URL
        var transfer: LinkTransfer
    }

    private struct Door {
        let listener: NWListener
        let base: String
    }

    private struct Visitor {
        let connection: NWConnection
        let phoneID: String
        let until: Date
    }

    private final class Link {
        enum Stage {
            case new
            case committed(Data, String, String, P256.KeyAgreement.PrivateKey, Data)
            case confirming(LinkedPhone, String)
            case greeted(LinkedPhone)
            case live(LinkedPhone)
            /// Carries bytes for one connection from macOS to the phone's storage.
            case tunnel(LinkedPhone, NWConnection)
            /// Carries something else that shouldn't wait for the rest, like video.
            case stream(LinkedPhone, LinkStream)
            case done
        }

        let id = UUID()
        let connection: NWConnection
        var stage = Stage.new
        var channel: LinkChannel?
        var macAccepted = false
        var phoneAccepted = false
        var deadline = Date().addingTimeInterval(10)
        var incoming: [String: Incoming] = [:]
        /// When it was last asked whether it's still there.
        var asked = Date.distantPast
        /// It goes over Bluetooth.
        var isSlow = false
        /// Of the file that's going to the phone: what's sent, what arrived, and what to do once enough did.
        var fileSent: Int64 = 0
        var fileGot: Int64 = 0
        var goOn: (() -> Void)?
        /// Its last piece is still on its way to macOS.
        var isBusy = false

        init(_ connection: NWConnection) { self.connection = connection }

        var isLive: Bool { if case .live = stage { return true } else { return false } }
        var isTunnel: Bool {
            switch stage {
            case .tunnel, .stream: return true
            default: return false
            }
        }
        /// It has proven that it's a paired phone.
        var isKnown: Bool { isLive || isTunnel }
        var isPairing: Bool {
            switch stage {
            case .committed, .confirming: return true
            default: return false
            }
        }
        var phoneID: String? {
            switch stage {
            case .greeted(let p), .live(let p), .tunnel(let p, _), .stream(let p, _): return p.id
            default: return nil
            }
        }

        /// The phone pings every 25 seconds while it's awake.
        func touch() { deadline = Date().addingTimeInterval(90) }

        func open(_ frame: Data) throws -> LinkMessage {
            guard let plain = try channel?.open(frame) else { throw LinkCryptoError.badFrame }
            return try LinkMessage(decoding: plain)
        }
    }
}

private extension Dictionary where Key == String, Value == Any {
    func bytes(_ key: String) -> Data? { (self[key] as? String).flatMap { Data(base64Encoded: $0) } }
}
