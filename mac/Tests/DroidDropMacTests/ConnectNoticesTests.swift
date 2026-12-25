import XCTest
@testable import DroidDropMac

final class ConnectNoticesTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    func testAPhoneThatConnectsIsNews() {
        var notices = ConnectNotices()
        XCTAssertEqual(notices.news(online: ["a"], at: start), ["a"])
        XCTAssertEqual(notices.news(online: ["a", "b"], at: start + 1), ["b"])
        XCTAssertEqual(notices.news(online: ["a", "b"], at: start + 2), [])
    }

    func testAShortDropIsNotNews() {
        var notices = ConnectNotices()
        _ = notices.news(online: ["a"], at: start)
        _ = notices.news(online: [], at: start + 100)
        XCTAssertEqual(notices.news(online: ["a"], at: start + 110), [])
        _ = notices.news(online: [], at: start + 200)
        XCTAssertEqual(notices.news(online: ["a"], at: start + 200 + ConnectNotices.quiet), ["a"])
    }
}
