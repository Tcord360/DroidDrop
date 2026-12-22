import AppKit
import SwiftUI

// MARK: - Building blocks

/// A softly filled rounded panel that groups related rows.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .glassSurface(RoundedRectangle(cornerRadius: LiquidGlass.cardRadius, style: .continuous))
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }
}

/// Icon + title + optional subtitle, the standard row inside a card.
struct CardRow<Trailing: View>: View {
    let symbol: String
    var tint: Color = .accentColor
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(iconTile.fill(tint.opacity(LiquidGlass.isAvailable ? 0.18 : 0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, LiquidGlass.isAvailable ? 12 : 10)
        .padding(.vertical, 8)
    }

    /// Round icon tiles with glass, matching macOS 26; rounded squares before.
    private var iconTile: AnyShape {
        LiquidGlass.isAvailable ? AnyShape(Circle())
                                : AnyShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

extension CardRow where Trailing == EmptyView {
    init(symbol: String, tint: Color = .accentColor, title: String, subtitle: String? = nil) {
        self.init(symbol: symbol, tint: tint, title: title, subtitle: subtitle) { EmptyView() }
    }
}

private let numberFormat: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f
}()

func formatCount(_ n: Int) -> String { numberFormat.string(from: NSNumber(value: n)) ?? "\(n)" }

func formatBytes(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowsNonnumericFormatting = false // "0 KB", not "Zero KB"
    return f.string(fromByteCount: bytes)
}

func relativeTime(_ date: Date, now: Date = Date()) -> String {
    let s = now.timeIntervalSince(date)
    if s < 60 { return "just now" }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .abbreviated
    return f.localizedString(for: date, relativeTo: now)
}

// MARK: - Menu

struct MenuView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 12)

            VStack(alignment: .leading, spacing: 12) {
                if !AppDefaults.embedded { updateCard }
                statusCard
                if model.photosDenied && model.importToPhotos { photosWarning }
                phonesSection
                if !model.devices.isEmpty { LinkSection(link: model.link, storage: model.link.storage) }
                sleepCard
                if !model.activity.isEmpty { activitySection }
            }
            .padding(.horizontal, 12)

            footer
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .padding(.top, 4)
        }
        .frame(width: 340)
        .onAppear {
            guard !model.isPreview else { return }
            model.refresh(scanDisk: true)
            model.link.recheckNotifications()
            model.checkForUpdatesNowAndThen()
            Task { await model.loadAlbums() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            appIcon

            VStack(alignment: .leading, spacing: 2) {
                Text("DroidDrop").font(.system(size: 15, weight: .semibold))
                HStack(spacing: 5) {
                    Circle().fill(model.port != nil ? Color.green : Color.orange).frame(width: 7, height: 7)
                    Text(headerStatus).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            settingsButton
        }
    }

    private static let brandBlue = Color(red: 0.18, green: 0.47, blue: 0.98)

    @ViewBuilder private var appIcon: some View {
        let shape = RoundedRectangle(cornerRadius: LiquidGlass.isAvailable ? 11 : 9, style: .continuous)
        let glyph = Image(systemName: "camera.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
        if LiquidGlass.isAvailable {
            glyph.glassSurface(shape, tint: Self.brandBlue)
        } else {
            glyph.background(shape.fill(LinearGradient(colors: [Color(red: 0.25, green: 0.56, blue: 1.0),
                                                               Color(red: 0.12, green: 0.38, blue: 0.92)],
                                                      startPoint: .top, endPoint: .bottom)))
        }
    }

    @ViewBuilder private var settingsButton: some View {
        if LiquidGlass.isAvailable {
            OpenSettingsButton {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 20, height: 20)
            }
            .glassButton(circle: true)
            .help("Settings")
        } else {
            OpenSettingsButton {
                Image(systemName: "gearshape")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Settings")
        }
    }

    private var headerStatus: String {
        guard model.port != nil else { return model.serverStatus }
        if let ip = model.addresses.first { return "Ready · \(ip)" }
        return "Ready for phones"
    }

    // MARK: Update

    /// Only when there's something to say; the Update button in the footer is always there.
    @ViewBuilder private var updateCard: some View {
        switch model.update {
        case let .available(build):
            Card {
                CardRow(symbol: "arrow.down.circle.fill", title: "Version 1.0.\(build) is ready",
                        subtitle: "Keeps your settings and phones") {
                    Button("Update") { Task { await model.updateNow() } }.glassButton(prominent: true).controlSize(.small)
                }
            }
        case .checking: updateRow("Looking for a newer version…")
        case let .working(message): updateRow(message)
        case .upToDate: Card { CardRow(symbol: "checkmark.circle.fill", tint: .green, title: "You have the latest version", subtitle: Updater.currentVersion) }
        case let .failed(message):
            Card { CardRow(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Updating didn't work", subtitle: message) }.help(message)
        case .idle: EmptyView()
        }
    }

    private func updateRow(_ text: String) -> some View {
        Card { CardRow(symbol: "arrow.down.circle", title: text) { ProgressView().controlSize(.small) } }
    }

    // MARK: Status

    private var statusCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(formatCount(model.counts.imported))
                            .font(.system(size: 30, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text(model.importToPhotos ? "photos & videos in Photos" : "photos & videos received")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    statusBadge
                }

                if model.isImporting || model.counts.pending > 0 {
                    let total = Double(model.counts.pending + model.counts.imported)
                    ProgressView(value: total > 0 ? Double(model.counts.imported) / total : 0)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                }

                Divider().opacity(0.6)

                HStack(spacing: 0) {
                    miniStat("Waiting", formatCount(model.counts.pending), symbol: "clock")
                    miniStat("Failed", formatCount(model.counts.failed), symbol: "exclamationmark.triangle",
                             warn: model.counts.failed > 0)
                    miniStat("In inbox", formatBytes(model.onMacBytes),
                             symbol: "internaldrive")
                        .help("\(formatCount(model.onMacCount)) received files still in the inbox folder on this Mac")
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder private var statusBadge: some View {
        if model.counts.failed > 0 {
            Button { model.retryFailed() } label: {
                Label("Retry failed", systemImage: "arrow.clockwise")
            }
            .glassButton()
            .controlSize(.small)
        } else if model.isImporting || model.counts.pending > 0 {
            badge("Adding \(formatCount(model.counts.pending))…", symbol: "arrow.triangle.2.circlepath", tint: .accentColor)
        } else if model.devices.isEmpty {
            badge("No phone yet", symbol: "iphone.slash", tint: .secondary)
        } else {
            badge("Up to date", symbol: "checkmark.circle.fill", tint: .green)
        }
    }

    private func badge(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .glassSurface(Capsule(), tint: tint == .secondary ? nil : tint.opacity(0.18),
                          fallbackFill: tint.opacity(0.12), fallbackStroke: nil)
    }

    private func miniStat(_ title: String, _ value: String, symbol: String, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(warn ? Color.red : Color.primary)
            Label(title, systemImage: symbol)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var photosWarning: some View {
        Card {
            CardRow(symbol: "exclamationmark.triangle.fill", tint: .orange,
                    title: "Can't add to Photos", subtitle: "Allow DroidDrop in Privacy settings") {
                Button("Open…") { model.openPhotosPrivacySettings() }.glassButton().controlSize(.small)
            }
        }
    }

    // MARK: Phones

    private var phonesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Phones")
            Card {
                ForEach(Array(model.devices.enumerated()), id: \.element.id) { index, device in
                    if index > 0 { Divider().padding(.leading, 46) }
                    CardRow(symbol: "iphone", title: device.name, subtitle: phoneSubtitle(device)) {
                        Menu {
                            Button("Unpair \(device.name)", role: .destructive) { model.removeDevice(device) }
                        } label: {
                            Image(systemName: "ellipsis")
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
                if !model.devices.isEmpty { Divider().padding(.leading, 46) }
                CardRow(symbol: "plus", tint: .secondary, title: "Pair a phone",
                        subtitle: pairHint) {
                    Text(formattedCode)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, LiquidGlass.isAvailable ? 10 : 8).padding(.vertical, 3)
                        .glassSurface(RoundedRectangle(cornerRadius: LiquidGlass.isAvailable ? 9 : 6, style: .continuous),
                                      fallbackFill: Color.primary.opacity(0.07), fallbackStroke: nil)
                }
                .help("Enter this code in the DroidDrop app on your phone")
            }
        }
    }

    private func phoneSubtitle(_ d: PairedDevice) -> String {
        var parts: [String] = []
        if let seen = d.lastSeen { parts.append("Seen \(relativeTime(seen))") }
        if d.settings != nil { parts.append("settings backed up") }
        return parts.isEmpty ? "Paired" : parts.joined(separator: " · ")
    }

    private var pairHint: String {
        guard let port = model.port, let ip = model.addresses.first else { return "Enter this code in the app" }
        return port == SyncService.preferredPort ? "or use \(ip)" : "or use \(ip):\(port)"
    }

    private var formattedCode: String {
        let c = model.pairingCode
        guard c.count == 6 else { return c }
        return "\(c.prefix(3)) \(c.suffix(3))"
    }

    // MARK: Sleep

    private var sleepCard: some View {
        Card {
            CardRow(symbol: "moon.fill", tint: .indigo, title: "Receive while asleep", subtitle: sleepSummary) {
                Toggle("", isOn: $model.sleepSyncEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
    }

    private var sleepSummary: String {
        guard model.sleepSyncEnabled else { return "Off · Mac must be awake to receive" }
        let every = model.sleepIntervalMinutes >= 60
            ? (model.sleepIntervalMinutes == 60 ? "Every hour" : "Every \(model.sleepIntervalMinutes / 60) hours")
            : "Every \(model.sleepIntervalMinutes) min"
        switch model.sleepChargingRule {
        case .always: return every
        case .mac: return "\(every) · when Mac charges"
        case .phone: return "\(every) · when phone charges"
        case .both: return "\(every) · when both charge"
        case .custom: return "\(every) · custom rules"
        }
    }

    // MARK: Activity

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Recent")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.activity.prefix(3)) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 11))
                            .foregroundStyle(item.isError ? Color.orange : Color.secondary)
                            .frame(width: 16)
                        Text(item.text)
                            .font(.system(size: 12))
                            .foregroundStyle(item.isError ? Color.primary : Color.primary.opacity(0.85))
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 6)
                        Text(relativeTime(item.date))
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    .help(item.text)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    // MARK: Footer

    private var footer: some View {
        GlassGroup(spacing: 8) { footerButtons }
    }

    private var footerButtons: some View {
        HStack(spacing: 8) {
            Button { model.openInbox() } label: { Label("Inbox", systemImage: "folder") }
            OpenSettingsButton { Label("Settings", systemImage: "gearshape") }
            Spacer()
            // MacMod's handles updates and quitting.
            if !AppDefaults.embedded {
                Button("Update") { Task { await model.updateNow() } }
                    .disabled(model.isUpdating)
                    .help("Installs the newest version. Settings, phones and photos are kept.")
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .glassButton()
        .controlSize(.small)
    }
}

/// Opens the Settings window and brings it to the front (a menu bar app has no Dock icon).
struct OpenSettingsButton<Content: View>: View {
    /// Set by the MacMod's plug-in: opens MacMod's Settings instead of the app's own.
    static var openOverride: (() -> Void)? {
        get { OpenSettingsHook.action }
        set { OpenSettingsHook.action = newValue }
    }

    @ViewBuilder var content: Content

    var body: some View {
        if let action = OpenSettingsHook.action {
            Button { action() } label: { content }
        } else if #available(macOS 14.0, *) {
            Modern(content: content)
        } else {
            Button {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { content }
        }
    }

    @available(macOS 14.0, *)
    private struct Modern: View {
        @Environment(\.openSettings) private var openSettings
        let content: Content
        var body: some View {
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: { content }
        }
    }
}

/// Opens Settings from outside SwiftUI, for the phone icon's menu.
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func open(_ model: AppModel) {
        if let action = OpenSettingsHook.action { return action() }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().environmentObject(model)))
            w.title = "DroidDrop Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Storage for OpenSettingsButton.openOverride (generic types can't have stored statics).
enum OpenSettingsHook {
    static var action: (() -> Void)?
}
