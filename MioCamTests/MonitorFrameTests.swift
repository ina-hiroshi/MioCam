import CoreVideo
import WebRTC
import XCTest
@testable import MioCam

final class MonitorFrameTests: XCTestCase {
    func testNativeBufferIsReusedAt90Degrees() throws {
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 4, 2, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                           nil, &pixels), kCVReturnSuccess)
        let original = try XCTUnwrap(pixels)
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: original), rotation: ._90, timeStampNs: 0)
        let result = try XCTUnwrap(MonitorFrame.pixels(frame))
        XCTAssertTrue(result === original)
    }

    func testI420PreservesDimensionsAndInterleavesChromaAt90Degrees() throws {
        let source = RTCMutableI420Buffer(width: 4, height: 4, strideY: 8, strideU: 4, strideV: 5)
        let y: [UInt8] = Array(1...16)
        let u: [UInt8] = [21, 22, 23, 24]
        let v: [UInt8] = [31, 32, 33, 34]
        for index in y.indices {
            source.mutableDataY[index / 4 * Int(source.strideY) + index % 4] = y[index]
        }
        for index in u.indices {
            source.mutableDataU[index / 2 * Int(source.strideU) + index % 2] = u[index]
            source.mutableDataV[index / 2 * Int(source.strideV) + index % 2] = v[index]
        }
        let frame = RTCVideoFrame(buffer: source, rotation: ._90, timeStampNs: 0)
        let pixels = try XCTUnwrap(MonitorFrame.pixels(frame))
        XCTAssertEqual(CVPixelBufferGetWidth(pixels), 4)
        XCTAssertEqual(CVPixelBufferGetHeight(pixels), 4)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(pixels), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
            return XCTFail("画素を読み取れません")
        }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let expected: [[UInt8]] = [y, [21, 31, 22, 32, 23, 33, 24, 34]]
        for plane in expected.indices {
            let address = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(pixels, plane))
            let bytes = address.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane)
            for index in expected[plane].indices {
                XCTAssertEqual(bytes[index / 4 * stride + index % 4], expected[plane][index])
            }
        }
    }
}
