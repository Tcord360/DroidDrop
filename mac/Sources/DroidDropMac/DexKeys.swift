import AppKit
import Carbon.HIToolbox

/// What this Mac's keyboard and trackpad do, as the reports of a USB keyboard and mouse, which is what DeX gets.
struct DexHands {
    /// How far the pointer goes for one point on this Mac.
    var scale = 1.0
    private(set) var keys: [Int] = []
    private(set) var modifiers = 0
    private(set) var buttons = 0
    private var rest = CGVector.zero
    private var roll = CGVector.zero

    /// The messages for the phone. Nil when the event isn't something for DeX.
    mutating func message(_ e: NSEvent) -> [[String: Any]]? {
        switch e.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: return move(e.deltaX, e.deltaY)
        case .leftMouseDown: return press(1, true)
        case .leftMouseUp: return press(1, false)
        case .rightMouseDown: return press(2, true)
        case .rightMouseUp: return press(2, false)
        case .otherMouseDown: return press(4, true)
        case .otherMouseUp: return press(4, false)
        case .scrollWheel: return scroll(e.scrollingDeltaX, e.scrollingDeltaY, fine: e.hasPreciseScrollingDeltas)
        case .keyDown: return e.isARepeat ? [] : key(e.keyCode, true) // Android repeats a key by itself
        case .keyUp: return key(e.keyCode, false)
        case .flagsChanged: return e.keyCode == UInt16(kVK_CapsLock) ? capsLock() : hold(e.modifierFlags)
        default: return nil
        }
    }

    mutating func move(_ x: CGFloat, _ y: CGFloat) -> [[String: Any]] {
        rest.dx += x * scale
        rest.dy += y * scale
        let whole = (Int(rest.dx), Int(rest.dy))
        guard whole != (0, 0) else { return [] }
        rest.dx -= CGFloat(whole.0)
        rest.dy -= CGFloat(whole.1)
        return [mouse(x: whole.0, y: whole.1)]
    }

    mutating func press(_ button: Int, _ on: Bool) -> [[String: Any]] {
        if on { buttons |= button } else { buttons &= ~button }
        return [mouse()]
    }

    /// Android knows only the clicks of a wheel, so a trackpad's movement becomes many of those.
    mutating func scroll(_ x: CGFloat, _ y: CGFloat, fine: Bool) -> [[String: Any]] {
        let click: CGFloat = fine ? 30 : 1
        if x * roll.dx < 0 { roll.dx = 0 }
        if y * roll.dy < 0 { roll.dy = 0 }
        roll.dx += x / click
        roll.dy += y / click
        // A slow wheel moves by less than one, and that still has to do something.
        let whole = fine ? (Int(roll.dx), Int(roll.dy)) : (Int(roll.dx.rounded(.awayFromZero)), Int(roll.dy.rounded(.awayFromZero)))
        guard whole != (0, 0) else { return [] }
        if fine { roll.dx -= CGFloat(whole.0); roll.dy -= CGFloat(whole.1) } else { roll = .zero }
        return [mouse(wheel: whole.1, pan: -whole.0)]
    }

    mutating func key(_ code: UInt16, _ on: Bool) -> [[String: Any]] {
        guard let usage = Self.usages[Int(code)] else { return [] }
        keys.removeAll { $0 == usage }
        if on { keys.append(usage) }
        return [keyboard()]
    }

    /// ⌘ is Control there, so ⌘C and ⌘V work as on the Mac; ⌃ is the key with the Windows logo.
    mutating func hold(_ flags: NSEvent.ModifierFlags) -> [[String: Any]] {
        let raw = flags.rawValue
        func side(_ flag: NSEvent.ModifierFlags, _ right: Int32, _ l: Int, _ r: Int) -> Int {
            guard flags.contains(flag) else { return 0 }
            return raw & UInt(right) != 0 ? r : l
        }
        let now = side(.command, NX_DEVICERCMDKEYMASK, 0x01, 0x10) | side(.shift, NX_DEVICERSHIFTKEYMASK, 0x02, 0x20)
            | side(.option, NX_DEVICERALTKEYMASK, 0x04, 0x40) | side(.control, NX_DEVICERCTLKEYMASK, 0x08, 0x80)
        guard now != modifiers else { return [] }
        // macOS doesn't always say that a key came up while ⌘ was down.
        if modifiers & 0x11 != 0, now & 0x11 == 0 { keys = [] }
        modifiers = now
        return [keyboard()]
    }

    private func capsLock() -> [[String: Any]] { [["t": "keys", "m": modifiers, "k": keys + [0x39]], keyboard()] }

    /// Nothing stays pressed when the pointer goes back to the Mac.
    mutating func letGo() -> [[String: Any]] {
        keys = []
        modifiers = 0
        buttons = 0
        rest = .zero
        roll = .zero
        return [keyboard(), mouse()]
    }

    private func mouse(x: Int = 0, y: Int = 0, wheel: Int = 0, pan: Int = 0) -> [String: Any] {
        ["t": "mouse", "b": buttons, "x": x, "y": y, "w": wheel, "h": pan]
    }
    private func keyboard() -> [String: Any] { ["t": "keys", "m": modifiers, "k": keys] }

    /// From where a key is on this Mac's keyboard to its number in the USB standard (HID Usage Tables, page 7).
    static let usages: [Int: Int] = {
        var all: [Int: Int] = [
            kVK_Return: 0x28, kVK_Escape: 0x29, kVK_Delete: 0x2A, kVK_Tab: 0x2B, kVK_Space: 0x2C, kVK_ANSI_Minus: 0x2D, kVK_ANSI_Equal: 0x2E,
            kVK_ANSI_LeftBracket: 0x2F, kVK_ANSI_RightBracket: 0x30, kVK_ANSI_Backslash: 0x31, kVK_ANSI_Semicolon: 0x33, kVK_ANSI_Quote: 0x34,
            kVK_ANSI_Grave: 0x35, kVK_ANSI_Comma: 0x36, kVK_ANSI_Period: 0x37, kVK_ANSI_Slash: 0x38, kVK_ISO_Section: 0x64,
            kVK_Home: 0x4A, kVK_PageUp: 0x4B, kVK_ForwardDelete: 0x4C, kVK_End: 0x4D, kVK_PageDown: 0x4E,
            kVK_RightArrow: 0x4F, kVK_LeftArrow: 0x50, kVK_DownArrow: 0x51, kVK_UpArrow: 0x52,
            kVK_ANSI_KeypadDivide: 0x54, kVK_ANSI_KeypadMultiply: 0x55, kVK_ANSI_KeypadMinus: 0x56, kVK_ANSI_KeypadPlus: 0x57,
            kVK_ANSI_KeypadEnter: 0x58, kVK_ANSI_KeypadDecimal: 0x63,
        ]
        let letters = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J,
                       kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T,
                       kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0]
        let pad = [kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7,
                   kVK_ANSI_Keypad8, kVK_ANSI_Keypad9, kVK_ANSI_Keypad0]
        let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (first, group) in [(0x04, letters), (0x1E, digits), (0x59, pad), (0x3A, functions)] {
            for (i, code) in group.enumerated() { all[code] = first + i }
        }
        return all
    }()
}
