import SwiftUI

/// Previous, play or pause, next.
struct MediaButtons: View {
    let track: MediaTrack
    let tell: (MediaCommand) -> Void

    var body: some View {
        HStack(spacing: 6) {
            button("backward.fill", "Previous", .previous)
            button(track.playing ? "pause.fill" : "play.fill", track.playing ? "Pause" : "Play", track.playing ? .pause : .play)
            button("forward.fill", "Next", .next)
        }
        .font(.system(size: 11))
    }

    private func button(_ symbol: String, _ name: String, _ command: MediaCommand) -> some View {
        Button { tell(command) } label: {
            Image(systemName: symbol).frame(width: 18, height: 16).contentShape(Rectangle())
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
        if let track = media.track(on: phoneID) {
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

/// In Settings › Phone.
struct MediaSettings: View {
    @ObservedObject var mac: MacMedia
    @ObservedObject var phone: PhoneMedia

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
                Text("In this menu, with its controls.")
            }
            Toggle(isOn: $phone.inSystem) {
                Text("Also in macOS's own media player")
                Text(explanation)
            }
            .disabled(!phone.isOn)
        } header: {
            Text("Media")
        }
    }

    private var explanation: String {
        let place = if #available(macOS 27.3, *) { "In Control Center and as the Now Playing Live Activity in the menu bar" } else { "In Now Playing, in Control Center and the menu bar" }
        return "\(place), with the media keys. While something plays on this Mac itself, that has the place."
    }
}
