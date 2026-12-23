import AppKit
import XCTest
@testable import DroidDropMac

final class NoteLinkTests: XCTestCase {
    private func url(_ package: String, _ change: (inout NoteLink) -> Void = { _ in }) -> String? {
        var n = NoteLink(key: "0|\(package)|1|null|10123", package: package)
        n.posted = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 12))!
        change(&n)
        return n.url?.absoluteString
    }

    func testGmailSearchesForTheMail() {
        let page = url("com.google.android.gm") {
            $0.title = "Anna de Vries"; $0.text = "Dinner & \"drinks\"?\nSee you at eight"; $0.account = "me@gmail.com"
        }
        XCTAssertEqual(page?.removingPercentEncoding,
                       "https://mail.google.com/mail/?authuser=me@gmail.com#search/from:(anna de vries) subject:(dinner drinks) after:2026/12/21")
        XCTAssertFalse(page!.contains(" ") || page!.contains("\""))
        XCTAssertTrue(url("com.google.android.gm") { $0.title = "Bol"; $0.text = "Your order is on its w…" }!.removingPercentEncoding!
            .contains("mail/#search/subject:(your order is on its) "))
        XCTAssertEqual(url("com.google.android.gm") { $0.account = "Work label" }, "https://mail.google.com/mail/#inbox")
    }

    func testSameMailbox() {
        XCTAssertTrue(NoteLink.isSameMailbox("Anna.de.Vries@gmail.com", "annadevries@googlemail.com"))
        XCTAssertTrue(NoteLink.isSameMailbox("anna+shop@gmail.com", "anna@gmail.com"))
        XCTAssertFalse(NoteLink.isSameMailbox("anna@gmail.com", "ann@gmail.com"))
        XCTAssertFalse(NoteLink.isSameMailbox("anna.b@work.com", "annab@work.com"))
    }

    func testGmailFindsShortenedSubjects() {
        func search(_ subject: String, from: String = "YBT") -> String? {
            url("com.google.android.gm") { $0.title = from; $0.text = subject }?.removingPercentEncoding?
                .replacingOccurrences(of: "https://mail.google.com/mail/#search/", with: "")
        }
        XCTAssertEqual(search("[Tcord3…] Run failed: Test clipboard sync - claude/project-thread-ca2d8l (15aa358)"),
                       "subject:(run failed test clipboard sync 15aa358) after:2026/12/21")
        XCTAssertEqual(search("Re: Hello -secret OR (world… "), "subject:(hello secret or) after:2026/12/21")
        XCTAssertEqual(search("Hi!", from: "Anna, Bob…"), "from:(anna) subject:(hi) after:2026/12/21")
        XCTAssertEqual(search("🎉", from: "Zoë"), "from:(zoë) after:2026/12/21")
        XCTAssertNil(search("…", from: "…")?.range(of: "search"))
    }

    func testGmailByTime() {
        func search(_ came: Double, _ posted: Double) -> String? {
            url("com.google.android.gm") { $0.text = "Dinner"; $0.time = Date(timeIntervalSince1970: came); $0.posted = Date(timeIntervalSince1970: posted) }?
                .removingPercentEncoding?.replacingOccurrences(of: "https://mail.google.com/mail/#search/", with: "")
        }
        XCTAssertEqual(search(1_800_000_000, 1_800_000_300), "-in:sent after:1799999940 before:1800000060")
        XCTAssertEqual(search(1_800_000_000, 1_800_000_001), "-in:sent after:1799999400 before:1800000060") // maybe the notification's own time
        XCTAssertTrue(search(1_800_009_000, 1_800_000_000)!.hasPrefix("subject:(dinner)")) // a time that can't be right
        let note = PhoneNote(LinkMessage(["t": "note", "key": "k", "pkg": "com.google.android.gm", "title": "a", "time": 1_800_000_300_000.0, "when": 1_800_000_000_000.0]))
        XCTAssertEqual(note?.link.time, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(PhoneNote(LinkMessage(["t": "note", "key": "k", "pkg": "p", "title": "a", "when": 0.0]))?.link.time)
    }

    func testGmailItself() {
        var note = NoteLink(key: "k", package: "com.google.android.gm", title: "Anna", text: "Dinner", posted: Date(timeIntervalSince1970: 1_800_000_300))
        XCTAssertEqual(note.gmailSearches.count, 1)
        note.time = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(Array(note.gmailSearches.prefix(2)), ["-in:sent after:1799999940 before:1800000060 from:(anna) subject:(dinner)", "-in:sent after:1799999940 before:1800000060"])
        XCTAssertEqual(NoteLink.gmail("me@gmail.com", conversation: "18c2")?.absoluteString, "https://mail.google.com/mail/?authuser=me%40gmail.com#inbox/18c2")
        XCTAssertEqual(GmailLookup.mailbox(#"* LIST (\All \HasNoChildren) "/" "[Gmail]/Alle berichten""#), "\"[Gmail]/Alle berichten\"")
        XCTAssertEqual(GmailLookup.nearest([#"* 1 FETCH (X-GM-THRID 255 UID 7 INTERNALDATE " 5-Jan-2027 10:00:00 +0000")"#,
                                            #"* 2 FETCH (X-GM-THRID 4096 UID 8 INTERNALDATE "05-Jan-2027 11:05:00 +0100")"#],
                                           to: Date(timeIntervalSince1970: 1_799_143_510)), "1000")
    }

    @MainActor func testMacIconFromThePhones() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<64 { for y in 0..<64 { rep.setColor(.red, atX: x, y: y) } }
        let icon = try XCTUnwrap(NoteAppMaker.icns(try XCTUnwrap(rep.representation(using: .png, properties: [:]))))
        let image = try XCTUnwrap(NSImage(data: icon))
        XCTAssertEqual(Set(image.representations.map(\.pixelsWide)), [128, 256, 512])
        XCTAssertNil(NoteAppMaker.icns(Data("no picture".utf8)))
    }

    func testConversations() {
        XCTAssertEqual(url("com.whatsapp") { $0.chat = "31612345678@s.whatsapp.net" }, "https://web.whatsapp.com/send?phone=31612345678")
        XCTAssertEqual(url("com.whatsapp") { $0.chat = "123456@lid" }, "https://web.whatsapp.com/")
        XCTAssertEqual(url("org.telegram.messenger") { $0.chat = "ndid_4242" }, "https://web.telegram.org/a/#4242")
        XCTAssertEqual(url("org.telegram.messenger") { $0.chat = "ndid_-4242" }, "https://web.telegram.org/a/")
    }

    func testDiscord() {
        let id = "1122334455667788990"
        XCTAssertEqual(url("com.discord") { $0.chat = id }, "https://discord.com/channels/@me/\(id)")
        XCTAssertEqual(url("com.discord") { $0.chat = "channel_\(id)" }, "https://discord.com/channels/@me/\(id)")
        XCTAssertEqual(url("com.discord") { $0.chat = id; $0.isGroup = true; $0.title = "Weekend plans" }, "https://discord.com/channels/@me/\(id)")
        XCTAssertEqual(url("com.discord") { $0.chat = id; $0.isGroup = true; $0.title = "Anna (#general, My server)" }, "https://discord.com/channels/@me")
        XCTAssertEqual(url("com.discord") { $0.chat = "99" }, "https://discord.com/channels/@me")
        XCTAssertEqual(url("com.discord"), "https://discord.com/channels/@me")
    }

    func testMessagesOpenTheInbox() {
        XCTAssertEqual(url("com.instagram.android") { $0.isMessage = true }, "https://www.instagram.com/direct/inbox/")
        XCTAssertEqual(url("com.instagram.android") { $0.isMessage = false }, "https://www.instagram.com/")
        XCTAssertEqual(url("com.twitter.android"), "https://x.com/notifications")
        XCTAssertNil(url("org.thoughtcrime.securesms") { $0.site = "signal.org"; $0.isMessage = true })
    }

    func testOtherApps() {
        XCTAssertEqual(url("nl.nos.app") { $0.site = "nos.nl" }, "https://nos.nl/")
        XCTAssertNil(url("nl.nos.app") { $0.site = "nos.nl/evil?x=" })
        XCTAssertNil(url("com.sec.android.app.clockpackage"))
        XCTAssertEqual(url("com.android.chrome") { $0.key = "0|com.android.chrome|-1|p#https://news.example.com#0x|10100" }, "https://news.example.com/")
        XCTAssertNil(url("com.android.chrome"))
    }

    func testSurvivesTheNotification() throws {
        let note = try XCTUnwrap(PhoneNote(LinkMessage(["t": "note", "key": "k", "pkg": "p", "title": "a", "sub": "me@x.nl", "time": 1_000_000.0, "group": true, "msg": true])))
        XCTAssertEqual(try JSONDecoder().decode(NoteLink.self, from: JSONEncoder().encode(note.link)), note.link)
        XCTAssertEqual(note.link.posted, Date(timeIntervalSince1970: 1000))
        XCTAssertTrue(note.link.isGroup && note.link.account == "me@x.nl" && note.link.isMessage == true)
        // Left on screen by the version before, without isMessage.
        let old = #"{"key":"k","package":"com.discord","title":"a","text":"b","isGroup":false,"posted":0}"#
        XCTAssertNil(try JSONDecoder().decode(NoteLink.self, from: Data(old.utf8)).isMessage)
    }
}
