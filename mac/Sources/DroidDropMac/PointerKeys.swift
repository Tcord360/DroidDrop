import AppKit
import SwiftUI

/// The keys that give the pointer back to the Mac while the phone or DeX has it. ⌘⎋ unless someone chooses others.
/// ⌃⌘ or ⌃⌥ together always works too, so nobody gets stuck.
struct PointerKeys: Codable, Equatable {
    var code: UInt16
    var flags: UInt
    /// What's on the key.
    var name: String

    static let standard = PointerKeys(code: 53, flags: NSEvent.ModifierFlags.command.rawValue, name: "⎋")
    static let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let setting = "pointerKeys"

    static var current: PointerKeys {
        get { AppDefaults.store.data(forKey: setting).flatMap { try? JSONDecoder().decode(PointerKeys.self, from: $0) } ?? standard }
        set { AppDefaults.store.set(try? JSONEncoder().encode(newValue), forKey: setting) }
    }

    init(code: UInt16, flags: UInt, name: String) {
        self.code = code
        self.flags = flags
        self.name = name
    }

    /// Nil when it can't be these keys: without ⌘, ⌃ or ⌥ it's something people type.
    init?(_ e: NSEvent) {
        let flags = e.modifierFlags.intersection(Self.modifiers)
        guard e.type == .keyDown, !flags.isDisjoint(with: [.control, .option, .command]) else { return nil }
        let special: [UInt16: String] = [53: "⎋", 36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        let name = special[e.keyCode] ?? e.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !name.isEmpty else { return nil }
        self.init(code: e.keyCode, flags: flags.rawValue, name: name)
    }

    var label: String {
        let f = NSEvent.ModifierFlags(rawValue: flags)
        return (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "") + name
    }

    /// Whether this event asks for the pointer.
    static func match(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection(modifiers)
        switch e.type {
        case .flagsChanged: return isEnough(flags)
        case .keyDown:
            let keys = current
            return e.keyCode == keys.code && flags.rawValue == keys.flags
        default: return false
        }
    }

    /// Whether these are enough without another key.
    static func isEnough(_ flags: NSEvent.ModifierFlags) -> Bool {
        let flags = flags.intersection(modifiers)
        return flags == [.control, .command] || flags == [.control, .option]
    }

    /// Whether the keys are down right now, on the keyboard itself.
    private static var areDown: Bool {
        let now = CGEventSource.flagsState(.combinedSessionState)
        let flags = NSEvent.ModifierFlags(rawValue: UInt(now.rawValue)).intersection(modifiers)
        let keys = current
        return isEnough(flags) || flags.rawValue == keys.flags && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keys.code))
    }

    /// Looks at the keyboard until the timer is stopped. macOS keeps some keys for itself, like ⌘⎋ for its Game Overlay in
    /// a full screen, and then no event reaches the window.
    @MainActor static func watch(_ found: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: 0.03, repeats: true) { _ in
            MainActor.assumeIsolated { if areDown { found() } }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

struct PointerKeysSettings: View {
    @State private var keys = PointerKeys.current
    @State private var monitor: Any?

    var body: some View {
        Section {
            LabeledContent {
                HStack {
                    if keys != .standard, monitor == nil { Button("Use ⌘⎋") { choose(.standard) } }
                    Button(monitor == nil ? keys.label : "Press the keys…") { monitor == nil ? listen() : stop() }
                }
            } label: {
                Text("Get the Mac's pointer back")
                Text("While your trackpad and keyboard are the phone's or DeX's. Click to choose other keys. ⌃⌘ together always works too.")
            }
        }
        .onDisappear(perform: stop)
    }

    private func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if let new = PointerKeys(e) { choose(new) } else if e.keyCode == 53 { stop() } else { NSSound.beep() }
            return nil
        }
    }

    private func choose(_ new: PointerKeys) {
        PointerKeys.current = new
        keys = new
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
