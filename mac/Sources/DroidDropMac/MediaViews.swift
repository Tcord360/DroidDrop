import SwiftUI

/// Previous, play or pause, next.
struct MediaButtons: View {
    let track: MediaTrack
    var large = false
    let tell: (MediaCommand) -> Void

    var body: some View {
        HStack(spacing: large ? 22 : 6) {
            button("backward.fill", "Previous", .previous)
            button(track.playing ? "pause.fill" : "play.fill", track.playing ? "Pause" : "Play", track.playing ? .pause : .play)
                .font(large ? .system(size: 24) : nil)
            button("forward.fill", "Next", .next)
        }
        .font(large ? .system(size: 16) : .system(size: 11))
    }

    private func button(_ symbol: String, _ name: String, _ command: MediaCommand) -> some View {
        Button { tell(command) } label: {
            Image(systemName: symbol).frame(width: large ? 30 : 18, height: large ? 28 : 16).contentShape(Rectangle())
        }
        .disabled(!track.can.contains(command))
        .help(name)
        .accessibilityLabel(name)
    }
}

struct MediaArt: View {
    let track: MediaTrack
    let side: CGFloat

    var body: some View {
        Group {
            if let image = track.picture.flatMap(NSImage.init(data:)) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(Color.accentColor.opacity(0.16))
                    Image(systemName: "music.note").font(.system(size: side * 0.45, weight: .medium)).foregroundStyle(Color.accentColor)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.2, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Under the phone in the menu.
struct MediaRow: View {
    @ObservedObject var media: PhoneMedia
    let phoneID: String

    var body: some View {
        if let track = media.tracks[phoneID] {
            HStack(spacing: 10) {
                MediaArt(track: track, side: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(track.artist.isEmpty ? track.app : track.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                MediaButtons(track: track) { media.tell($0, on: phoneID) }.glassButton().controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.bottom, 9)
        }
    }
}

/// What a click on the menu bar item shows.
struct MediaPanel: View {
    @ObservedObject var activity: MediaActivity
    @State private var dragging: Double?

    var body: some View {
        if let track = activity.track {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    MediaArt(track: track, side: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.headline).lineLimit(2)
                        if !track.artist.isEmpty { Text(track.artist).foregroundStyle(.secondary).lineLimit(1) }
                        Text(track.app.isEmpty ? "On your phone" : "\(track.app) on your phone").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                if let duration = track.duration {
                    TimelineView(.periodic(from: .now, by: 1)) { time in
                        let now = dragging ?? track.position(at: time.date)
                        VStack(spacing: 2) {
                            Slider(value: Binding(get: { now }, set: { dragging = $0 }), in: 0...duration) { editing in
                                if !editing, let to = dragging { activity.onCommand?(.seek, to); dragging = nil }
                            }
                            .controlSize(.small)
                            .disabled(!track.can.contains(.seek))
                            .accessibilityLabel("Position")
                            HStack { Text(Self.time(now)); Spacer(); Text(Self.time(duration)) }
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                MediaButtons(track: track, large: true) { activity.onCommand?($0, nil) }.buttonStyle(.plain)
            }
            .padding(16)
            .frame(width: 290)
        }
    }

    static func time(_ seconds: Double) -> String {
        let s = Int(max(0, min(seconds, 1e6)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// In Settings › Phone.
struct MediaSettings: View {
    @ObservedObject var mac: MacMedia
    @ObservedObject var phone: PhoneMedia
    @ObservedObject var activity: MediaActivity

    var body: some View {
        Section {
            Toggle(isOn: $mac.isOn) {
                Text("Show what plays on this Mac on the phone")
                Text("Music and videos from any app or website, with controls in the phone's own media player and widgets.")
            }
            if mac.isBroken && mac.isOn {
                Label("macOS doesn't say what's playing. An update of DroidDrop may be needed.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Toggle(isOn: $phone.isOn) {
                Text("Show what plays on the phone here")
                Text("In this menu and in Control Center. The media keys control it when nothing plays on this Mac.")
            }
            Toggle(isOn: $phone.inMenuBar) {
                Text(MediaActivity.hasLiveActivities ? "Show it as a Live Activity in the menu bar" : "Show it in the menu bar")
                Text(explanation)
            }
            .disabled(!phone.isOn)
        } header: {
            Text("Media")
        }
    }

    private var explanation: String {
        guard MediaActivity.hasLiveActivities else {
            return "With the picture and the title; click it for the controls. From macOS 27.3 on it's a Live Activity."
        }
        if let problem = activity.problem {
            return "It's an ordinary menu bar item now, because macOS didn't show the Live Activity (\(problem))."
        }
        return "It leaves when nothing has played for 10 minutes."
    }
}
