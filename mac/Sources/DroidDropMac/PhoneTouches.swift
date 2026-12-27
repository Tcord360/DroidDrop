import AppKit
import Network
import QuartzCore

/// Where the fingers are on the phone while its screen is mirrored. The phone's side is dex/TouchServer.kt. Android tells
/// no app about touches meant for others, so like DeX this needs USB debugging: it comes from the helper DeX uses, or
/// over adb.
@MainActor
final class PhoneTouches {
    struct Touch: Equatable {
        enum Kind: String { case down, move, up }
        let kind: Kind
        let finger: Int
        /// Fractions of the picture, from its top left.
        let x, y: Double

        init?(_ m: LinkMessage) {
            guard m.type == "touch", let kind = (m.header["k"] as? String).flatMap(Kind.init), let finger = m.header["i"] as? Int,
                  let x = m.header["x"] as? Double, let y = m.header["y"] as? Double, (0...1).contains(x), (0...1).contains(y) else { return nil }
            self.kind = kind
            self.finger = finger
            self.x = x
            self.y = y
        }
    }

    var onTouch: ((Touch) -> Void)?
    /// Fingers that were down may never be reported up.
    var onLost: (() -> Void)?
    /// Whether it can't be done, because USB debugging isn't there.
    var onUnavailable: ((Bool) -> Void)?

    private let server: LinkServer
    private let dex: DexScreen
    private var task: Task<Void, Never>?
    private var stream: Stream?
    private var id = ""
    private var run = UUID()

    init(server: LinkServer, dex: DexScreen) {
        self.server = server
        self.dex = dex
    }

    nonisolated static let command = "exec:CLASSPATH=$(pm path com.photosync.android | head -n 1 | cut -d: -f2) "
        + "exec app_process / com.photosync.android.dex.TouchServer 2>/dev/null"

    func start(_ phone: LinkedPhone) {
        stop()
        let mine = run
        task = Task { [weak self] in
            var tries = 0
            while !Task.isCancelled {
                guard let self, self.run == mine else { return }
                if self.stream == nil {
                    await self.open(phone, mine)
                    tries += 1
                    if self.run == mine, self.stream == nil, tries > 1 { self.onUnavailable?(true) }
                } else {
                    // The phone takes a silent Mac for a gone one.
                    self.stream?.send(LinkMessage(["t": "here"]))
                }
                try? await Task.sleep(nanoseconds: self.stream == nil ? 3_000_000_000 : 10_000_000_000)
            }
        }
    }

    func stop() {
        run = UUID()
        task?.cancel()
        task = nil
        drop()
    }

    private func drop() {
        if !id.isEmpty { server.stopAwaiting(id) }
        id = ""
        stream?.close()
        stream = nil
        onLost?()
    }

    private func open(_ phone: LinkedPhone, _ mine: UUID) async {
        var device: Adb.Device?
        if !dex.ready.contains(phone.id) {
            guard await Adb.startServer() else { return }
            let all = await Adb.devices()
            device = DexScreen.pick(phone.name, serial: dex.serial(phone.id), from: all)
            guard run == mine, let found = device else { return }
            // With the cable, the helper can start, and then this goes over the phone's own connection.
            if found.usb, dex.wireless {
                _ = try? await Adb.shell(DexScreen.helperCommand, on: found.serial)
                for _ in 0..<15 where run == mine && !dex.ready.contains(phone.id) { try? await Task.sleep(nanoseconds: 200_000_000) }
                guard run == mine else { return }
            }
        }
        if dex.ready.contains(phone.id) {
            let stream = newStream(mine)
            id = UUID().uuidString
            server.expect(stream, id: id, from: phone.id)
            server.send(["t": "touches-open", "id": id], to: phone.id)
        } else if let device {
            guard let c = try? await Adb.open(Self.command, on: device.serial) else { return }
            guard run == mine else { return c.cancel() }
            let stream = newStream(mine)
            stream.opened(send: { _, _ in }, close: { c.cancel() })
            DexScreen.receive(c, stream)
        }
    }

    private func newStream(_ mine: UUID) -> Stream {
        let stream = Stream()
        stream.heard = { [weak self, weak stream] m in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.run == mine, self.stream === stream else { return }
                if let touch = Touch(m) { self.onTouch?(touch) } else if m.type == "touches" { self.onUnavailable?(false) }
            } }
        }
        stream.ended = { [weak self, weak stream] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.run == mine, self.stream === stream else { return }
                self.drop() // and again in a moment
            } }
        }
        self.stream = stream
        return stream
    }

    final class Stream: LinkStream {
        var heard: ((LinkMessage) -> Void)?
        var ended: (() -> Void)?
        private let lock = NSLock()
        private var way: ((LinkMessage, (() -> Void)?) -> Void)?
        private var hangUp: (() -> Void)?
        private var isClosed = false

        func opened(send: @escaping (LinkMessage, (() -> Void)?) -> Void, close: @escaping () -> Void) {
            lock.lock()
            way = send
            hangUp = close
            let late = isClosed
            lock.unlock()
            if late { close() }
        }
        func received(_ m: LinkMessage) { heard?(m) }
        func closed() { ended?() }
        func send(_ m: LinkMessage) {
            lock.lock()
            let way = self.way
            lock.unlock()
            way?(m, nil)
        }
        func close() {
            lock.lock()
            isClosed = true
            let hangUp = self.hangUp
            lock.unlock()
            hangUp?()
        }
    }
}

/// A circle under each finger, and a ring that spreads where one comes down. It covers the mirrored picture.
final class TouchCircles: CALayer {
    private var dots: [Int: CALayer] = [:]
    /// For the tests: how many fingers came down.
    private(set) var taps = 0

    private var across: CGFloat { max(36, min(bounds.width, bounds.height) * 0.09) }

    func show(_ t: PhoneTouches.Touch) {
        // The layer counts from the bottom.
        let at = CGPoint(x: t.x * bounds.width, y: (1 - t.y) * bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        switch t.kind {
        case .down:
            remove(t.finger)
            taps += 1
            let dot = circle(across, fill: 0.35)
            dot.position = at
            addSublayer(dot)
            dots[t.finger] = dot
            ring(at)
        case .move: dots[t.finger]?.position = at
        case .up:
            dots[t.finger]?.position = at
            remove(t.finger)
        }
    }

    func lift() { for finger in Array(dots.keys) { remove(finger) } }

    private func circle(_ size: CGFloat, fill: CGFloat) -> CALayer {
        let c = CALayer()
        c.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        c.cornerRadius = size / 2
        c.backgroundColor = NSColor.white.withAlphaComponent(fill).cgColor
        c.borderColor = NSColor.white.cgColor
        c.borderWidth = max(2, size * 0.06)
        // Seen on white too.
        c.shadowColor = NSColor.black.cgColor
        c.shadowOpacity = 0.6
        c.shadowRadius = 4
        c.shadowOffset = .zero
        return c
    }

    /// Fades out slowly enough that a quick tap is seen.
    private func remove(_ finger: Int) {
        guard let dot = dots.removeValue(forKey: finger) else { return }
        fade(dot, 0.45, grow: 1)
    }

    private func ring(_ at: CGPoint) {
        let ring = circle(across, fill: 0)
        ring.position = at
        addSublayer(ring)
        fade(ring, 0.5, grow: 2.2)
    }

    private func fade(_ layer: CALayer, _ seconds: Double, grow: CGFloat) {
        let out = CABasicAnimation(keyPath: "opacity")
        out.fromValue = 1
        out.toValue = 0
        let size = CABasicAnimation(keyPath: "transform.scale")
        size.fromValue = 1
        size.toValue = grow
        let both = CAAnimationGroup()
        both.animations = [out, size]
        both.duration = seconds
        both.timingFunction = CAMediaTimingFunction(name: grow == 1 ? .easeIn : .easeOut)
        layer.opacity = 0
        layer.add(both, forKey: "gone")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { layer.removeFromSuperlayer() }
    }
}
