import CoreImage
import Photos
import UIKit
import WebRTC

enum MonitorFrame {
    static let context = CIContext()

    static func pixels(_ frame: RTCVideoFrame) -> CVPixelBuffer? {
        if let native = frame.buffer as? RTCCVPixelBuffer,
           native.cropX == 0, native.cropY == 0,
           CVPixelBufferGetWidth(native.pixelBuffer) == Int(frame.width),
           CVPixelBufferGetHeight(native.pixelBuffer) == Int(frame.height) {
            return native.pixelBuffer
        }

        let source = frame.buffer.toI420()
        let width = Int(source.width)
        let height = Int(source.height)
        var output: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attributes, &output) == kCVReturnSuccess, let output else { return nil }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }

        guard let luma = CVPixelBufferGetBaseAddressOfPlane(output, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(output, 1) else { return nil }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
        let dataY = source.dataY
        let dataU = source.dataU
        let dataV = source.dataV
        let strideY = Int(source.strideY)
        let strideU = Int(source.strideU)
        let strideV = Int(source.strideV)
        for row in 0..<height {
            memcpy(luma.advanced(by: row * lumaStride), dataY.advanced(by: row * strideY), width)
        }
        let uv = chroma.assumingMemoryBound(to: UInt8.self)
        for row in 0..<((height + 1) / 2) {
            for column in 0..<((width + 1) / 2) {
                let index = row * chromaStride + column * 2
                uv[index] = dataU[row * strideU + column]
                uv[index + 1] = dataV[row * strideV + column]
            }
        }
        return output
    }
}

final class FrameCapturer: NSObject, RTCVideoRenderer {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RTCVideoFrame?, Never>?

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: RTCVideoFrame?) {
        if let frame { finish(frame) }
    }

    private func finish(_ frame: RTCVideoFrame?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: frame)
    }

    @MainActor
    static func save(from track: RTCVideoTrack) async -> LiveSession.PhotoResult {
        guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil else { return .failed }
        let library = PHPhotoLibrary.shared()
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { return .denied }
        let capturer = FrameCapturer()
        let frame = await withCheckedContinuation { continuation in
            capturer.continuation = continuation
            track.add(capturer)
            Task { [weak capturer] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                capturer?.finish(nil)
            }
        }
        track.remove(capturer)
        guard !Task.isCancelled, let frame else { return .failed }
        let original: CIImage
        if let native = frame.buffer as? RTCCVPixelBuffer {
            let crop = CGRect(x: Int(native.cropX),
                              y: CVPixelBufferGetHeight(native.pixelBuffer) - Int(native.cropY) - Int(native.cropHeight),
                              width: Int(native.cropWidth), height: Int(native.cropHeight))
            original = CIImage(cvPixelBuffer: native.pixelBuffer).cropped(to: crop)
        } else if let pixels = MonitorFrame.pixels(frame) {
            original = CIImage(cvPixelBuffer: pixels)
        } else {
            return .failed
        }
        let image: CIImage
        switch frame.rotation {
        case ._90: image = original.oriented(.right)
        case ._180: image = original.oriented(.down)
        case ._270: image = original.oriented(.left)
        default: image = original
        }
        guard let cgImage = MonitorFrame.context.createCGImage(image, from: image.extent) else { return .failed }
        let photo = UIImage(cgImage: cgImage)
        do {
            try await library.performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: photo)
            }
            return .saved
        } catch {
            return .failed
        }
    }
}
