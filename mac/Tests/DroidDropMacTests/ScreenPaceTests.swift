import XCTest
@testable import DroidDropMac

final class ScreenPaceTests: XCTestCase {
    /// Sends pictures as fast as allowed over a network that carries `mbit`, and returns the longest wait in the last second.
    private func run(_ pace: inout ScreenPace, mbit: Double, seconds: Double) -> Double {
        var free = 0.0, underway: [(n: Int, sent: Double, there: Double)] = [], longest = 0.0
        for tick in 0..<Int(seconds * 60) {
            let now = Double(tick) / 60
            while let first = underway.first, first.there <= now {
                underway.removeFirst()
                XCTAssertTrue(pace.seen(first.n, at: first.there))
                if now > seconds - 1 { longest = max(longest, first.there - first.sent) }
            }
            guard underway.count < ScreenPace.limit else { continue }
            let size = pace.rate / 8 / 60
            free = max(free, now) + Double(size * 8) / (mbit * 1e6)
            underway.append((pace.sending(size, at: now), now, free + 0.004))
        }
        pace.startOver()
        return longest
    }

    func testSlowWiFiGetsLessDetailInsteadOfDelay() {
        var pace = ScreenPace()
        XCTAssertLessThan(run(&pace, mbit: 4, seconds: 10), 0.06)
        XCTAssertLessThan(pace.rate, 5_000_000)
        XCTAssertGreaterThanOrEqual(pace.rate, ScreenPace.least)
        // Back near the router.
        XCTAssertLessThan(run(&pace, mbit: 100, seconds: 20), 0.03)
        XCTAssertEqual(pace.rate, ScreenPace.most)
    }

    func testForgetsWhatWasUnderway() {
        var pace = ScreenPace()
        let n = pace.sending(1_000, at: 0)
        pace.startOver()
        XCTAssertFalse(pace.seen(n, at: 1))
        XCTAssertFalse(pace.seen(99, at: 1))
    }
}
