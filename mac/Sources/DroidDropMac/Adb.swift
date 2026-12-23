// Talks to adb, Android's own tool for developers, for phones that allow USB debugging on this Mac.
// Everything but starting it goes straight to its server on this Mac, in the way described in
// https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/docs/dev/services.md

import Foundation
import Network

enum Adb {
    struct Device: Equatable, Identifiable {
        let serial: String
        /// "device" when it can be used, "unauthorized" until the person allows this Mac on the phone, or "offline".
        let state: String
        /// On a cable; false over Wi-Fi and for emulators.
        let usb: Bool
        let model: String?
        var id: String { serial }
        var isReady: Bool { state == "device" }
    }

    enum Problem: LocalizedError {
        case noServer, lost, refused(String)
        var errorDescription: String? {
            switch self {
            case .noServer: return "adb isn't running"
            case .lost: return "adb hung up"
            case .refused(let why): return why
            }
        }
    }

    private static let port: NWEndpoint.Port = 5037
    private static let queue = DispatchQueue(label: "droiddrop.adb")

    // MARK: The tool

    /// adb on this Mac: from Android Studio, Homebrew, or put in DroidDrop's own folder.
    static var tool: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        let folders = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"]].compactMap { $0 }.map { URL(fileURLWithPath: $0) }
            + [home.appendingPathComponent("Library/Android/sdk")]
        let places = folders.map { $0.appendingPathComponent("platform-tools/adb") }
            + ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"].map { URL(fileURLWithPath: $0) }
            + [Store.supportDir.appendingPathComponent("platform-tools/adb")]
        return places.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Starts adb's server if it isn't running. Returns whether it runs now.
    @discardableResult
    static func startServer() async -> Bool {
        if (try? await host("host:version")) != nil { return true }
        guard let tool else { return false }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let p = Process()
            p.executableURL = tool
            p.arguments = ["start-server"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { _ in done.resume() }
            do { try p.run() } catch { p.terminationHandler = nil; done.resume() }
        }
        return (try? await host("host:version")) != nil
    }

    // MARK: What it can do

    /// The phones it knows; empty when its server isn't running.
    static func devices() async -> [Device] {
        guard let text = try? await host("host:devices-l") else { return [] }
        return parse(text)
    }

    static func parse(_ text: String) -> [Device] {
        text.split(separator: "\n").compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count >= 2 else { return nil }
            func value(_ name: String) -> String? {
                words.dropFirst(2).first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) }
            }
            return Device(serial: words[0], state: words[1], usb: value("usb") != nil,
                          model: value("model")?.replacingOccurrences(of: "_", with: " "))
        }
    }

    /// A connection to one of the phone's services, like "localabstract:name", "shell:command" or "exec:command".
    /// It stays open until either side closes it; cancel it when done.
    static func open(_ service: String, on serial: String) async throws -> NWConnection {
        let c = try await connect()
        do {
            try await ask("host:transport:\(serial)", c)
            try await ask(service, c)
            return c
        } catch { c.cancel(); throw error }
    }

    /// Runs a command on the phone and returns what it printed, errors included.
    static func shell(_ command: String, on serial: String) async throws -> String {
        let c = try await open("shell:\(command)", on: serial)
        defer { c.cancel() }
        var out = Data()
        while let more = try await some(c) { out += more }
        return String(decoding: out, as: UTF8.self)
    }

    /// Writes a file on the phone.
    static func push(_ data: Data, to path: String, mode: Int = 0o644, on serial: String) async throws {
        let c = try await open("sync:", on: serial)
        defer { c.cancel() }
        func piece(_ name: String, _ n: Int, _ rest: Data = Data()) -> Data {
            var d = Data(name.utf8)
            withUnsafeBytes(of: UInt32(n).littleEndian) { d.append(contentsOf: $0) }
            return d + rest
        }
        let target = Data("\(path),\(mode | 0o100000)".utf8)
        try await send(piece("SEND", target.count, target), c)
        var at = data.startIndex
        while at < data.endIndex {
            let part = data[at..<min(at + 65536, data.endIndex)]
            try await send(piece("DATA", part.count, part), c)
            at = part.endIndex
        }
        try await send(piece("DONE", Int(Date().timeIntervalSince1970)), c)
        let answer = try await exactly(8, c)
        guard answer.prefix(4) == Data("OKAY".utf8) else {
            let n = answer.suffix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
            throw Problem.refused(String(decoding: try await exactly(min(n, 4096), c), as: UTF8.self))
        }
    }

    // MARK: Its protocol

    /// A question about adb itself; the answer has its length in front.
    private static func host(_ request: String) async throws -> String {
        let c = try await connect()
        defer { c.cancel() }
        try await ask(request, c)
        return try await text(c)
    }

    private static func ask(_ request: String, _ c: NWConnection) async throws {
        let body = Data(request.utf8)
        try await send(Data(String(format: "%04x", body.count).utf8) + body, c)
        guard try await exactly(4, c) == Data("OKAY".utf8) else { throw Problem.refused(try await text(c)) }
    }

    private static func text(_ c: NWConnection) async throws -> String {
        guard let n = Int(String(decoding: try await exactly(4, c), as: UTF8.self), radix: 16) else { throw Problem.lost }
        return n == 0 ? "" : String(decoding: try await exactly(n, c), as: UTF8.self)
    }

    private static func connect() async throws -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 3
        let c = NWConnection(host: "127.0.0.1", port: port, using: NWParameters(tls: nil, tcp: tcp))
        return try await withCheckedThrowingContinuation { done in
            nonisolated(unsafe) var answered = false // only touched on the queue
            c.stateUpdateHandler = { state in
                guard !answered else { return }
                switch state {
                case .ready: answered = true; done.resume(returning: c)
                // Nobody listens: "waiting" would try again for as long as it takes.
                case .waiting, .failed, .cancelled: answered = true; c.cancel(); done.resume(throwing: Problem.noServer)
                default: break
                }
            }
            c.start(queue: queue)
        }
    }

    private static func send(_ data: Data, _ c: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            c.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private static func exactly(_ n: Int, _ c: NWConnection) async throws -> Data {
        guard n > 0 else { return Data() }
        return try await withCheckedThrowingContinuation { done in
            c.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, error in
                if let data, data.count == n { done.resume(returning: data) } else { done.resume(throwing: error ?? Problem.lost) }
            }
        }
    }

    /// Whatever comes next, or nil at the end.
    private static func some(_ c: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { done in
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data, !data.isEmpty { done.resume(returning: data) }
                // The end can come along with the last data; asking again after that is an error, "no message available".
                else if isComplete || error == .posix(.ENODATA) { done.resume(returning: nil) }
                else { done.resume(throwing: error ?? Problem.lost) }
            }
        }
    }
}
