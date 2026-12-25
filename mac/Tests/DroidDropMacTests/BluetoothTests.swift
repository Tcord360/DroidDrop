import XCTest
@testable import DroidDropMac

final class BluetoothTests: XCTestCase {
    /// The phone finds the same in Bluetooth.kt.
    func testAnnouncesItsChannel() {
        XCTAssertEqual(BluetoothRadio.announced(193), "D201DD09-7A5E-4B0C-9D1F-6C1B5A3E00C1")
    }

    func testSaysHowLongAFileTakes() {
        let times = [1_000_000: "about a minute", 5_000_000: "about 2 minutes", 100_000_000: "about 40 minutes", 145_000_000: "about an hour", 1_000_000_000: "about 7 hours"]
        for (size, text) in times { XCTAssertEqual(Bluetooth.time(for: Int64(size)), text) }
    }
}
