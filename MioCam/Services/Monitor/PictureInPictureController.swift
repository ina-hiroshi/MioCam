import AVKit
import SwiftUI
import WebRTC

@MainActor
final class PictureInPictureController: NSObject, AVPictureInPictureControllerDelegate, RTCVideoViewDelegate {
    private let content = AVPictureInPictureVideoCallViewController()
    private var renderer = PictureInPictureRenderer()
    private weak var sourceView: UIView?
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var track: RTCVideoTrack?
    private var isRendering = false
    private var isEnabled = true
    var onStateChange: ((Bool, Bool) -> Void)?

    nonisolated func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
        Task { @MainActor [weak self] in
            guard let self, !self.isRendering, size.width > 0, size.height > 0, self.content.preferredContentSize != size else { return }
            self.content.preferredContentSize = size
        }
    }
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
            stopRendering()
            controller?.canStartPictureInPictureAutomaticallyFromInline = false
            controller?.stopPictureInPicture()
            possibleObservation = nil
            controller = nil
        }
        publishState()
    }

    private func makeController(for view: UIView) {
        stopRendering()
        let display = PictureInPictureDisplayView()
        display.onVideoSize = { [weak content] size in
            if content?.preferredContentSize != size {
                content?.preferredContentSize = size
            }
        }
        if content.preferredContentSize == .zero {
            content.preferredContentSize = CGSize(width: 360, height: 640)
        }
        display.displayLayer.videoGravity = .resizeAspect
        display.layer.addSublayer(display.displayLayer)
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
        if isRendering { self.track?.remove(renderer) }
        self.track = track
        if isRendering { track?.add(renderer) }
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
        stopRendering()
        setTrack(nil)
        controller?.stopPictureInPicture()
    }

    private func stopRendering() {
        guard isRendering else { return }
        isRendering = false
        track?.remove(renderer)
        renderer.display = nil
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === controller, isEnabled, !isRendering,
              let display = content.view as? PictureInPictureDisplayView else { return }
        display.displayLayer.flushAndRemoveImage()
        // 変換中だった前回のコマが届かないよう、開始のたびに作り直す
        renderer = PictureInPictureRenderer()
        renderer.display = display
        isRendering = true
        track?.add(renderer)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === controller else { return }
        if track == nil || !isEnabled { pictureInPictureController.stopPictureInPicture() }
        publishState()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === controller else { return }
        stopRendering()
        publishState()
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard pictureInPictureController === controller else { return }
        stopRendering()
        publishState()
    }

    private func publishState() {
        onStateChange?(controller?.isPictureInPictureActive == true,
                       track != nil && controller?.isPictureInPicturePossible == true)
    }
}

internal enum PiPGeometry {
    static func size(width: Int, height: Int, rotation: RTCVideoRotation) -> CGSize {
        let swap = rotation == ._90 || rotation == ._270
        return CGSize(width: swap ? height : width, height: swap ? width : height)
    }
}

private final class PictureInPictureDisplayView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()
    var onVideoSize: ((CGSize) -> Void)?
    var rotation: RTCVideoRotation = ._0 {
        didSet {
            guard rotation != oldValue else { return }
            setNeedsLayout()
            layoutIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if rotation == ._90 || rotation == ._270 {
            displayLayer.bounds = CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
        } else {
            displayLayer.bounds = bounds
        }
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(rotation.rawValue) * .pi / 180))
        CATransaction.commit()
    }
}

private final class PictureInPictureRenderer: NSObject, RTCVideoRenderer {
    weak var display: PictureInPictureDisplayView?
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
                guard let display = self.display else { return }
                display.rotation = frame.rotation
                display.onVideoSize?(PiPGeometry.size(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels), rotation: frame.rotation))
                self.enqueue(pixels, timestamp: frame.timeStampNs)
            }
        }
    }

    @MainActor
    private func enqueue(_ pixels: CVPixelBuffer, timestamp: Int64) {
        guard let layer = display?.displayLayer else { return }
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
