import XCTest
@testable import DroidDropMac

final class ExtraDisplayTests: XCTestCase {
    @MainActor func testSize() {
        let s = ExtraDisplay.Size(width: 2340, height: 1080, tall: 720)
        XCTAssertEqual(s?.points, CGSize(width: 1560, height: 720))
        XCTAssertEqual(s?.pixels, CGSize(width: 2340, height: 1080))
        // Video needs even numbers.
        let odd = ExtraDisplay.Size(width: 2341, height: 1079, tall: 541)
        XCTAssertEqual(odd.map { [$0.pixels.width, $0.pixels.height, $0.points.width, $0.points.height].map { Int($0) % 2 } }, [0, 0, 0, 0])
        XCTAssertEqual(ExtraDisplay.Size(width: 2340, height: 1080, tall: 1)?.points.height, 400)
        XCTAssertNil(ExtraDisplay.Size(width: 0, height: 1080, tall: 720))
        XCTAssertNil(ExtraDisplay.Size(width: .nan, height: 1080, tall: 720))
        XCTAssertNil(ExtraDisplay.Size(width: 8000, height: 400, tall: 720))
    }
}
