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
           CVPixelBufferGetHeight(native.pixelBuffer) == Int(frame.height),
           frame.rotation == ._0 {
            return native.pixelBuffer
        }

        let source = frame.buffer.toI420()
        let width = Int(source.width)
        let height = Int(source.height)
        let sideways = frame.rotation == ._90 || frame.rotation == ._270
        var output: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, sideways ? height : width,
                                  sideways ? width : height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attributes, &output) == kCVReturnSuccess, let output else { return nil }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }

        for plane in 0...1 {
            guard let address = CVPixelBufferGetBaseAddressOfPlane(output, plane) else { return nil }
            let target = address.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(output, plane)
            let columns = plane == 0 ? width : (width + 1) / 2
            let rows = plane == 0 ? height : (height + 1) / 2
            for y in 0..<rows {
                for x in 0..<columns {
                    let destination: (x: Int, y: Int)
                    switch frame.rotation {
                    case ._90: destination = (rows - 1 - y, x)
                    case ._180: destination = (columns - 1 - x, rows - 1 - y)
                    case ._270: destination = (y, columns - 1 - x)
                    default: destination = (x, y)
                    }
                    if plane == 0 {
                        target[destination.y * stride + destination.x] = source.dataY[y * Int(source.strideY) + x]
                    } else {
                        let index = destination.y * stride + destination.x * 2
                        target[index] = source.dataU[y * Int(source.strideU) + x]
                        target[index + 1] = source.dataV[y * Int(source.strideV) + x]
                    }
                }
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
        let image: CIImage
        if let native = frame.buffer as? RTCCVPixelBuffer {
            let crop = CGRect(x: Int(native.cropX),
                              y: CVPixelBufferGetHeight(native.pixelBuffer) - Int(native.cropY) - Int(native.cropHeight),
                              width: Int(native.cropWidth), height: Int(native.cropHeight))
            let cropped = CIImage(cvPixelBuffer: native.pixelBuffer).cropped(to: crop)
            switch frame.rotation {
            case ._90: image = cropped.oriented(.right)
            case ._180: image = cropped.oriented(.down)
            case ._270: image = cropped.oriented(.left)
            default: image = cropped
            }
        } else if let pixels = MonitorFrame.pixels(frame) {
            image = CIImage(cvPixelBuffer: pixels)
        } else {
            return .failed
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
