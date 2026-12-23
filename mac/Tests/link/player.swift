// Stands in for a music app on the Mac: says it plays a song, and does what macOS passes on to it.
//   Player <log file>
import AppKit
import MediaPlayer

let log = CommandLine.arguments[1]
func say(_ s: String) {
    let f = FileHandle(forWritingAtPath: log)!
    f.seekToEndOfFile(); f.write(Data((s + "\n").utf8)); f.closeFile()
}

final class Player {
    var song = 1, playing = true, position = 30.0, at = Date()
    let art: NSImage = {
        let i = NSImage(size: NSSize(width: 900, height: 900))
        i.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 900, height: 900).fill(); i.unlockFocus()
        return i
    }()

    func now() -> Double { playing ? position + Date().timeIntervalSince(at) : position }

    func show() {
        position = now(); at = Date()
        let art = art
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Song \(song)", MPMediaItemPropertyArtist: "Test Band", MPMediaItemPropertyAlbumTitle: "Album",
            MPMediaItemPropertyPlaybackDuration: 200.0, MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPMediaItemPropertyArtwork: MPMediaItemArtwork(boundsSize: art.size) { _ in art },
        ]
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
    }

    func start() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ name: String, _ change: @escaping (MPRemoteCommandEvent) -> Void) {
            command.addTarget { e in say(name); self.position = self.now(); self.at = Date(); change(e); self.show(); return .success }
        }
        on(c.playCommand, "play") { _ in self.playing = true }
        on(c.pauseCommand, "pause") { _ in self.playing = false }
        on(c.togglePlayPauseCommand, "toggle") { _ in self.playing.toggle() }
        on(c.nextTrackCommand, "next") { _ in self.song += 1; self.position = 0 }
        on(c.previousTrackCommand, "previous") { _ in self.song -= 1; self.position = 0 }
        on(c.changePlaybackPositionCommand, "seek") { self.position = ($0 as! MPChangePlaybackPositionCommandEvent).positionTime }
        show()
        say("ready")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let player = Player()
DispatchQueue.main.async { player.start() }
app.run()
