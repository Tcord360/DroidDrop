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
                       "https://mail.google.com/mail/?authuser=me@gmail.com#search/from:\"Anna de Vries\" subject:\"Dinner &  drinks ?\" after:2026/12/21")
        XCTAssertFalse(page!.contains(" ") || page!.contains("\""))
        XCTAssertTrue(url("com.google.android.gm") { $0.title = "Bol"; $0.text = "Your order is on its w…" }!.removingPercentEncoding!
            .contains("mail/#search/from:\"Bol\" subject:\"Your order is on its\" "))
        XCTAssertEqual(url("com.google.android.gm") { $0.account = "Work label" }, "https://mail.google.com/mail/#inbox")
    }

    func testConversations() {
        XCTAssertEqual(url("com.whatsapp") { $0.chat = "31612345678@s.whatsapp.net" }, "https://web.whatsapp.com/send?phone=31612345678")
        XCTAssertEqual(url("com.whatsapp") { $0.chat = "123456@lid" }, "https://web.whatsapp.com/")
        XCTAssertEqual(url("org.telegram.messenger") { $0.chat = "ndid_4242" }, "https://web.telegram.org/a/#4242")
        XCTAssertEqual(url("org.telegram.messenger") { $0.chat = "ndid_-4242" }, "https://web.telegram.org/a/")
        XCTAssertEqual(url("com.discord") { $0.chat = "99" }, "https://discord.com/channels/@me/99")
        XCTAssertEqual(url("com.discord") { $0.chat = "99"; $0.isGroup = true }, "https://discord.com/channels/@me")
    }

    func testOtherApps() {
        XCTAssertEqual(url("nl.nos.app") { $0.site = "nos.nl" }, "https://nos.nl/")
        XCTAssertNil(url("nl.nos.app") { $0.site = "nos.nl/evil?x=" })
        XCTAssertNil(url("com.sec.android.app.clockpackage"))
        XCTAssertEqual(url("com.android.chrome") { $0.key = "0|com.android.chrome|-1|p#https://news.example.com#0x|10100" }, "https://news.example.com/")
        XCTAssertNil(url("com.android.chrome"))
    }

    func testSurvivesTheNotification() throws {
        let note = try XCTUnwrap(PhoneNote(LinkMessage(["t": "note", "key": "k", "pkg": "p", "title": "a", "sub": "me@x.nl", "time": 1_000_000.0, "group": true])))
        XCTAssertEqual(try JSONDecoder().decode(NoteLink.self, from: JSONEncoder().encode(note.link)), note.link)
        XCTAssertEqual(note.link.posted, Date(timeIntervalSince1970: 1000))
        XCTAssertTrue(note.link.isGroup && note.link.account == "me@x.nl")
    }
}
