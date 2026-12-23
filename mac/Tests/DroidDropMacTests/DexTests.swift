import AppKit
import XCTest
@testable import DroidDropMac

final class DexTests: XCTestCase {
    private func same(_ a: [[String: Any]], _ b: [[String: Any]], line: UInt = #line) {
        XCTAssertEqual(a as NSArray, b as NSArray, line: line)
    }

    func testCommandIsControl() {
        var h = DexHands()
        same(h.hold(.command), [["t": "keys", "m": 1, "k": []]])
        same(h.key(8, true), [["t": "keys", "m": 1, "k": [6]]])
        // macOS never said that C came up.
        same(h.hold([]), [["t": "keys", "m": 0, "k": []]])
        same(h.hold([]), [])
    }

    func testLettersAndDigitsHaveTheirUSBNumbers() {
        XCTAssertEqual([0, 6, 18, 29, 36, 126].map { DexHands.usages[$0] }, [0x04, 0x1D, 0x1E, 0x27, 0x28, 0x52]) // A, Z, 1, 0, Return, up
        XCTAssertEqual(Set(DexHands.usages.values).count, DexHands.usages.count)
    }

    func testSmallMovementsAddUp() {
        var h = DexHands()
        h.scale = 1.5
        same(h.move(0.5, 0), [])
        same(h.move(0.5, -2), [["t": "mouse", "b": 0, "x": 1, "y": -3, "w": 0, "h": 0]])
    }

    func testTrackpadBecomesAWheel() {
        var h = DexHands()
        same(h.scroll(0, 20, fine: true), [])
        same(h.scroll(0, 20, fine: true), [["t": "mouse", "b": 0, "x": 0, "y": 0, "w": 1, "h": 0]])
        same(h.scroll(0, -20, fine: true), []) // the other way starts over
        same(h.scroll(0, 0.1, fine: false), [["t": "mouse", "b": 0, "x": 0, "y": 0, "w": 1, "h": 0]])
    }

    func testDraggingKeepsTheButton() {
        var h = DexHands()
        _ = h.press(1, true)
        same(h.move(3, 0), [["t": "mouse", "b": 1, "x": 3, "y": 0, "w": 0, "h": 0]])
        same(h.letGo(), [["t": "keys", "m": 0, "k": []], ["t": "mouse", "b": 0, "x": 0, "y": 0, "w": 0, "h": 0]])
    }

    func testShapeFollowsTheScreen() {
        let (air, dpi) = DexScreen.shape(points: CGSize(width: 1470, height: 924), pixelsPerPoint: 2, zoom: 1)
        XCTAssertEqual(air, CGSize(width: 2560, height: 1600))
        XCTAssertEqual(dpi, 279)
        let (plain, plainDpi) = DexScreen.shape(points: CGSize(width: 1920, height: 1080), pixelsPerPoint: 1, zoom: 1)
        XCTAssertEqual(plain, CGSize(width: 1920, height: 1072))
        XCTAssertEqual(plainDpi, 160)
    }

    func testPicksThePhone() {
        func d(_ serial: String, _ model: String?, usb: Bool, _ state: String = "device") -> Adb.Device { Adb.Device(serial: serial, state: state, usb: usb, model: model) }
        let name = "Samsung SM-S721B"
        XCTAssertEqual(DexScreen.pick(name, from: [d("e", "sdk gphone64", usb: false), d("w", "SM S721B", usb: false), d("u", "SM S721B", usb: true)])?.serial, "u")
        XCTAssertEqual(DexScreen.pick(name, serial: "v", from: [d("u", "SM S721B", usb: true), d("v", "SM S721B", usb: true)])?.serial, "v")
        XCTAssertNil(DexScreen.pick(name, from: [d("u", nil, usb: true, "unauthorized")]))
        XCTAssertNil(DexScreen.pick(name, from: [d("a", "Pixel 9", usb: true), d("b", "Pixel 8", usb: true)]))
        XCTAssertNil(DexScreen.pick(name, from: [d("emulator-5554", "sdk gphone64", usb: false)]))
    }
}
