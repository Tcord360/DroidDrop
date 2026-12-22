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
