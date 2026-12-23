import XCTest
@testable import DroidDropMac

/// Stands in for the old Clipboard Sync tool being loaded in MacMod's.
@objc(MMClipTool) private final class OldClipTool: NSObject {}

@MainActor
final class ClipMoveTests: XCTestCase {
    private let key = "tool.clipboard.enabled"

    private func fresh(_ name: String) -> UserDefaults {
        let d = UserDefaults(suiteName: "droiddrop.test.\(name)")!
        d.removePersistentDomain(forName: "droiddrop.test.\(name)")
        return d
    }

    func testTheOldToolGoesOffAndClipboardSyncStaysOn() {
        let mods = fresh("mods"), clip = fresh("clip")
        mods.set(true, forKey: key)
        ClipMove.takeOver(from: mods, to: clip)
        XCTAssertFalse(mods.bool(forKey: key))
        XCTAssertTrue(clip.bool(forKey: ClipMove.onKey))
        // The next launch finds the old tool off, which isn't the person's choice.
        ClipMove.takeOver(from: mods, to: clip)
        XCTAssertTrue(clip.bool(forKey: ClipMove.onKey))
    }

    func testClipboardSyncThatWasOffStaysOff() {
        let mods = fresh("mods"), clip = fresh("clip")
        mods.set(false, forKey: key)
        ClipMove.takeOver(from: mods, to: clip)
        XCTAssertEqual(clip.object(forKey: ClipMove.onKey) as? Bool, false)
    }

    func testItWaitsWhileTheOldToolIsOn() {
        AppDefaults.embedded = true
        UserDefaults.standard.set(true, forKey: key)
        defer { AppDefaults.embedded = false; UserDefaults.standard.removeObject(forKey: key) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sync = ClipSync(defaults: fresh("sync"), folder: folder)
        sync.startOrStop()
        XCTAssertFalse(sync.isRunning)
        XCTAssertTrue(sync.oldToolIsOn)
        UserDefaults.standard.set(false, forKey: key)
        sync.startOrStop()
        XCTAssertTrue(sync.isRunning)
        sync.stop()
    }
}
