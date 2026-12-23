import AppKit
import CoreMedia
import ScreenCaptureKit
import SwiftUI
import VideoToolbox

/// This Mac's screen on the phone, as video over a connection of its own.
/// The phone's side is control/MacScreen.kt.
@MainActor
final class MacScreen: ObservableObject {
    private weak var server: LinkServer?
    private let control: MacControl
    private var phoneID: String?
    private var sender: ScreenSender?
    private var id = ""
    private var display: CGDirectDisplayID = 0
    private var panel: NSPanel?
    private var watch: Timer?
    /// What the phone knows about the pointer.
    private var toldPlace: CGPoint?
    private var toldShape: Data?
    private var looks = 0
    /// A display of the phone's own, and which phone has it.
    private let extra = ExtraDisplay()
    private var extraPhone: String?

    init(server: LinkServer?, control: MacControl) {
        self.server = server
        self.control = control
    }

    func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        switch m.type {
        case "mac-screen-start": start(phone, m.header)
        case "mac-screen-stop":
            if phoneID == phone.id { stop() }
            guard extraPhone == phone.id else { return }
            // Only out of sight, or really done with it.
            if m.header["keep"] as? Bool ?? false { extra.endSoon() } else { endExtra() }
        case "mac-screen-next":
            guard phoneID == phone.id, extraPhone == nil, let sender else { return }
            let all = ExtraDisplay.active()
            guard all.count > 1 else { return }
            let i = all.firstIndex(of: display) ?? 0
            display = all[(i + 1) % all.count]
            control.shownDisplay = display
            toldPlace = nil
            toldShape = nil
            sender.show(display)
        default: break
        }
    }

    func onlineChanged(_ ids: Set<String>) {
        if let phoneID, !ids.contains(phoneID) { stop() }
        if let extraPhone, !ids.contains(extraPhone) { extra.endSoon() }
    }

    private func start(_ linked: LinkedPhone, _ wishes: [String: Any]) {
        let phone = linked.id
        stop()
        guard control.isOn else { return answer(phone, ["on": false]) }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess() // macOS's own question, and puts the app on the list
            answer(phone, ["on": true, "allowed": false])
            return showSteps()
        }
        panel?.close()
        panel = nil
        phoneID = phone
        id = UUID().uuidString
        guard wishes["extra"] as? Bool ?? false else {
            endExtra()
            return show(phone, wishes)
        }
        func number(_ key: String) -> Double { (wishes[key] as? NSNumber)?.doubleValue ?? 0 }
        guard let size = ExtraDisplay.Size(width: number("w"), height: number("h"), tall: number("tall")) else {
            phoneID = nil
            return answer(phone, ["on": true, "allowed": true, "extra": true, "failed": true])
        }
        extraPhone = phone
        let mine = id
        extra.show(size, name: linked.name, asks: { [weak self] in
            guard let self, self.id == mine, self.phoneID == phone else { return }
            self.answer(phone, ["on": true, "allowed": true, "extra": true, "waiting": true])
        }, then: { [weak self] made in
            guard let self, self.id == mine, self.phoneID == phone else { return }
            switch made {
            case .ready(let display): self.showExtra(display, size, phone, wishes)
            case .failed:
                self.phoneID = nil
                self.extraPhone = nil
                self.answer(phone, ["on": true, "allowed": true, "extra": true, "failed": true])
            }
        })
    }

    /// The Mac's own pointer goes there too, so it's part of this picture.
    private func showExtra(_ id: CGDirectDisplayID, _ size: ExtraDisplay.Size, _ phone: String, _ wishes: [String: Any]) {
        display = id
        control.shownDisplay = id
        let sender = ScreenSender(display: id, confirms: wishes["seen"] as? Bool ?? false, showsPointer: true, size: size.pixels)
        self.sender = sender
        server?.expect(sender, id: self.id, from: phone)
        answer(phone, ["on": true, "allowed": true, "id": self.id, "displays": 1, "extra": true, "wide": Int(size.points.width)])
    }

    private func endExtra() {
        extraPhone = nil
        extra.end()
    }

    private func show(_ phone: String, _ wishes: [String: Any]) {
        let all = ExtraDisplay.active()
        // The one with the pointer: that's where the person was.
        let mouse = CGEvent(source: nil)?.location ?? .zero
        display = all.first { CGDisplayBounds($0).contains(mouse) } ?? CGMainDisplayID()
        control.shownDisplay = display
        // Phones from before this don't confirm pictures or draw the pointer themselves.
        let drawsPointer = wishes["pointer"] as? Bool ?? false
        let sender = ScreenSender(display: display, confirms: wishes["seen"] as? Bool ?? false, showsPointer: !drawsPointer)
        self.sender = sender
        var m: [String: Any] = ["on": true, "allowed": true, "id": id, "displays": all.count]
        if drawsPointer {
            let place = fractions(mouse) ?? CGPoint(x: 0.5, y: 0.5)
            m["x"] = place.x
            m["y"] = place.y
            sender.onOpen = { [weak self, weak sender] in
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self, let sender, self.sender === sender { self.watchPointer() } } }
            }
        }
        server?.expect(sender, id: id, from: phone)
        answer(phone, m)
    }

    // MARK: The pointer, which the phone draws itself so it follows the finger at once

    private func watchPointer() {
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 1 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookAtPointer() }
        }
    }

    private func lookAtPointer() {
        guard let sender, let p = CGEvent(source: nil)?.location else { return }
        if control.isFromPhone(p) {
            toldPlace = nil
        } else if p != toldPlace, let f = fractions(p) {
            toldPlace = p
            sender.tell(LinkMessage(["t": "pointer", "x": f.x, "y": f.y]))
        }
        looks += 1
        guard looks % 2 == 0, let c = NSCursor.currentSystem, let png = Self.picture(of: c), png != toldShape else { return }
        toldShape = png
        sender.tell(LinkMessage(["t": "pointer", "w": c.image.size.width, "h": c.image.size.height, "tipX": c.hotSpot.x, "tipY": c.hotSpot.y,
                                 "of": CGDisplayBounds(display).width], payload: png))
    }

    /// Where on the shown display, the way the phone says it too (`to` in MacControl).
    private func fractions(_ p: CGPoint) -> CGPoint? {
        let d = CGDisplayBounds(display)
        guard d.contains(p), d.width > 1, d.height > 1 else { return nil }
        return CGPoint(x: min((p.x - d.minX) / (d.width - 1), 1), y: min((p.y - d.minY) / (d.height - 1), 1))
    }

    private static func picture(of cursor: NSCursor) -> Data? {
        let size = cursor.image.size
        guard size.width >= 1, size.height >= 1, size.width <= 256, size.height <= 256,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        cursor.image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }

    private func answer(_ phone: String, _ m: [String: Any]) {
        server?.send(m.merging(["t": "mac-screen"]) { a, _ in a }, to: phone)
    }

    private func stop() {
        guard phoneID != nil else { return }
        phoneID = nil
        watch?.invalidate()
        watch = nil
        toldPlace = nil
        toldShape = nil
        server?.stopAwaiting(id)
        sender?.stop()
        sender = nil
        control.shownDisplay = nil
    }

    private func showSteps() {
        if let panel, panel.isVisible { return panel.orderFrontRegardless() }
        let host = NSHostingController(rootView: ScreenSteps())
        let p = NSPanel(contentViewController: host)
        p.styleMask = [.titled, .closable]
        p.title = "Allow the Phone to See This Mac's Screen"
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.setContentSize(host.view.fittingSize)
        p.center()
        p.orderFrontRegardless()
        panel = p
    }
}

private struct ScreenSteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your phone wants to show this Mac's screen").font(.headline)
            Text("In System Settings, open \(MacControl.privacy) › \(MacControl.setting("Screen & System Audio Recording", dutch: "Scherm- en systeemaudio-opname")) and turn on \(MacControl.appName). Then quit \(MacControl.appName), open it again, and try again on the phone.")
            Text("The picture only goes to your paired phone, encrypted.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Open System Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 420)
    }
}

/// Decides how many pictures may be on their way to the phone, and how detailed they are. Whatever the network
/// can't carry yet waits in line there, so every picture in that line is a delay. This keeps the line short.
struct ScreenPace {
    static let most = 14_000_000, least = 1_500_000, start = 8_000_000
    /// One being shown, one on its way, one being made.
    static let limit = 3

    private(set) var rate = ScreenPace.start
    /// Pictures that the phone hasn't confirmed, and when they left.
    private var sent: [Int: TimeInterval] = [:]
    private var next = 0
    private var since: TimeInterval?
    private var delays: [TimeInterval] = []
    private var bytes = 0
    /// What a picture takes at home when nothing is in its way.
    private static let usual = 0.015
    /// For the log.
    private(set) var pictures = 0
    private(set) var total: TimeInterval = 0
    private(set) var slowest: TimeInterval = 0

    mutating func sending(_ size: Int, at now: TimeInterval) -> Int {
        next += 1
        sent[next] = now
        bytes += size
        if since == nil { since = now }
        return next
    }

    /// Forgets what's underway, for a new start.
    mutating func startOver() { sent = [:]; since = nil; delays = []; bytes = 0 }

    /// Returns false for one that doesn't count any more.
    mutating func seen(_ n: Int, at now: TimeInterval) -> Bool {
        guard let left = sent.removeValue(forKey: n) else { return false }
        let delay = now - left
        delays.append(delay)
        pictures += 1
        total += delay
        slowest = max(slowest, delay)
        guard let since, now - since >= 0.5, delays.count >= 5 else { return true }
        let waiting = delays.reduce(0, +) / Double(delays.count) - min(Self.usual, delays.min()!)
        let used = Double(bytes * 8) / (now - since)
        if waiting > 0.03 {
            rate = max(Self.least, rate * 7 / 10)
        } else if waiting < 0.012, used > Double(rate) / 2 {
            rate = min(Self.most, rate * 115 / 100)
        }
        self.since = now
        delays = []
        bytes = 0
        return true
    }
}

/// Captures a display, makes H.264 of it and sends that. Everything happens on its own queue.
final class ScreenSender: NSObject, LinkStream, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dropdroid.screen", qos: .userInteractive)
    private var display: CGDirectDisplayID
    private var send: ((LinkMessage, (() -> Void)?) -> Void)?
    private var hangUp: (() -> Void)?
    private var stream: SCStream?
    private var encoder: VTCompressionSession?
    private var config: Data?
    private var size = CGSize.zero
    private var stopped = false
    /// The phone says when it has a picture. Otherwise the best sign is that the network took it.
    private let confirms: Bool
    private let showsPointer: Bool
    /// For a display made for the phone: as many pixels as the phone has.
    private let fixed: CGSize?
    private var pace = ScreenPace()
    private var rate = 0
    /// Called on the sender's queue once the phone is connected.
    var onOpen: (() -> Void)?
    /// Pictures that haven't got there yet. With too many, new ones are skipped before they're encoded.
    private var underway = 0
    private var needsKey = true
    private var skipped: CVPixelBuffer?
    /// The newest picture, and how often it may still be sent again. In a hurry it's made with little detail,
    /// and when nothing moves after it, macOS gives no other.
    private var last: CVPixelBuffer?
    private var touchUps = 0
    /// Counts displays shown, so an answer about an earlier one is ignored.
    private var round = 0

    init(display: CGDirectDisplayID, confirms: Bool, showsPointer: Bool, size: CGSize? = nil) {
        self.display = display
        self.confirms = confirms
        self.showsPointer = showsPointer
        fixed = size
    }

    func opened(send: @escaping (LinkMessage, (() -> Void)?) -> Void, close: @escaping () -> Void) {
        queue.async {
            self.send = send
            self.hangUp = close
            if self.stopped { close() } else { self.capture(); self.onOpen?() }
        }
    }

    func received(_ message: LinkMessage) {
        guard confirms, message.type == "seen", let n = (message.header["n"] as? NSNumber)?.intValue else { return }
        queue.async {
            guard self.pace.seen(n, at: ProcessInfo.processInfo.systemUptime) else { return }
            self.adjust()
            self.taken(self.round)
        }
    }

    /// Something else for the phone, in between the pictures.
    func tell(_ message: LinkMessage) { queue.async { self.send?(message, nil) } }
    func closed() { queue.async { self.end() } }
    func stop() { queue.async { self.end() } }

    func show(_ display: CGDirectDisplayID) {
        queue.async {
            self.display = display
            if self.send != nil, !self.stopped { self.capture() }
        }
    }

    private func end() {
        guard !stopped else { return }
        stopped = true
        if pace.pictures > 0 {
            NSLog("Screen on the phone: %d pictures, %.0f ms on their way on average, %.0f ms at most, %d kbit/s at the end",
                  pace.pictures, pace.total / Double(pace.pictures) * 1000, pace.slowest * 1000, rate / 1000)
        }
        halt()
        hangUp?()
        send = nil
    }

    private func halt() {
        round += 1
        let old = stream
        stream = nil
        old?.stopCapture { _ in }
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        config = nil
        skipped = nil
        last = nil
        needsKey = true
        underway = 0
        pace.startOver()
    }

    private func adjust() {
        guard let encoder, pace.rate != rate else { return }
        rate = pace.rate
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate, value: rate as CFNumber)
    }

    private func capture() {
        halt()
        look(tries: 20)
    }

    private func look(tries: Int) {
        let mine = round
        let wanted = display
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let self else { return }
            self.queue.async {
                guard mine == self.round, !self.stopped else { return }
                if let d = content?.displays.first(where: { $0.displayID == wanted }) { return self.begin(d) }
                // ScreenCaptureKit may not know a new display yet. Another one would be the wrong picture.
                if self.fixed != nil {
                    guard tries > 1 else { return self.end() }
                    return self.queue.asyncAfter(deadline: .now() + 0.25) { if mine == self.round, !self.stopped { self.look(tries: tries - 1) } }
                }
                guard let d = content?.displays.first else { return self.end() }
                self.begin(d)
            }
        }
    }

    private func begin(_ d: SCDisplay) {
        let mode = CGDisplayCopyDisplayMode(d.displayID)
        let w = CGFloat(mode?.pixelWidth ?? d.width), h = CGFloat(mode?.pixelHeight ?? d.height)
        // Enough to read small text when zoomed in, and what every phone can decode.
        let scale = min(1, 2560 / max(w, h))
        let width = Int(fixed?.width ?? (w * scale / 2).rounded(.down) * 2), height = Int(fixed?.height ?? (h * scale / 2).rounded(.down) * 2)
        size = CGSize(width: width, height: height)

        let c = SCStreamConfiguration()
        c.width = width
        c.height = height
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.showsCursor = showsPointer
        c.queueDepth = 5
        guard makeEncoder(width, height) else { return end() }
        let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: c, delegate: self)
        do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) } catch { return end() }
        stream = s
        s.startCapture { [weak self] error in if error != nil { self?.queue.async { self?.end() } } }
    }

    private func makeEncoder(_ width: Int, _ height: Int) -> Bool {
        var session: VTCompressionSession?
        func make(_ spec: CFDictionary?) -> Bool {
            VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
                                       encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                       outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr
        }
        guard make([kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary) || make(nil), let session else { return false }
        rate = confirms ? pace.rate : ScreenPace.most
        for (key, value) in [
            (kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
            (kVTCompressionPropertyKey_AverageBitRate, rate), (kVTCompressionPropertyKey_ExpectedFrameRate, 60),
            // Nothing gets lost on the way, so only the first picture has to stand on its own. Those are big, and hold up the rest.
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000), (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 86_400),
        ] as [(CFString, Any)] { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        encoder = session
        return true
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if stream === self.stream { self.end() } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, stream === self.stream, let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        last = picture
        touchUps = 3
        if underway >= ScreenPace.limit { skipped = picture } else { encode(picture) }
    }

    private func encode(_ picture: CVPixelBuffer) {
        guard let encoder else { return }
        skipped = nil
        underway += 1
        let mine = round
        let options = needsKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        needsKey = false
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: picture, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                                     duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [weak self] status, _, sample in
            self?.queue.async {
                guard let self, mine == self.round else { return }
                guard status == noErr, let sample else { return self.taken(mine) }
                self.deliver(sample, mine)
            }
        }
        if status != noErr { taken(mine) }
    }

    /// There's room for another. The last picture has to arrive, also when nothing moves after it.
    private func taken(_ which: Int) {
        guard which == round else { return }
        underway -= 1
        if let skipped { return encode(skipped) }
        guard underway == 0, touchUps > 0, let last else { return }
        queue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, which == self.round, self.underway == 0, self.touchUps > 0, self.last === last else { return }
            self.touchUps -= 1
            self.encode(last)
        }
    }

    private func deliver(_ sample: CMSampleBuffer, _ mine: Int) {
        guard let send, let block = CMSampleBufferGetDataBuffer(sample) else { return taken(mine) }
        var data = Data(count: CMBlockBufferGetDataLength(block))
        let count = data.count
        guard count > 0, data.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!) }) == noErr
        else { return taken(mine) }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first
        let key = !(info?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        if key, let format = CMSampleBufferGetFormatDescription(sample), let now = VideoPacking.config(format), now != config {
            config = now
            send(LinkMessage(["t": "format", "w": Int(size.width), "h": Int(size.height)], payload: now), nil)
        }
        let picture = VideoPacking.withStartCodes(data)
        if confirms {
            let n = pace.sending(picture.count, at: ProcessInfo.processInfo.systemUptime)
            return send(LinkMessage(["t": "frame", "key": key, "n": n], payload: picture), nil)
        }
        send(LinkMessage(["t": "frame", "key": key], payload: picture)) { [weak self] in
            self?.queue.async { self?.taken(mine) }
        }
    }
}
