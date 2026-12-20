import Foundation
import Network

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]   // keys are lowercased
    let body: Data
    let bodyFile: URL?              // set for streamed uploads
    let remoteIPv4: String?         // the phone's address on the local network

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

struct HTTPResponse {
    var status: Int
    var body: Data

    static func json(_ object: [String: Any], status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
    }

    static func error(_ message: String, status: Int) -> HTTPResponse {
        .json(["error": message], status: status)
    }
}

/// A small HTTP/1.1 server on Network.framework, advertised over Bonjour.
/// Upload bodies are streamed to disk so large videos never sit in memory.
final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) -> HTTPResponse
    /// Runs once the headers are in; return a response to reject before reading the body.
    typealias Gate = @Sendable (_ method: String, _ path: String, _ headers: [String: String]) -> HTTPResponse?

    static let serviceType = "_photosync._tcp"
    static let streamedPaths: Set<String> = ["/upload"]
    static let maxInMemoryBody = 10 * 1024 * 1024

    let handler: Handler
    let gate: Gate
    let tempDir: URL
    var onState: (@Sendable (_ status: String, _ port: UInt16?) -> Void)?

    private let queue = DispatchQueue(label: "photosync.http.listener")
    private var listener: NWListener?

    init(tempDir: URL, gate: @escaping Gate, handler: @escaping Handler) {
        self.tempDir = tempDir
        self.gate = gate
        self.handler = handler
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        // Leftovers from an interrupted upload.
        for f in (try? FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Tries `port` first; if it's taken, falls back to any free port (Bonjour tells phones which).
    func start(port: UInt16?, serviceName: String) {
        let listener: NWListener
        do {
            if let port, let p = NWEndpoint.Port(rawValue: port) {
                listener = try NWListener(using: .tcp, on: p)
            } else {
                listener = try NWListener(using: .tcp)
            }
        } catch {
            if port != nil { start(port: nil, serviceName: serviceName) } else {
                onState?("Couldn't start: \(error.localizedDescription)", nil)
            }
            return
        }
        listener.service = NWListener.Service(name: serviceName, type: HTTPServer.serviceType)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                self.onState?("Ready", listener.port?.rawValue)
            case .waiting(let err):
                self.onState?("Waiting for network (\(err.localizedDescription))", nil)
            case .failed(let err):
                listener.cancel()
                if port != nil {
                    self.start(port: nil, serviceName: serviceName)
                } else {
                    self.onState?("Network error: \(err.localizedDescription)", nil)
                }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { conn.cancel(); return }
            HTTPConnection(connection: conn, server: self).start()
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() { listener?.cancel(); listener = nil }
}

private final class HTTPConnection {
    private let connection: NWConnection
    private let server: HTTPServer
    private let queue = DispatchQueue(label: "photosync.http.connection")

    private var headerBuffer = Data()
    private var headerDone = false
    private var method = ""
    private var path = ""
    private var headers: [String: String] = [:]
    private var remaining = 0
    private var body = Data()
    private var file: FileHandle?
    private var fileURL: URL?
    private var responded = false
    private var closed = false
    private var keepAlive: HTTPConnection?
    private var lastData = Date()
    /// A phone that vanishes mid-transfer (left the Wi-Fi) is dropped after this long.
    private static let idleTimeout: TimeInterval = 60

    init(connection: NWConnection, server: HTTPServer) {
        self.connection = connection
        self.server = server
    }

    func start() {
        keepAlive = self // released in close()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
        watchForStall()
    }

    private func watchForStall() {
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.closed else { return }
            if Date().timeIntervalSince(self.lastData) > Self.idleTimeout { self.close() } else { self.watchForStall() }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self, !self.responded, !self.closed else { return }
            self.lastData = Date()
            if let data, !data.isEmpty { self.consume(data) }
            if self.responded || self.closed { return }
            if error != nil || isComplete { self.close(); return }
            self.receive()
        }
    }

    private func consume(_ data: Data) {
        if headerDone { feed(data); return }

        headerBuffer.append(data)
        guard let end = headerBuffer.range(of: Data("\r\n\r\n".utf8)) else {
            if headerBuffer.count > 64 * 1024 { respond(.error("Header too large", status: 431)) }
            return
        }
        let headText = String(decoding: headerBuffer[headerBuffer.startIndex..<end.lowerBound], as: UTF8.self)
        let rest = Data(headerBuffer[end.upperBound...])
        headerBuffer = Data()
        headerDone = true

        var lines = headText.components(separatedBy: "\r\n")
        let requestLine = lines.isEmpty ? [] : lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { respond(.error("Bad request", status: 400)); return }
        method = requestLine[0].uppercased()
        path = String(requestLine[1].split(separator: "?", maxSplits: 1).first ?? "/")
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            respond(.error("Chunked bodies are not supported", status: 411)); return
        }
        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else {
            respond(.error("Bad Content-Length", status: 400)); return
        }
        remaining = length

        if let rejection = server.gate(method, path, headers) { respond(rejection); return }

        if HTTPServer.streamedPaths.contains(path) {
            let url = server.tempDir.appendingPathComponent(UUID().uuidString)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let fh = try? FileHandle(forWritingTo: url) else {
                respond(.error("Can't create temporary file", status: 500)); return
            }
            file = fh
            fileURL = url
        } else if remaining > HTTPServer.maxInMemoryBody {
            respond(.error("Body too large", status: 413)); return
        }

        if remaining == 0 { finish() } else if !rest.isEmpty { feed(rest) }
    }

    private func feed(_ data: Data) {
        let chunk = data.count > remaining ? data.prefix(remaining) : data
        if let file {
            do { try file.write(contentsOf: chunk) } catch {
                respond(.error("Mac disk write failed: \(error.localizedDescription)", status: 507)); return
            }
        } else {
            body.append(chunk)
        }
        remaining -= chunk.count
        ActivityStamp.touch() // a long video upload keeps the Mac awake
        if remaining == 0 { finish() }
    }

    private func finish() {
        try? file?.close()
        file = nil
        let request = HTTPRequest(method: method, path: path, headers: headers, body: body,
                                  bodyFile: fileURL, remoteIPv4: remoteIPv4())
        respond(server.handler(request))
    }

    private func respond(_ response: HTTPResponse) {
        guard !responded, !closed else { return }
        responded = true
        let head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n" +
            "Content-Type: application/json\r\n" +
            "Content-Length: \(response.body.count)\r\n" +
            "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }

    private func close() {
        guard !closed else { return }
        closed = true
        try? file?.close()
        file = nil
        // If the handler didn't take the upload (error / disconnect), throw the partial file away.
        if let url = fileURL, FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        connection.cancel()
        keepAlive = nil
    }

    private func remoteIPv4() -> String? {
        guard case let .hostPort(host, _) = connection.endpoint else { return nil }
        var text: String
        switch host {
        case let .ipv4(addr): text = addr.debugDescription
        case let .ipv6(addr): text = addr.debugDescription
        default: return nil
        }
        text = String(text.split(separator: "%").first ?? "")
        if text.lowercased().hasPrefix("::ffff:") { text = String(text.dropFirst(7)) } // IPv4 over IPv6
        let parts = text.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else { return nil }
        return text
    }

    private static func reason(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 431: return "Request Header Fields Too Large"
        case 507: return "Insufficient Storage"
        default: return code < 400 ? "OK" : "Error"
        }
    }
}
