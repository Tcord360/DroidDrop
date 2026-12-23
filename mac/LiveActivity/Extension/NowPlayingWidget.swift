import ActivityKit
import AppIntents
import AppKit
import SwiftUI
import WidgetKit

@main
struct NowPlayingWidgets: WidgetBundle {
    var body: some Widget { NowPlayingWidget() }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowPlaying.self) { context in
            Whole(state: context.state).padding(14)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Art(state: state, side: 48) }
                DynamicIslandExpandedRegion(.center) { Names(state: state) }
                DynamicIslandExpandedRegion(.trailing) { Moving(state: state) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) { Progress(state: state); Buttons(state: state) }
                }
            } compactLeading: {
                Art(state: state, side: 18)
            } compactTrailing: {
                Compact(state: state)
            } minimal: {
                Art(state: state, side: 18)
            }
        }
    }
}

private struct Compact: View {
    @Environment(\.isDynamicIslandLimitedInWidth) private var isNarrow
    let state: NowPlaying.ContentState

    var body: some View {
        if isNarrow { Moving(state: state) } else {
            Text(state.title).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: 120)
                .opacity(state.playing ? 1 : 0.6)
                .accessibilityLabel("\(state.playing ? "Playing" : "Paused") on your phone: \(state.title)")
        }
    }
}

private struct Whole: View {
    let state: NowPlaying.ContentState

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Art(state: state, side: 48)
                Names(state: state)
                Spacer(minLength: 0)
                Moving(state: state)
            }
            Progress(state: state)
            Buttons(state: state)
        }
    }
}

private struct Names: View {
    let state: NowPlaying.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.title).font(.headline).lineLimit(1)
            Text(state.artist.isEmpty ? state.app : state.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Moving: View {
    let state: NowPlaying.ContentState

    var body: some View {
        Image(systemName: state.playing ? "waveform" : "pause.fill").foregroundStyle(.secondary)
            .accessibilityLabel(state.playing ? "Playing" : "Paused")
    }
}

private struct Art: View {
    let state: NowPlaying.ContentState
    let side: CGFloat

    var body: some View {
        Group {
            if let image = state.picture.flatMap(NSImage.init(data:)) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note").font(.system(size: side * 0.6, weight: .medium))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct Progress: View {
    let state: NowPlaying.ContentState

    var body: some View {
        if state.playing, let span = state.span {
            ProgressView(timerInterval: span, countsDown: false).progressViewStyle(.linear).font(.caption2.monospacedDigit())
        } else if let duration = state.duration, duration > 0 {
            ProgressView(value: min(max(0, state.position), duration), total: duration).progressViewStyle(.linear)
        }
    }
}

private struct Buttons: View {
    let state: NowPlaying.ContentState

    var body: some View {
        HStack(spacing: 28) {
            button("backward.fill", "Previous", "previous")
            button(state.playing ? "pause.fill" : "play.fill", state.playing ? "Pause" : "Play", state.playing ? "pause" : "play").font(.title2)
            button("forward.fill", "Next", "next")
        }
        .buttonStyle(.plain)
    }

    private func button(_ symbol: String, _ name: String, _ command: String) -> some View {
        Button(intent: MediaButtonIntent(command)) { Image(systemName: symbol).frame(width: 30, height: 26).contentShape(Rectangle()) }
            .disabled(!state.can.contains(command))
            .opacity(state.can.contains(command) ? 1 : 0.35)
            .accessibilityLabel(name)
    }
}
