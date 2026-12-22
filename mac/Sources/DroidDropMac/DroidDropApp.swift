import AppKit
import SwiftUI

@main
struct DroidDropApp: App {
    @StateObject private var model = AppModel()

    init() {
        // `DroidDrop --render-ui <folder>` draws the menu and settings to PNGs and quits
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
            if model.isImporting {
                Image(systemName: "arrow.triangle.2.circlepath")
            } else {
                Image(nsImage: DroidDropLogo.menuBarImage)
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}
