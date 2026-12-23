import SwiftUI

/// Android asks every time whether the screen may be shown, unless someone allowed it once with adb. That setting
/// (the app op PROJECT_MEDIA) stays after a restart and after USB debugging is turned off.
enum ScreenPermission {
    enum State: Equatable {
        case noTool, noPhone, notAllowed, several
        /// The phone is there, and it asks (or not).
        case ready(serial: String, asks: Bool)
        case failed(String)
    }

    private static let app = "com.photosync.android"

    /// Looks at the phone on the cable. [serial] is the right one, when that's known.
    static func look(for serial: String?) async -> State {
        guard await Adb.startServer() else { return .noTool }
        switch pick(await Adb.devices(), serial) {
        case .failure(let state): return state
        case .success(let phone): return await state(of: phone.serial)
        }
    }

    enum Choice: Equatable { case success(Adb.Device), failure(State) }

    static func pick(_ devices: [Adb.Device], _ serial: String?) -> Choice {
        let known = devices.filter { $0.serial == serial }
        let all = known.isEmpty ? devices.filter { $0.usb || $0.isReady } : known
        guard let phone = all.first else { return .failure(.noPhone) }
        guard all.count == 1 else { return .failure(.several) }
        return phone.isReady ? .success(phone) : .failure(.notAllowed)
    }

    /// Changes it, and reads back what the phone made of it.
    static func set(asks: Bool, on serial: String) async -> State {
        do {
            let said = try await Adb.shell("appops set \(app) PROJECT_MEDIA \(asks ? "default" : "allow")", on: serial)
            let now = await state(of: serial)
            if case .ready(_, let still) = now, still != asks {
                let why = said.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failed(why.isEmpty ? "The phone didn't accept it." : why)
            }
            return now
        } catch { return .failed(error.localizedDescription) }
    }

    private static func state(of serial: String) async -> State {
        do { return .ready(serial: serial, asks: !allows(try await Adb.shell("appops get \(app) PROJECT_MEDIA", on: serial))) }
        catch { return .failed(error.localizedDescription) }
    }

    /// The answer is like "PROJECT_MEDIA: allow; time=+1h2m ago", or "No operations." when it was never changed.
    static func allows(_ answer: String) -> Bool {
        answer.range(of: #"PROJECT_MEDIA: allow\b"#, options: .regularExpression) != nil
    }
}

/// Helps the person turn Android's question off, and on again.
struct ScreenPermissionView: View {
    let phone: LinkedPhone
    let serial: String?
    @Environment(\.dismiss) private var dismiss
    @State private var state: ScreenPermission.State?
    @State private var busy = false

    init(phone: LinkedPhone, serial: String?, state: ScreenPermission.State? = nil) {
        self.phone = phone
        self.serial = serial
        _state = State(initialValue: state)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Show the screen without asking").font(.headline)
            Text("Android asks on \(phone.name) every time this Mac wants to show its screen. You can turn that off once, with a cable.")
            VStack(alignment: .leading, spacing: 6) {
                Text("1. On the phone, open Settings › About phone › Software information and tap **Build number** seven times.")
                Text("2. Turn on **USB debugging** in Settings › Developer options. On a Samsung, Auto Blocker has to be off for that.")
                Text("3. Connect the phone to this Mac with a cable, unlock it, and tap **Allow**.")
            }
            status
            Text("After this, a Mac that's connected to DroidDrop on the phone can show its screen without a question there. The phone still shows that its screen is being shared. You can turn USB debugging off again afterwards. Keep **Control from your Mac** on in DroidDrop on the phone, or it still asks you to tap a notification.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if case .ready(let serial, let asks) = state {
                    Button(asks ? "Stop Asking" : "Ask Every Time") {
                        busy = true
                        Task { state = await ScreenPermission.set(asks: !asks, on: serial); busy = false }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .frame(width: 440)
        .task {
            // Until the phone is ready; a problem while changing it stays to be read.
            while !Task.isCancelled {
                switch state {
                case .ready, .failed: return
                default: state = await ScreenPermission.look(for: serial)
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch state {
        case nil: Label("Looking for the phone…", systemImage: "cable.connector")
        case .noTool:
            VStack(alignment: .leading, spacing: 4) {
                Label("This needs adb, a free tool from Google. It comes with Android Studio.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Link("Get it from Google…", destination: URL(string: "https://developer.android.com/tools/releases/platform-tools")!)
                Text("Put its platform-tools folder in ~/Library/Android/sdk.").font(.callout).foregroundStyle(.secondary)
            }
        case .noPhone: Label("Waiting for a phone with USB debugging on…", systemImage: "cable.connector")
        case .notAllowed: Label("Unlock the phone and allow this Mac there.", systemImage: "lock.open")
        case .several: Label("More than one phone is connected. Leave only this one connected.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .ready(_, true): Label("The phone is connected, and it asks every time.", systemImage: "checkmark.circle")
        case .ready(_, false): Label("The phone doesn't ask anymore.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let why): Label("That didn't work: \(why)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }
}
