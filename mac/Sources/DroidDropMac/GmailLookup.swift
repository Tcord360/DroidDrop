import Foundation
import Network
import OSLog
import Security

/// Finds an email in someone's own Gmail, to open that email instead of a search. Only for people who connected
/// their Gmail with an app password. It reads nothing but the email's number: Gmail does the searching.
enum GmailLookup {
    enum Problem: Error, Equatable { case signIn, refused(String), unreachable }

    /// Why a click opened a search instead of the email.
    enum Trouble: String {
        case signIn, keychain, unreachable, notFound

        var explanation: String {
            switch self {
            case .signIn: return "Gmail doesn't accept the app password anymore. Connect it again."
            case .keychain: return "The app password couldn't be read from your keychain. Connect it again."
            case .unreachable: return "Connected, but Gmail didn't answer in time at the last click."
            case .notFound: return "Connected, but the last email you clicked wasn't found."
            }
        }
    }

    /// What happens at a click, without addresses or anything from an email.
    static let log = Logger(subsystem: "com.photosync.mac", category: "gmail")

    /// Where Gmail is; the tests put a stand-in here.
    nonisolated(unsafe) static var server: (host: String, port: UInt16, encrypted: Bool) = ("imap.gmail.com", 993, true)

    /// Whether Gmail accepts the password.
    static func check(_ email: String, _ password: String) async throws {
        let c = try await Talk.open(seconds: 20)
        defer { c.close() }
        try await c.signIn(email, password)
    }

    /// Gmail's number for the conversation, as in the address of an open email. It takes the first search that
    /// finds something. Nil when none does.
    static func conversation(_ email: String, _ password: String, searches: [String], around time: Date) async throws -> String? {
        // Nobody waits longer than this after a click. Gmail itself can take more than 6 seconds.
        let c = try await Talk.open(seconds: 12)
        defer { c.close() }
        try await c.signIn(email, password)
        // "All Mail" has another name in every language, but always this mark.
        let all = try await c.ask("LIST \"\" \"*\"").first { $0.range(of: #"\\All\b"#, options: .regularExpression) != nil }
        _ = try await c.ask("EXAMINE " + (all.flatMap(mailbox) ?? "INBOX")) // look, don't touch
        for search in searches {
            let found = try await c.ask("UID SEARCH CHARSET UTF-8 X-GM-RAW", literal: search)
            let ids = found.filter { $0.hasPrefix("* SEARCH") }.flatMap { $0.split(separator: " ").compactMap { UInt32($0) } }
            guard !ids.isEmpty else { continue }
            let newest = ids.sorted().suffix(20).map(String.init).joined(separator: ",")
            return nearest(try await c.ask("UID FETCH \(newest) (X-GM-THRID INTERNALDATE)"), to: time)
        }
        return nil
    }

    /// The name at the end of a LIST line, still in quotes.
    static func mailbox(_ line: String) -> String? {
        guard let r = line.range(of: #""(\\.|[^"\\])*"$"#, options: .regularExpression) else { return line.split(separator: " ").last.map(String.init) }
        return String(line[r])
    }

    static func nearest(_ lines: [String], to time: Date) -> String? {
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        let all: [(UInt64, Date)] = lines.compactMap { line in
            guard let id = line.range(of: #"(?<=X-GM-THRID )\d+"#, options: .regularExpression).flatMap({ UInt64(line[$0]) }),
                  let day = line.range(of: #"(?<=INTERNALDATE ")[^"]+"#, options: .regularExpression)
                    .flatMap({ dates.date(from: line[$0].trimmingCharacters(in: .whitespaces)) }) else { return nil }
            return (id, day)
        }
        return all.min { abs($0.1.timeIntervalSince(time)) < abs($1.1.timeIntervalSince(time)) }.map { String($0.0, radix: 16) }
    }

    /// One conversation with the mail server (IMAP).
    private final class Talk: @unchecked Sendable {
        private let c: NWConnection
        private var rest = Data()
        private var number = 0

        private init(_ c: NWConnection) { self.c = c }

        static func open(seconds: Double) async throws -> Talk {
            let s = GmailLookup.server
            let c = NWConnection(host: .init(s.host), port: .init(rawValue: s.port)!, using: s.encrypted ? .tls : .tcp)
            let t = Talk(c)
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { c.cancel() }
            c.start(queue: .global(qos: .userInitiated))
            guard try await t.line().hasPrefix("* OK") else { throw Problem.unreachable }
            return t
        }

        func close() { c.cancel() }

        func signIn(_ email: String, _ password: String) async throws {
            // Google shows app passwords in groups of four.
            do { _ = try await ask("LOGIN \(Self.quoted(email)) \(Self.quoted(password.filter { !$0.isWhitespace }))") }
            catch Problem.refused(let why) {
                // Gmail also says no when it's too busy; that's not about the password.
                throw why.contains("[UNAVAILABLE]") || why.contains("[THROTTLED]") ? Problem.unreachable : Problem.signIn
            }
        }

        private static func quoted(_ s: String) -> String {
            "\"" + s.filter { !$0.isNewline && $0 != "\0" }.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }

        /// Sends a command and gives the lines of the answer.
        func ask(_ command: String, literal: String? = nil) async throws -> [String] {
            number += 1
            let tag = "a\(number)"
            if let literal {
                let data = Data(literal.utf8)
                try await send(Data("\(tag) \(command) {\(data.count)}\r\n".utf8))
                let go = try await line()
                guard go.hasPrefix("+") else { throw Problem.refused(go) }
                try await send(data + Data("\r\n".utf8))
            } else { try await send(Data("\(tag) \(command)\r\n".utf8)) }
            var lines: [String] = []
            while true {
                let l = try await line()
                if l.hasPrefix(tag + " ") {
                    guard l.hasPrefix(tag + " OK") else { throw Problem.refused(String(l.dropFirst(tag.count + 1))) }
                    return lines
                }
                lines.append(l)
            }
        }

        private func send(_ data: Data) async throws {
            try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, Error>) in
                c.send(content: data, completion: .contentProcessed { $0 == nil ? go.resume() : go.resume(throwing: Problem.unreachable) })
            }
        }

        private func line() async throws -> String {
            while true {
                if let end = rest.range(of: Data("\r\n".utf8)) {
                    let l = String(decoding: rest[rest.startIndex..<end.lowerBound], as: UTF8.self)
                    rest = Data(rest[end.upperBound...])
                    return l
                }
                guard rest.count < 1_000_000 else { throw Problem.unreachable }
                rest += try await withCheckedThrowingContinuation { (go: CheckedContinuation<Data, Error>) in
                    c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                        if let data, !data.isEmpty { go.resume(returning: data) } else { go.resume(throwing: Problem.unreachable) }
                    }
                }
            }
        }
    }
}

/// The app passwords, in this Mac's keychain and nowhere else.
enum GmailKeychain {
    private static let service = "DroidDrop Gmail"
    private static func query(_ email: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: email.lowercased()]
    }

    static func save(_ email: String, _ password: String) -> Bool {
        remove(email)
        var q = query(email)
        q[kSecValueData] = Data(password.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecAttrLabel] = "DroidDrop: Gmail for \(email)"
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func password(_ email: String) -> String? {
        var q = query(email)
        q[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func remove(_ email: String) { SecItemDelete(query(email) as CFDictionary) }
}
