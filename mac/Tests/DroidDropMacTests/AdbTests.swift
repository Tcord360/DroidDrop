import XCTest
@testable import DroidDropMac

final class AdbTests: XCTestCase {
    func testReadsTheListOfPhones() {
        let list = Adb.parse("""
        R5CX12ABCDE            device usb:1-1 product:r12sxeea model:SM_S721B device:r12s transport_id:3
        emulator-5554          device product:sdk model:Pixel_6 device:emu transport_id:1
        192.168.1.20:41234     device product:r12s model:SM_S721B device:r12s transport_id:4
        ABC                    unauthorized usb:2-1 transport_id:5

        """)
        XCTAssertEqual(list.map(\.serial), ["R5CX12ABCDE", "emulator-5554", "192.168.1.20:41234", "ABC"])
        XCTAssertEqual(list.map(\.usb), [true, false, false, true])
        XCTAssertEqual(list.map(\.isReady), [true, true, true, false])
        XCTAssertEqual(list[0].model, "SM S721B")
    }

    func testPicksThePhoneThatShouldStopAsking() {
        func phone(_ serial: String, _ state: String = "device", usb: Bool = true) -> Adb.Device { .init(serial: serial, state: state, usb: usb, model: nil) }
        XCTAssertEqual(ScreenPermission.pick([], nil), .failure(.noPhone))
        XCTAssertEqual(ScreenPermission.pick([phone("a", "unauthorized")], nil), .failure(.notAllowed))
        XCTAssertEqual(ScreenPermission.pick([phone("a")], "other"), .success(phone("a")))
        XCTAssertEqual(ScreenPermission.pick([phone("a"), phone("b")], nil), .failure(.several))
        XCTAssertEqual(ScreenPermission.pick([phone("a"), phone("b")], "b"), .success(phone("b")))
        XCTAssertTrue(ScreenPermission.allows("PROJECT_MEDIA: allow; time=+3m2s ago"))
        XCTAssertFalse(ScreenPermission.allows("No operations.\nDefault mode: ignore"))
        XCTAssertFalse(ScreenPermission.allows("PROJECT_MEDIA: ignore; rejectTime=+3m2s ago"))
    }
}
