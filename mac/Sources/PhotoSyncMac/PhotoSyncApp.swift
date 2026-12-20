import AppKit
import SwiftUI

@main
struct PhotoSyncApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model)
        } label: {
            Image(systemName: model.isImporting ? "arrow.triangle.2.circlepath.camera.fill" : "camera")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            pairing
            if !model.devices.isEmpty { devices }
            stats
            if model.photosDenied && model.importToPhotos { photosWarning }
            Divider()
            settings
            if !model.activity.isEmpty { activity }
            Divider()
            updates
            footer
        }
        .padding(16)
        .frame(width: 380)
        .onAppear {
            model.refresh()
            Task { await model.loadAlbums() }
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "camera.fill").foregroundStyle(.tint)
            Text("PhotoSync").font(.headline)
            Spacer()
            Circle()
                .fill(model.port != nil ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(model.port != nil ? "Ready for phones" : model.serverStatus)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pairing code for the Android app").font(.caption).foregroundStyle(.secondary)
            Text(formattedCode)
                .font(.system(size: 28, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            if let port = model.port, !model.addresses.isEmpty {
                Text("If the phone can't find this Mac, enter \(model.addresses.map { "\($0):\(port)" }.joined(separator: " or "))")
                    .font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var formattedCode: String {
        let c = model.pairingCode
        guard c.count == 6 else { return c }
        return "\(c.prefix(3)) \(c.suffix(3))"
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Paired phones").font(.caption).foregroundStyle(.secondary)
            ForEach(model.devices) { device in
                HStack {
                    Image(systemName: "smartphone").foregroundStyle(.secondary)
                    Text(device.name).lineLimit(1)
                    Spacer()
                    if device.settings != nil {
                        Image(systemName: "checkmark.seal")
                            .foregroundStyle(.secondary)
                            .help("This phone's settings are saved on this Mac. After reinstalling the app, choose Restore when pairing.")
                    }
                    Button { model.removeDevice(device) } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Unpair this phone")
                }
            }
        }
    }

    private var stats: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                stat("Received", model.counts.total)
                stat("In Photos", model.counts.imported)
                stat("Waiting", model.counts.pending)
                stat("Failed", model.counts.failed, warn: model.counts.failed > 0)
                stat("On Mac", model.onMacCount,
                     detail: ByteCountFormatter.string(fromByteCount: model.onMacBytes, countStyle: .file))
                    .help("Received files still in the inbox folder on this Mac, and the space they use")
            }
            HStack(spacing: 8) {
                if model.isImporting {
                    ProgressView().controlSize(.small)
                    Text("Adding to Photos…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.counts.failed > 0 {
                    Button("Retry failed") { model.retryFailed() }.controlSize(.small)
                }
            }
        }
    }

    private func stat(_ title: String, _ value: Int, warn: Bool = false, detail: String? = nil) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.title3.monospacedDigit()).foregroundStyle(warn ? Color.red : Color.primary)
            Text(title).font(.caption2).foregroundStyle(.secondary)
            if let detail {
                Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var photosWarning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("PhotoSync isn't allowed to add to Photos.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button("Open Privacy Settings…") { model.openPhotosPrivacySettings() }.controlSize(.small)
        }
        .font(.callout)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Add received photos to Photos", isOn: $model.importToPhotos)

            Group {
                HStack {
                    Picker("Album", selection: $model.albumName) {
                        Text("None (library only)").tag("")
                        Divider()
                        ForEach(albumChoices, id: \.self) { Text($0).tag($0) }
                    }
                    Button { model.createAlbum() } label: { Image(systemName: "plus") }
                        .help("New album")
                    if !model.albumsLoaded {
                        Button { Task { await model.loadAlbums(ask: true) } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help("Load your albums from Photos")
                    }
                }
                Text(model.albumName.isEmpty
                     ? "Received photos go into your library only."
                     : "Received photos go into your library and the album “\(model.albumName)”.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("After adding", selection: $model.cleanup) {
                    ForEach(CleanupMode.allCases) { Text($0.label).tag($0) }
                }
                Text(model.cleanup.explanation)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!model.importToPhotos)

            HStack {
                Text("Inbox")
                Text((model.inboxURL.path as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Change…") { model.chooseInbox() }.controlSize(.small)
            }

            Toggle("Open at login", isOn: $model.launchAtLogin)

            sleepSection

            Text("For uploads to iCloud, turn on iCloud Photos in Photos › Settings › iCloud. Choose “Optimize Mac Storage” there too, or Photos keeps a full copy of every photo on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Albums from Photos, plus the chosen one even if Photos hasn't created it yet.
    private var albumChoices: [String] {
        var names = model.albums
        if !model.albumName.isEmpty && !names.contains(model.albumName) { names.insert(model.albumName, at: 0) }
        return names
    }

    private var sleepSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Receive while asleep or lid closed", isOn: $model.sleepSyncEnabled)
            Group {
                Picker("Wake every", selection: $model.sleepIntervalMinutes) {
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("hour").tag(60)
                    Text("2 hours").tag(120)
                    Text("4 hours").tag(240)
                }
                Picker("Stay awake up to", selection: $model.sleepWindowSeconds) {
                    Text("2 minutes").tag(120)
                    Text("4 minutes").tag(240)
                    Text("8 minutes").tag(480)
                }
                Picker("Only when", selection: $model.sleepChargingRule) {
                    ForEach(ChargingRule.allCases) { Text($0.label).tag($0) }
                }
                Toggle("If the phone isn't around, stay asleep until I use the Mac", isOn: $model.sleepSkipWhenAway)
                Text("After each wake-up the Mac looks for your phone on the Wi-Fi (3 tries). If it isn't there, the Mac goes straight back to sleep\(model.sleepSkipWhenAway ? " and skips the rest of the wake-ups until you open it" : ""). When the phone is there, the Mac stays awake until it's done. No wake-ups below 20% battery unless charging.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!model.sleepSyncEnabled)
            if let message = model.sleepMessage {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            if model.helperInstalled && !model.sleepSyncEnabled {
                Button("Remove sleep helper…") { model.removeSleepHelper() }.controlSize(.small)
            }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Recent activity").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(model.activity.prefix(4).enumerated()), id: \.offset) { _, line in
                Text(line).font(.caption.monospacedDigit()).lineLimit(1).truncationMode(.tail)
            }
        }
    }

    private var updates: some View {
        HStack(spacing: 8) {
            Text("Version \(Updater.currentVersion)").font(.caption).foregroundStyle(.secondary)
            Spacer()
            switch model.update {
            case .idle:
                Button("Check for Updates") { Task { await model.checkForUpdates() } }
            case .checking:
                ProgressView().controlSize(.small)
                Text("Checking…").font(.caption)
            case .upToDate:
                Text("Up to date").font(.caption).foregroundStyle(.secondary)
                Button("Check Again") { Task { await model.checkForUpdates() } }
            case let .available(build):
                Button("Update to 1.0.\(build)") { Task { await model.installUpdate(build: build) } }
                    .buttonStyle(.borderedProminent)
                    .help("Downloads the new version and restarts. Settings, paired phones and photos are kept.")
            case let .working(message):
                ProgressView().controlSize(.small)
                Text(message).font(.caption).lineLimit(1)
            case let .failed(message):
                Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                Button("Retry") { Task { await model.checkForUpdates() } }
            }
        }
        .controlSize(.small)
    }

    private var footer: some View {
        HStack {
            Button("Open Inbox") { model.openInbox() }
            if model.cleanup != .keep && model.counts.removable > 0 {
                Button("Clean Up \(model.counts.removable)") { model.cleanUpNow() }
                    .help("Apply the “After adding” setting to files already in Photos")
            }
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .controlSize(.small)
    }
}
