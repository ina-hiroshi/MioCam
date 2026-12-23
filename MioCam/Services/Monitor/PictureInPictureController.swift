import AVKit
import SwiftUI
import WebRTC

@MainActor
final class PictureInPictureController: NSObject, AVPictureInPictureControllerDelegate {
    private let content = AVPictureInPictureVideoCallViewController()
    private let renderer = PictureInPictureRenderer()
    private weak var sourceView: UIView?
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var track: RTCVideoTrack?
    private var isEnabled = true
    var onStateChange: ((Bool, Bool) -> Void)?

    func attach(to view: UIView) {
        guard sourceView !== view, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        sourceView = view
        if isEnabled { makeController(for: view) }
    }

    /// 音だけのときは無効にする。小窓を閉じ、アプリを離れたときに自動で始まる仕組みごと外す
    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            if let sourceView { makeController(for: sourceView) }
        } else {
            controller?.canStartPictureInPictureAutomaticallyFromInline = false
            controller?.stopPictureInPicture()
            possibleObservation = nil
            controller = nil
        }
        publishState()
    }

    private func makeController(for view: UIView) {
        content.preferredContentSize = CGSize(width: 640, height: 360)
        let display = PictureInPictureDisplayView()
        display.displayLayer.videoGravity = .resizeAspect
        renderer.layer = display.displayLayer
        content.view = display
        let source = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: view,
                                                                 contentViewController: content)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        self.controller = controller
        controller.canStartPictureInPictureAutomaticallyFromInline = track != nil
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.publishState() }
        }
    }

    func setTrack(_ track: RTCVideoTrack?) {
        guard self.track !== track else { return }
        self.track?.remove(renderer)
        self.track = track
        track?.add(renderer)
        controller?.canStartPictureInPictureAutomaticallyFromInline = track != nil
        publishState()
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if track != nil, controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    func stop() {
        setTrack(nil)
        controller?.stopPictureInPicture()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        if track == nil || !isEnabled { pictureInPictureController.stopPictureInPicture() }
        publishState()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        publishState()
    }

    private func publishState() {
        onStateChange?(controller?.isPictureInPictureActive == true,
                       track != nil && controller?.isPictureInPicturePossible == true)
    }
}

private final class PictureInPictureDisplayView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

private final class PictureInPictureRenderer: NSObject, RTCVideoRenderer {
    weak var layer: AVSampleBufferDisplayLayer?
    private let frameQueue = DispatchQueue(label: "com.itoguchi.MioCam.pipFrames")
    private let frameSlot = DispatchSemaphore(value: 1)

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame, frameSlot.wait(timeout: .now()) == .success else { return }
        frameQueue.async { [weak self] in
            guard let self else { return }
            guard let pixels = MonitorFrame.pixels(frame) else {
                self.frameSlot.signal()
                return
            }
            DispatchQueue.main.async {
                defer { self.frameSlot.signal() }
                self.enqueue(pixels, timestamp: frame.timeStampNs)
            }
        }
    }

    private func enqueue(_ pixels: CVPixelBuffer, timestamp: Int64) {
        guard let layer else { return }
        if layer.status == .failed { layer.flush() }
        guard layer.isReadyForMoreMediaData else { return }
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels,
                                                           formatDescriptionOut: &description) == noErr,
              let description else { return }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(value: timestamp, timescale: 1_000_000_000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels,
                                                      formatDescription: description, sampleTiming: &timing,
                                                      sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           let entry = CFArrayGetValueAtIndex(attachments, 0) {
            let values = unsafeBitCast(entry, to: CFMutableDictionary.self)
            CFDictionarySetValue(values,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        layer.enqueue(sample)
    }
}

struct PictureInPictureSource: UIViewRepresentable {
    let controller: PictureInPictureController

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
