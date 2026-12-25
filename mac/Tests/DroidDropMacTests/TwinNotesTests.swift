import XCTest
@testable import DroidDropMac

final class TwinNotesTests: XCTestCase {
    private func banner(_ title: String, _ text: String, app: String = "WhatsApp") -> TwinNotes.Banner { .init(id: title + text, app: app, title: title, text: text) }
    private func same(_ b: TwinNotes.Banner, _ title: String, _ text: String, app: String = "WhatsApp") -> Bool { TwinNotes.isSame(b, app: app, title: title, text: text) }

    func testSameMessage() {
        XCTAssertTrue(same(banner("Anna", "Hi"), "Anna", "Hi"))
        XCTAssertTrue(same(banner("\u{200E}Anna", "See you at eight 👍"), "Anna", "See you at eight 👍 "))
        XCTAssertTrue(same(banner("Family", "Anna: Dinner is ready"), "Family", "Dinner is ready"))
        XCTAssertTrue(same(banner("Anna (#general, Our server)", "Who's coming tonight?", app: "Discord"), "#general", "Anna: Who's coming tonight?", app: "Discord"))
    }

    func testOtherMessages() {
        XCTAssertFalse(same(banner("Anna", "Hi"), "Ben", "Hi"))
        XCTAssertFalse(same(banner("Anna", "See you at eight"), "Anna", "See you at nine"))
        XCTAssertFalse(same(banner("Anna", "ok"), "Annabel", "ok, see you tomorrow"))
        XCTAssertFalse(same(banner("Anna", ""), "Anna", "Hi"))
        XCTAssertFalse(same(banner("Mail", "Your code is 123456", app: "Mail"), "Bank", "Your code is 654321", app: "Bank"))
    }

    func testRemembersForAMinute() {
        var t = TwinNotes()
        let now = Date()
        XCTAssertTrue(t.saw(banner("Anna", "Hi"), at: now))
        XCTAssertFalse(t.saw(banner("Anna", "Hi"), at: now.addingTimeInterval(1)))
        XCTAssertTrue(t.hasTwin(app: "WhatsApp", title: "Anna", text: "Hi", at: now.addingTimeInterval(50)))
        XCTAssertFalse(t.hasTwin(app: "WhatsApp", title: "Anna", text: "Hi", at: now.addingTimeInterval(70)))
    }

    func testOwnNotificationsAreNoTwins() {
        var t = TwinNotes()
        t.shown(title: "Anna", text: "Hi")
        XCTAssertFalse(t.saw(banner("Anna", "Hi")))
        XCTAssertFalse(t.hasTwin(app: "WhatsApp", title: "Anna", text: "Hi"))
    }
}
