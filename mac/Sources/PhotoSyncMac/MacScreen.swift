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

    init(server: LinkServer?, control: MacControl) {
        self.server = server
        self.control = control
    }

    func handle(_ m: LinkMessage, from phone: LinkedPhone) {
        switch m.type {
        case "mac-screen-start": start(phone.id)
        case "mac-screen-stop": if phoneID == phone.id { stop() }
        case "mac-screen-next":
            guard phoneID == phone.id, let sender else { return }
            let all = Self.displays()
            guard all.count > 1 else { return }
            let i = all.firstIndex(of: display) ?? 0
            display = all[(i + 1) % all.count]
            control.shownDisplay = display
            sender.show(display)
        default: break
        }
    }

    func onlineChanged(_ ids: Set<String>) {
        if let phoneID, !ids.contains(phoneID) { stop() }
    }

    private func start(_ phone: String) {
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
        let all = Self.displays()
        // The one with the pointer: that's where the person was.
        let mouse = CGEvent(source: nil)?.location ?? .zero
        display = all.first { CGDisplayBounds($0).contains(mouse) } ?? CGMainDisplayID()
        control.shownDisplay = display
        let sender = ScreenSender(display: display)
        self.sender = sender
        server?.expect(sender, id: id, from: phone)
        answer(phone, ["on": true, "allowed": true, "id": id, "displays": all.count])
    }

    private func answer(_ phone: String, _ m: [String: Any]) {
        server?.send(m.merging(["t": "mac-screen"]) { a, _ in a }, to: phone)
    }

    private func stop() {
        guard phoneID != nil else { return }
        phoneID = nil
        server?.stopAwaiting(id)
        sender?.stop()
        sender = nil
        control.shownDisplay = nil
    }

    private static func displays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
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
    /// Pictures that the network hasn't taken yet. With too many, new ones are skipped before they're encoded.
    private var underway = 0
    private var needsKey = true
    private var skipped: CVPixelBuffer?
    /// Counts displays shown, so an answer about an earlier one is ignored.
    private var round = 0

    init(display: CGDirectDisplayID) { self.display = display }

    func opened(send: @escaping (LinkMessage, (() -> Void)?) -> Void, close: @escaping () -> Void) {
        queue.async {
            self.send = send
            self.hangUp = close
            if self.stopped { close() } else { self.capture() }
        }
    }

    func received(_ message: LinkMessage) {}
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
        needsKey = true
        underway = 0
    }

    private func capture() {
        halt()
        let mine = round
        let wanted = display
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let self else { return }
            self.queue.async {
                guard mine == self.round, !self.stopped else { return }
                guard let d = content?.displays.first(where: { $0.displayID == wanted }) ?? content?.displays.first else { return self.end() }
                self.begin(d)
            }
        }
    }

    private func begin(_ d: SCDisplay) {
        let mode = CGDisplayCopyDisplayMode(d.displayID)
        let w = CGFloat(mode?.pixelWidth ?? d.width), h = CGFloat(mode?.pixelHeight ?? d.height)
        // Enough to read small text when zoomed in, and what every phone can decode.
        let scale = min(1, 2560 / max(w, h))
        let width = Int(w * scale / 2) * 2, height = Int(h * scale / 2) * 2
        size = CGSize(width: width, height: height)

        let c = SCStreamConfiguration()
        c.width = width
        c.height = height
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.showsCursor = true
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
        for (key, value) in [
            (kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
            (kVTCompressionPropertyKey_AverageBitRate, 14_000_000), (kVTCompressionPropertyKey_ExpectedFrameRate, 60),
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 10),
        ] as [(CFString, Any)] { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        encoder = session
        return true
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if stream === self.stream { self.end() } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, stream === self.stream, let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        if underway >= 3 { skipped = picture } else { encode(picture) }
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

    /// The network has room again. The last picture has to arrive, also when nothing moves after it.
    private func taken(_ which: Int) {
        guard which == round else { return }
        underway -= 1
        if let skipped { encode(skipped) }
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
        send(LinkMessage(["t": "frame", "key": key], payload: VideoPacking.withStartCodes(data))) { [weak self] in
            self?.queue.async { self?.taken(mine) }
        }
    }
}
