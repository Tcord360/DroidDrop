import AppKit
import SwiftUI

@main
struct PhotoSyncApp: App {
    @StateObject private var model = AppModel()

    init() {
        // `PhotoSync --render-ui <folder>` draws the menu and settings to PNGs and quits
        // (used by the cloud build to check the design).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-ui"), i + 1 < args.count {
            UIRenderer.run(outputDir: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model)
        } label: {
            Image(systemName: model.isImporting ? "arrow.triangle.2.circlepath.camera.fill" : "camera")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}
