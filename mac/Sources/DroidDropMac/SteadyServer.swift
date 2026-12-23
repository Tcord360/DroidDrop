// Connections from phones that go on when the way there changes: from the cable to Wi-Fi and back. The phone
// connects to LinkServer's port, says which connection it is and how far it got, and both ends send again what
// the other missed. Each ends at one of this app's own ports on this Mac, so nothing else has to know.
// The phone's side is cable/Steady.kt; README.md describes the protocol.

import CryptoKit
import Foundation
import Network

/// Everything here runs on the queue of LinkServer, which hands over the connections.
final class SteadyServer {
    enum Kind: UInt8 { case data, ack, end, reset, ping, pong }
    static let header = 5
    private static let piece = 64 * 1024
    private static let largest = 1024 * 1024
    /// How much may be underway: enough for a fast cable, but not seconds of video on slow Wi-Fi.
    private static let least = 256 * 1024
    private static let most = 4 * 1024 * 1024
    private static let confirm: UInt64 = 32 * 1024
    /// How long a phone may be away before what it was doing ends.
    private static let grace: TimeInterval = 20

    private let queue: DispatchQueue
    private let port: (String) -> UInt16?
    private let address: () -> UInt16?
    private var streams: [String: Stream] = [:]

    private final class Stream {
        let id: String
        let phoneID: String
        let local: NWConnection
        /// The connection with the phone, for now. Whatever comes from an earlier one is ignored.
        var pipe: NWConnection?
        var tries: Int64
        var lostAt = Date()
        // To the phone. The end counts as one byte, and is an empty piece.
        var kept: [Data] = []
        var first = 0
        var keptFrom: UInt64 = 0
        var written: UInt64 = 0
        var saidEnd = false
        var limit = SteadyServer.least * 2
        var measured = 0
        var measuredAt = DispatchTime.now()
        var isReading = false
        // From the phone.
        var received: UInt64 = 0
        var delivered: UInt64 = 0
        var told: UInt64 = 0
        var heardEnd = false

        init(_ id: String, _ phoneID: String, _ local: NWConnection, _ tries: Int64) {
            self.id = id; self.phoneID = phoneID; self.local = local; self.tries = tries
        }
    }

    init(queue: DispatchQueue, port: @escaping (String) -> UInt16?, address: @escaping () -> UInt16?) {
        self.queue = queue
        self.port = port
        self.address = address
    }

    static func proof(key: Data, _ words: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data("droiddrop-steady \(words)".utf8), using: SymmetricKey(data: key))).base64EncodedString()
    }

    // MARK: Phones that come and go

    /// A phone says which connection this one carries on with, or starts.
    func attach(_ m: [String: Any], phone: LinkedPhone, _ pipe: NWConnection) {
        pipe.stateUpdateHandler = nil
        guard let id = m["s"] as? String, id.count <= 64, let name = m["name"] as? String,
              let n = (m["n"] as? NSNumber)?.int64Value, let got = (m["got"] as? NSNumber)?.uint64Value,
              let proof = m["proof"] as? String,
              Self.same(proof, Self.proof(key: phone.key, "phone \(phone.id) \(id) \(name) \(n) \(got)"))
        else { return pipe.cancel() }

        func answer(_ s: Stream?) {
            let theirs = s?.received ?? 0
            let gone = s == nil
            var a: [String: Any] = ["t": "steady", "got": theirs, "gone": gone,
                                    "proof": Self.proof(key: phone.key, "mac \(id) \(n) \(theirs) \(gone)")]
            if n == 1 { a["hosts"] = NetInfo.localIPv4Addresses(); a["port"] = Int(address() ?? LinkServer.defaultPort) }
            let body = (try? JSONSerialization.data(withJSONObject: a)) ?? Data()
            var out = Data()
            withUnsafeBytes(of: UInt32(body.count).bigEndian) { out.append(contentsOf: $0) }
            pipe.send(content: out + body, completion: .contentProcessed { _ in if gone { pipe.cancel() } })
        }

        if let s = streams[id] {
            guard s.phoneID == phone.id, n > s.tries else { return pipe.cancel() }
            guard got >= s.keptFrom, got <= s.written else { end(s); return answer(nil) }
            s.tries = n
            s.pipe?.stateUpdateHandler = nil
            s.pipe?.cancel()
            confirmed(s, got)
            use(pipe, for: s)
            answer(s)
            // What the phone missed; it may have the first in part.
            var skip = Int(got - s.keptFrom)
            for data in s.kept[s.first...] {
                send(s, data.isEmpty ? .end : .data, skip > 0 ? Data(data.dropFirst(skip)) : data)
                skip = 0
            }
            listen(s, pipe)
            read(s)
            return
        }
        guard n == 1, got == 0, streams.values.filter({ $0.phoneID == phone.id }).count < 100,
              let port = port(name), let p = NWEndpoint.Port(rawValue: port) else { return answer(nil) }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let s = Stream(id, phone.id, NWConnection(host: "127.0.0.1", port: p, using: NWParameters(tls: nil, tcp: tcp)), n)
        streams[id] = s
        use(pipe, for: s)
        answer(s)
        s.local.stateUpdateHandler = { [weak self, weak s] state in
            guard let self, let s else { return }
            switch state {
            case .ready: self.read(s)
            case .waiting, .failed, .cancelled: self.end(s) // nobody listens there
            default: break
            }
        }
        s.local.start(queue: queue)
        listen(s, pipe)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        return a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func use(_ pipe: NWConnection, for s: Stream) {
        s.pipe = pipe
        pipe.stateUpdateHandler = { [weak self, weak s, weak pipe] state in
            guard let self, let s, let pipe else { return }
            switch state {
            case .failed, .cancelled: self.lost(s, pipe)
            default: break
            }
        }
    }

    /// The phone comes back over another way, usually at once.
    private func lost(_ s: Stream, _ pipe: NWConnection) {
        guard s.pipe === pipe else { return }
        s.pipe = nil
        s.lostAt = Date()
        pipe.stateUpdateHandler = nil
        pipe.cancel()
    }

    func sweep() {
        for s in Array(streams.values) where s.pipe == nil && -s.lostAt.timeIntervalSinceNow > Self.grace { end(s) }
    }

    func stop(_ phoneID: String? = nil) {
        for s in Array(streams.values) where phoneID == nil || s.phoneID == phoneID { end(s) }
    }

    private func end(_ s: Stream, tell: Bool = true) {
        guard streams[s.id] === s else { return }
        streams[s.id] = nil
        s.local.stateUpdateHandler = nil
        s.local.cancel()
        guard let pipe = s.pipe else { return }
        s.pipe = nil
        pipe.stateUpdateHandler = nil
        pipe.send(content: tell ? Self.make(.reset) : nil, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in pipe.cancel() })
        queue.asyncAfter(deadline: .now() + 2) { pipe.cancel() }
    }

    private func endIfDone(_ s: Stream) {
        if s.saidEnd, s.first == s.kept.count, s.heardEnd, s.delivered == s.received { end(s, tell: false) }
    }

    // MARK: From the phone

    private func listen(_ s: Stream, _ pipe: NWConnection) {
        pipe.receive(minimumIncompleteLength: Self.header, maximumLength: Self.header) { [weak self, weak s] data, _, _, _ in
            guard let self, let s, s.pipe === pipe else { return }
            guard let data, data.count == Self.header, let kind = Kind(rawValue: data[data.startIndex]) else { return self.lost(s, pipe) }
            let size = data.dropFirst().reduce(0) { $0 << 8 | Int($1) }
            guard size <= Self.largest else { return self.lost(s, pipe) }
            guard size > 0 else {
                self.heard(s, kind, Data())
                return self.listen(s, pipe)
            }
            pipe.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self, weak s] data, _, _, _ in
                guard let self, let s, s.pipe === pipe else { return }
                guard let data, data.count == size else { return self.lost(s, pipe) }
                self.heard(s, kind, data)
                self.listen(s, pipe)
            }
        }
    }

    private func heard(_ s: Stream, _ kind: Kind, _ payload: Data) {
        switch kind {
        case .data:
            guard !s.heardEnd, !payload.isEmpty else { return }
            s.received += UInt64(payload.count)
            s.local.send(content: payload, completion: .contentProcessed { [weak self, weak s] error in
                guard let self, let s, self.streams[s.id] === s else { return }
                if error == nil { self.took(s, payload.count) } else { self.end(s) }
            })
        case .end:
            guard !s.heardEnd else { return }
            s.heardEnd = true
            s.received += 1
            s.local.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self, weak s] _ in
                guard let self, let s, self.streams[s.id] === s else { return }
                self.took(s, 1)
                self.endIfDone(s)
            })
        case .ack:
            guard payload.count == 8 else { return }
            confirmed(s, payload.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
            read(s)
            endIfDone(s)
        case .reset: end(s, tell: false)
        case .ping: send(s, .pong)
        case .pong: break
        }
    }

    /// The app here has this much more.
    private func took(_ s: Stream, _ count: Int) {
        s.delivered += UInt64(count)
        guard s.delivered - s.told >= Self.confirm || s.delivered == s.received else { return }
        s.told = s.delivered
        send(s, .ack, withUnsafeBytes(of: s.delivered.bigEndian) { Data($0) })
    }

    // MARK: To the phone

    private func confirmed(_ s: Stream, _ count: UInt64) {
        guard count <= s.written else { return }
        while s.first < s.kept.count {
            let size = max(1, s.kept[s.first].count)
            guard s.keptFrom + UInt64(size) <= count else { break }
            s.keptFrom += UInt64(size)
            s.measured += size
            s.kept[s.first] = Data()
            s.first += 1
        }
        if s.first == s.kept.count || s.first > 256 { s.kept.removeFirst(s.first); s.first = 0 }
        // As much as goes through in about a seventh of a second.
        let time = Double(DispatchTime.now().uptimeNanoseconds - s.measuredAt.uptimeNanoseconds) / 1e9
        if time > 0.1 {
            s.limit = min(max(Int(Double(s.measured) * 0.15 / time), Self.least), Self.most)
            s.measured = 0
            s.measuredAt = .now()
        }
    }

    private func read(_ s: Stream) {
        guard !s.isReading, !s.saidEnd, s.written - s.keptFrom < UInt64(s.limit), case .ready = s.local.state else { return }
        s.isReading = true
        s.local.receive(minimumIncompleteLength: 1, maximumLength: Self.piece) { [weak self, weak s] data, _, isComplete, error in
            guard let self, let s, self.streams[s.id] === s else { return }
            s.isReading = false
            if let data, !data.isEmpty { self.keep(s, data) }
            if error != nil && !isComplete { return self.end(s) }
            if isComplete { s.saidEnd = true; self.keep(s, Data()) }
            self.read(s)
        }
    }

    private func keep(_ s: Stream, _ data: Data) {
        s.kept.append(data)
        s.written += UInt64(max(1, data.count))
        send(s, data.isEmpty ? .end : .data, data)
    }

    private func send(_ s: Stream, _ kind: Kind, _ payload: Data = Data()) {
        // Without a way there, it goes when the phone is back.
        guard let pipe = s.pipe else { return }
        pipe.send(content: Self.make(kind, payload), completion: .contentProcessed { [weak self, weak s] error in
            if error != nil, let self, let s { self.lost(s, pipe) }
        })
    }

    private static func make(_ kind: Kind, _ payload: Data = Data()) -> Data {
        var d = Data(capacity: header + payload.count)
        d.append(kind.rawValue)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { d.append(contentsOf: $0) }
        d.append(payload)
        return d
    }
}
