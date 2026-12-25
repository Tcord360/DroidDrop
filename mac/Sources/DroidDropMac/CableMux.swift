// Many connections over one cable. The phone opens them, by name, and each ends at one of this app's own
// ports on this Mac, so everything that works over Wi-Fi works over the cable without knowing it.
// The phone's side is cable/CableMux.kt; README.md describes the protocol.

import Foundation
import Network

/// Bytes to and from the phone: USB, or a connection through adb.
protocol CableCarrier: AnyObject, Sendable {
    /// Both are called on a thread of the carrier's own; `ended` once.
    func start(received: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void)
    /// `done` hears whether the phone took it.
    func write(_ data: Data, done: @escaping @Sendable (Bool) -> Void)
    func close()
}

/// A connection that something else already made, like adb.
final class StreamCarrier: CableCarrier, @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var ended: (@Sendable () -> Void)?

    init(_ connection: NWConnection) { self.connection = connection }

    func start(received: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) {
        lock.lock(); self.ended = ended; lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.end()
            default: break
            }
        }
        read(received)
    }

    private func read(_ received: @escaping @Sendable (Data) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty { received(data) }
            if isComplete || error != nil { self?.close() } else { self?.read(received) }
        }
    }

    func write(_ data: Data, done: @escaping @Sendable (Bool) -> Void) {
        connection.send(content: data, completion: .contentProcessed { done($0 == nil) })
    }

    func close() { connection.cancel(); end() }

    private func end() {
        lock.lock(); let tell = ended; ended = nil; lock.unlock()
        tell?()
    }
}

/// How the bytes on the cable are divided. The phone has the same numbers.
enum CableFrame {
    enum Kind: UInt8 { case hello, ping, pong, open, data, credit, end, reset, pad, again }
    static let header = 7
    /// The largest piece that arrives in one go over USB, header included.
    static let largest = 16384
    /// How much may be underway to a side that hasn't said it's done with it.
    static let window = 512 * 1024
    static let magic = Data("DroidDrop cable\n".utf8)

    static func make(_ kind: Kind, _ stream: UInt32 = 0, _ payload: Data = Data()) -> Data {
        var d = Data(capacity: header + payload.count)
        d.append(kind.rawValue)
        withUnsafeBytes(of: stream.bigEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(payload.count).bigEndian) { d.append(contentsOf: $0) }
        d.append(payload)
        return d
    }

    /// USB only hands over a full piece or one that ends in the middle of a packet; anything else waits for more.
    static func padded(_ batch: Data) -> Data {
        batch.count % 512 == 0 && batch.count % largest != 0 ? batch + make(.pad) : batch
    }

    /// A phone that starts over does so at the start of a piece, whatever was still underway.
    static func startsOver(_ piece: Data) -> Bool {
        piece.count >= header + magic.count && piece.first == Kind.hello.rawValue && piece.dropFirst(header).prefix(magic.count) == magic
    }
}

final class CableMux: @unchecked Sendable {
    struct Phone: Equatable {
        let id: String      // as in LinkedPhone; empty when it never connected that way
        let name: String
    }

    // Set before start(). Called on this one's queue, except the last.
    /// Where a name leads on this Mac, or nil to refuse it.
    var port: ((String) -> UInt16?)?
    /// What the phone gets to hear besides the protocol's own: this Mac's name, and proof that they're paired.
    var greeting: ((_ hello: [String: Any]) -> [String: Any])?
    /// On the main queue: the phone, or nil when it stopped answering.
    var onPhone: ((Phone?) -> Void)?
    /// On the main queue: the cable is out, or the app on the phone is gone.
    var onEnd: (() -> Void)?

    private let carrier: CableCarrier
    /// Bluetooth: little is sent ahead, so that something small never waits long, and it ends when nothing uses it any more.
    private let slow: Bool
    private var lastUsed = DispatchTime.now()
    private let queue = DispatchQueue(label: "droiddrop.cable", qos: .userInitiated)
    private var buffer = Data()
    private var session: String?
    private var lastHeard = DispatchTime.now()
    private var askedAgain = DispatchTime(uptimeNanoseconds: 0)
    private var timer: DispatchSourceTimer?
    private var streams: [UInt32: Stream] = [:]
    /// Whose turn it is, so that a long file doesn't hold up the rest.
    private var turns: [UInt32] = []
    private var control: [Data] = []
    private var writing = 0
    private var ended = false

    private final class Stream {
        let id: UInt32
        let connection: NWConnection
        /// Read here but not sent yet, from `sent` on.
        var outgoing = Data()
        var sent = 0
        var waiting: Int { outgoing.count - sent }
        var credit = CableFrame.window
        /// Taken by the app here, but not told to the phone yet.
        var taken = 0
        var isReading = false
        var readAll = false
        var saidEnd = false
        var heardEnd = false
        init(_ id: UInt32, _ connection: NWConnection) { self.id = id; self.connection = connection }
    }

    init(_ carrier: CableCarrier, slow: Bool = false) { self.carrier = carrier; self.slow = slow }

    /// What goes to the carrier in one go, at most.
    private var batchSize: Int { slow ? CableFrame.largest : CableFrame.largest * 4 }

    func start() {
        carrier.start(received: { [weak self] data in self?.queue.async { self?.received(data) } },
                      ended: { [weak self] in self?.queue.async { self?.finish() } })
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: slow ? 10 : 5)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        queue.async { self.timer = timer }
    }

    func stop() { queue.async { self.carrier.close(); self.finish() } }

    private func finish() {
        guard !ended else { return }
        ended = true
        timer?.cancel()
        endSession()
        carrier.close()
        DispatchQueue.main.async { self.onEnd?() }
    }

    private func tick() {
        if slow {
            // Finding each other again starts a new one.
            if !streams.isEmpty { lastUsed = .now() }
            if since(lastUsed) > 60 || since(lastHeard) > 45 { return finish() }
        }
        guard session != nil else { return }
        if !slow, since(lastHeard) > 20 { return endSession() }
        say(.ping)
    }

    private func since(_ then: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - then.uptimeNanoseconds) / 1e9 }

    private func endSession() {
        guard session != nil else { return }
        session = nil
        control = []
        turns = []
        let open = streams.values
        streams = [:]
        for s in open { s.connection.stateUpdateHandler = nil; s.connection.cancel() }
        DispatchQueue.main.async { self.onPhone?(nil) }
    }

    // MARK: From the phone

    private func received(_ piece: Data) {
        guard !ended else { return }
        lastHeard = .now()
        if CableFrame.startsOver(piece) { buffer = piece } else if session != nil || !buffer.isEmpty { buffer.append(piece) } else { return askAgain() }
        var at = buffer.startIndex
        while buffer.endIndex - at >= CableFrame.header {
            let length = Int(buffer[at + 5]) << 8 | Int(buffer[at + 6])
            let end = at + CableFrame.header + length
            guard let kind = CableFrame.Kind(rawValue: buffer[at]), length <= CableFrame.largest - CableFrame.header else {
                buffer = Data()
                endSession()
                return askAgain()
            }
            guard end <= buffer.endIndex else { break }
            let stream = buffer[at + 1..<at + 5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            handle(kind, stream, Data(buffer[at + CableFrame.header..<end]))
            at = end
        }
        buffer = at == buffer.endIndex ? Data() : Data(buffer[at...])
        flush()
    }

    /// The phone thinks they're still talking, but this app started later or gave up on it.
    private func askAgain() {
        guard since(askedAgain) > 1 else { return }
        askedAgain = .now()
        say(.again)
    }

    private func handle(_ kind: CableFrame.Kind, _ id: UInt32, _ payload: Data) {
        switch kind {
        case .hello:
            guard let hello = try? JSONSerialization.jsonObject(with: payload.dropFirst(CableFrame.magic.count)) as? [String: Any],
                  let session = hello["session"] as? String else { return }
            if self.session != session { endSession() }
            let isNew = self.session == nil
            self.session = session
            var answer = greeting?(hello) ?? [:]
            answer["v"] = 1
            answer["session"] = session
            let body = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
            control.append(CableFrame.make(.hello, 0, CableFrame.magic + body))
            if isNew {
                let phone = Phone(id: hello["phone"] as? String ?? "", name: String((hello["name"] as? String ?? "Phone").prefix(60)))
                DispatchQueue.main.async { self.onPhone?(phone) }
            }
        case .ping: say(.pong)
        case .pong, .pad, .again: break
        case .open: open(id, String(decoding: payload, as: UTF8.self))
        case .data:
            guard let s = streams[id], !s.heardEnd else { return }
            let n = payload.count
            s.connection.send(content: payload, completion: .contentProcessed { [weak self, weak s] error in
                guard let self, let s, self.streams[id] === s else { return }
                guard error == nil else { return self.drop(s) }
                s.taken += n
                if s.taken >= CableFrame.window / 4 { self.tellCredit(s) }
            })
        case .credit:
            guard let s = streams[id], payload.count == 4 else { return }
            s.credit += Int(payload.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        case .end:
            guard let s = streams[id], !s.heardEnd else { return }
            s.heardEnd = true
            s.connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self, weak s] _ in
                if let self, let s { self.closeIfDone(s) }
            })
        case .reset:
            if let s = streams[id] { drop(s, tell: false) }
        }
    }

    private func open(_ id: UInt32, _ name: String) {
        guard session != nil, streams[id] == nil, streams.count < (slow ? 8 : 200), let port = port?(name), let p = NWEndpoint.Port(rawValue: port)
        else { return say(.reset, id) }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let s = Stream(id, NWConnection(host: "127.0.0.1", port: p, using: NWParameters(tls: nil, tcp: tcp)))
        streams[id] = s
        turns.append(id)
        s.connection.stateUpdateHandler = { [weak self, weak s] state in
            guard let self, let s else { return }
            switch state {
            case .ready: self.read(s)
            case .waiting, .failed, .cancelled: self.drop(s) // nobody listens there
            default: break
            }
        }
        s.connection.start(queue: queue)
    }

    private func tellCredit(_ s: Stream) {
        var n = UInt32(s.taken).bigEndian
        s.taken = 0
        say(.credit, s.id, Data(bytes: &n, count: 4))
    }

    // MARK: To the phone

    private func read(_ s: Stream) {
        guard !s.isReading, !s.readAll, s.waiting < (slow ? 16 : 128) * 1024 else { return }
        s.isReading = true
        s.connection.receive(minimumIncompleteLength: 1, maximumLength: (slow ? 16 : 64) * 1024) { [weak self, weak s] data, _, isComplete, error in
            guard let self, let s, self.streams[s.id] === s else { return }
            s.isReading = false
            if let data {
                if s.sent > 0 { s.outgoing = Data(s.outgoing.suffix(s.waiting)); s.sent = 0 }
                s.outgoing.append(data)
            }
            if error != nil && !isComplete { return self.drop(s) }
            if isComplete { s.readAll = true }
            self.read(s)
            self.flush()
        }
    }

    private func say(_ kind: CableFrame.Kind, _ stream: UInt32 = 0, _ payload: Data = Data()) {
        control.append(CableFrame.make(kind, stream, payload))
        flush()
    }

    private func flush() {
        while !ended, writing < 2, let batch = nextBatch() {
            writing += 1
            carrier.write(CableFrame.padded(batch)) { [weak self] ok in
                guard let self else { return }
                self.queue.async {
                    self.writing -= 1
                    // The app on the phone stopped listening. It says hello when it's back.
                    if !ok { self.endSession() }
                    self.flush()
                }
            }
        }
    }

    private func nextBatch() -> Data? {
        // A greeting goes by itself, so it's at the start of a piece.
        if let first = control.first, first.first == CableFrame.Kind.hello.rawValue { return control.removeFirst() }
        var batch = Data()
        while let next = control.first, next.first != CableFrame.Kind.hello.rawValue, batch.count + next.count <= CableFrame.largest {
            batch.append(control.removeFirst())
        }
        guard control.isEmpty else { return batch }
        var tried = 0
        while tried < turns.count, batchSize - batch.count > CableFrame.header {
            let id = turns.removeFirst()
            guard let s = streams[id] else { continue }
            turns.append(id)
            let n = min(s.waiting, s.credit, CableFrame.largest - CableFrame.header, batchSize - batch.count - CableFrame.header)
            if n > 0 {
                batch.append(CableFrame.make(.data, id, s.outgoing[s.sent..<s.sent + n]))
                s.sent += n
                s.credit -= n
                tried = 0
                read(s)
            } else { tried += 1 }
            if s.waiting == 0, s.readAll, !s.saidEnd, batchSize - batch.count >= CableFrame.header {
                s.saidEnd = true
                batch.append(CableFrame.make(.end, id))
                closeIfDone(s)
            }
        }
        return batch.isEmpty ? nil : batch
    }

    private func closeIfDone(_ s: Stream) {
        guard s.saidEnd, s.heardEnd, streams[s.id] === s else { return }
        forget(s)
    }

    private func drop(_ s: Stream, tell: Bool = true) {
        guard streams[s.id] === s else { return }
        forget(s)
        if tell { say(.reset, s.id) }
    }

    private func forget(_ s: Stream) {
        streams[s.id] = nil
        turns.removeAll { $0 == s.id }
        s.connection.stateUpdateHandler = nil
        s.connection.cancel()
    }
}
