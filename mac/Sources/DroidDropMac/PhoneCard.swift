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

    var body: some View {
        VStack(spacing: 10) {
            if let name { header(name) }
            if !actions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(actions) { action in
                        CardButton(action: action, size: Self.size) { choose(action.run) }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minWidth: 260, maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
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
    @State private var hovered = false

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
        .onHover { hovered = $0 }
        .help(action.title)
        .accessibilityLabel(action.title)
    }
}

/// Buttons in a menu have to work on the first click, though its window isn't the active one.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
