import AppKit
import SwiftUI
import XCTest
@testable import DroidDropMac

final class SettingsWindowTests: XCTestCase {
    /// Settings in a window like MacMod's, which takes the page's size once and lets the page fill it.
    @MainActor
    func testTheWindowKeepsItsSize() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let model = AppModel(preview: true)
        model.loadPreviewData(.busy)
        let page = NSHostingController(rootView: SettingsView().environmentObject(model))
        let root = NSViewController()
        root.view = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 600))
        root.addChild(page)
        page.view.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(page.view)
        NSLayoutConstraint.activate([
            page.view.topAnchor.constraint(equalTo: root.view.topAnchor), page.view.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
            page.view.leadingAnchor.constraint(equalTo: root.view.leadingAnchor), page.view.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
        ])
        let window = NSWindow(contentViewController: root)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(page.view.fittingSize)
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.sheets.forEach(window.endSheet); window.close() }
        func settle(_ seconds: Double = 1) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        settle()
        let size = window.frame.size
        print("settings window: \(size)")
        XCTAssertLessThan(size.height, 720)

        for tab in SettingsTab.allCases {
            model.settingsTab = tab
            settle()
            print("  \(tab.rawValue): \(window.frame.size)")
            XCTAssertEqual(window.frame.size, size, "\(tab.rawValue)")
        }
        model.settingsTab = .phone
        settle()
        model.link.gmailOpening = .mail // as someone picks it, which opens Connect Gmail
        settle(2)
        XCTAssertEqual(window.sheets.count, 1, "Connect Gmail should open")
        print("  Connect Gmail: \(window.frame.size), \(window.sheets.map(\.frame.size))")
        XCTAssertEqual(window.frame.size, size)
        XCTAssertLessThan(try XCTUnwrap(window.sheets.first).frame.height, size.height)
    }
}
