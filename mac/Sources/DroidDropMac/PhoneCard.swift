import AppKit
import SwiftUI

/// The top of the phone icon's menu: the phone's name, signal and battery, and round buttons under them.
struct PhoneCard: View {
    struct Action: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let enabled: Bool
        /// Drawn filled, for something that's going on, like ringing.
        let active: Bool
        let run: () -> Void
    }

    let name: String?
    let status: String?
    let battery: PhoneBattery?
    let signal: PhoneSignal?
    let actions: [Action]
    let choose: (_ run: @escaping () -> Void) -> Void

    private static let size: CGFloat = 32
    private static let spacing: CGFloat = 6

    /// The button the pointer has rested on, whose name shows under it.
    @State private var named: String?

    var body: some View {
        VStack(spacing: 10) {
            if let name { header(name) }
            if !actions.isEmpty {
                VStack(spacing: 3) {
                    HStack(spacing: Self.spacing) {
                        ForEach(actions) { action in
                            CardButton(action: action, size: Self.size, press: { choose(action.run) }) { rested in
                                if rested { named = action.id } else if named == action.id { named = nil }
                            }
                        }
                    }
                    caption
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, actions.isEmpty ? 6 : 1)
        .frame(minWidth: 260, maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Its line is always there, so the menu doesn't change height under the pointer.
    private var caption: some View {
        GeometryReader { line in
            if let index = actions.firstIndex(where: { $0.id == named }) {
                let text = actions[index].title.replacingOccurrences(of: "…", with: "")
                let font = NSFont.systemFont(ofSize: 11)
                let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
                let row = CGFloat(actions.count) * (Self.size + Self.spacing) - Self.spacing
                let button = (line.size.width - row) / 2 + CGFloat(index) * (Self.size + Self.spacing) + Self.size / 2
                // Centred under its button, but never past the card's edge.
                let middle = max(width / 2, min(button, line.size.width - width / 2))
                Text(text).font(Font(font)).foregroundStyle(.secondary).fixedSize()
                    .position(x: middle, y: line.size.height / 2)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true) // each button already says it
    }

    private func header(_ name: String) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 10)
            if let signal {
                if let kind = signal.kind {
                    Text(kind).font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                }
                SignalBars(level: signal.level)
            }
            if let battery {
                HStack(spacing: 2) {
                    Text("\(battery.percent)%").font(.system(size: 12)).monospacedDigit()
                    if battery.charging { Image(systemName: "bolt.fill").font(.system(size: 9)) }
                    Image(systemName: Self.symbol(for: battery.percent)).font(.system(size: 13))
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Battery \(battery.percent)%\(battery.charging ? ", charging" : "")")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func symbol(for percent: Int) -> String {
        switch percent {
        case 88...: return "battery.100"
        case 63...: return "battery.75"
        case 38...: return "battery.50"
        case 13...: return "battery.25"
        default: return "battery.0"
        }
    }
}

/// Four bars of the phone's mobile signal.
private struct SignalBars: View {
    let level: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...4, id: \.self) { bar in
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Color.primary.opacity(bar <= level ? 0.7 : 0.2))
                    .frame(width: 2.5, height: CGFloat(2 + bar * 2))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mobile signal \(level) of 4")
    }
}

private struct CardButton: View {
    let action: PhoneCard.Action
    let size: CGFloat
    let press: () -> Void
    /// Whether the pointer has been on the button for a second.
    let rested: (Bool) -> Void
    @State private var hovered = false
    @State private var wait: Timer?

    var body: some View {
        Button(action: press) {
            Image(systemName: action.symbol)
                .font(.system(size: 14))
                .foregroundStyle(action.active ? Color.white : .primary)
                .frame(width: size, height: size)
                .background(Circle().fill(action.active ? Color.accentColor : Color.primary.opacity(hovered && action.enabled ? 0.18 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!action.enabled)
        .opacity(action.enabled ? 1 : 0.35)
        .onHover { inside in
            hovered = inside
            wait?.invalidate()
            guard inside else { return rested(false) }
            let timer = Timer(timeInterval: 1, repeats: false) { _ in rested(true) }
            // An open menu runs the run loop in its own mode.
            RunLoop.main.add(timer, forMode: .common)
            wait = timer
        }
        .onDisappear { wait?.invalidate(); rested(false) }
        .accessibilityLabel(action.title)
    }
}

/// Buttons in a menu have to work on the first click, though its window isn't the active one.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
