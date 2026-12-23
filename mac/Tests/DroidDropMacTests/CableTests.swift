import XCTest
@testable import DroidDropMac

final class CableTests: XCTestCase {
    func testRecognisesPhones() {
        let files = USBKind(6, 1, 1, "MTP"), adb = USBKind(255, 66, 1), modem = USBKind(2, 2, 1), keyboard = USBKind(3, 1, 1)
        func phone(_ vendor: Int, _ product: Int, _ parts: USBKind...) -> String {
            USBKind.phone(vendor: vendor, product: product, parts).map { "\($0.isAccessory ? "accessory " : "")\($0.hasAdb ? "adb " : "")\($0.sharesInternet ? "internet" : "")" } ?? "-"
        }
        XCTAssertEqual(phone(0x04E8, 0x6860, files, modem), "")                                    // Samsung
        XCTAssertEqual(phone(0x04E8, 0x6860, files, modem, adb), "adb ")
        XCTAssertEqual(phone(0x18D1, 0x4EE1, USBKind(255, 255, 0, "MTP")), "")                     // Pixel
        XCTAssertEqual(phone(0x04E8, 0x6863, USBKind(224, 1, 3), USBKind(10, 0, 0), adb), "adb internet")
        XCTAssertEqual(phone(0x18D1, 0x2D01, USBKind(255, 255, 0), adb), "accessory adb ")
        XCTAssertEqual(phone(0x18D1, 0x2D00, USBKind(255, 255, 0)), "accessory ")
        XCTAssertEqual(phone(0x04E8, 0x61F5, USBKind(8, 6, 80)), "-")                              // a Samsung disk
        XCTAssertEqual(phone(0x046D, 0xC31C, keyboard), "-")
    }

    func testPiecesNeverEndOnAPacket() {
        for n in 0...2100 {
            let whole = CableFrame.padded(CableFrame.make(.data, 1, Data(count: n)))
            XCTAssertNotEqual(whole.count % 512, 0)
        }
        XCTAssertEqual(CableFrame.padded(Data(count: CableFrame.largest * 2)).count, CableFrame.largest * 2)
    }

    /// The same as in the Android app's Cable.kt and in cable_peer.py.
    func testProof() {
        XCTAssertEqual(Cable.hash(ofToken: "secret"), "GlNqU1PHRrZtF7sPpw+vzyQF824aNcNF2Dge4tmW2wY=")
        XCTAssertEqual(Cable.proof(token: "secret", session: "s"), "5jw7zASCncR+RoDL4dDrNApRhHHsgIsvcV1muO8WauQ=")
    }
}
