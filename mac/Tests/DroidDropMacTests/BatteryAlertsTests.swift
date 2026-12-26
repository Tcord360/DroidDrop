import XCTest
@testable import DroidDropMac

final class BatteryAlertsTests: XCTestCase {
    private var alerts = BatteryAlerts()

    private func news(_ percent: Int, charging: Bool = false, low: Int = 20, high: Int = 80) -> BatteryAlerts.Alert? {
        alerts.news(percent: percent, charging: charging, low: low, high: high)
    }

    func testSaysEachLevelOnce() {
        XCTAssertNil(news(21))
        XCTAssertEqual(news(20), .low)
        XCTAssertNil(news(19))
        XCTAssertNil(news(79, charging: true))
        XCTAssertEqual(news(80, charging: true), .high)
        XCTAssertNil(news(81, charging: true))
    }

    func testAgainOnlyAfterItMovedWellAway() {
        XCTAssertEqual(news(20), .low)
        XCTAssertNil(news(22))
        XCTAssertNil(news(20))
        XCTAssertNil(news(23))
        XCTAssertEqual(news(20), .low)
    }

    func testChargerAndSettings() {
        XCTAssertNil(news(10, charging: true))
        XCTAssertNil(news(100))
        XCTAssertNil(news(10, low: 0))
        XCTAssertNil(news(100, charging: true, high: 0))
        XCTAssertEqual(news(30, low: 40), .low)
        XCTAssertEqual(news(30, low: 30), .low)
        XCTAssertEqual(news(100, charging: true, high: 100), .high)
    }
}
