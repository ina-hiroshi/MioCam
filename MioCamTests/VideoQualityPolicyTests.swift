import XCTest
@testable import MioCam

final class VideoQualityPolicyTests: XCTestCase {
    func testOnlySelectedPairSuppliesBitrateAndRttInMilliseconds() {
        let metrics = VideoQualityPolicy.aggregateBandwidthMetrics(from: [report(rtt: 0.05)])
        XCTAssertEqual(metrics.availableBitrate, 5_000_000)
        XCTAssertEqual(metrics.averageRtt, 50, accuracy: 0.001)
    }

    func testFallsBackToNominatedSucceededPair() {
        var stats = report(rtt: 0.05)
        stats.removeValue(forKey: "transport")
        stats["selected"] = VideoStatistic(type: "candidate-pair", values: [
            "state": "in-progress", "nominated": true, "currentRoundTripTime": 0.05
        ])
        let metrics = VideoQualityPolicy.aggregateBandwidthMetrics(from: [stats])
        XCTAssertEqual(metrics.averageRtt, 900, accuracy: 0.001)
    }

    func testVideoFrameRateAndPacketLossExcludeAudio() {
        let metrics = VideoQualityPolicy.aggregateBandwidthMetrics(from: [report(rtt: 0.05)])
        XCTAssertEqual(metrics.averageFrameRate, 30)
        XCTAssertEqual(metrics.averagePacketLossRate, 0.02, accuracy: 0.0001)
    }

    func testThreeMonitorsKeep1080pAt50Milliseconds() {
        XCTAssertEqual(quality(rtt: 0.05), .p1080p)
    }

    func testThreeMonitorsDropTo720pAt300Milliseconds() {
        XCTAssertEqual(quality(rtt: 0.3), .p720p)
    }

    private func quality(rtt: Double) -> VideoQuality {
        let metrics = VideoQualityPolicy.aggregateBandwidthMetrics(from: Array(repeating: report(rtt: rtt), count: 3))
        return VideoQualityPolicy.determineQuality(bandwidthMetrics: metrics, monitorCount: 3, currentQuality: .p1080p)
    }

    private func report(rtt: Double) -> [String: VideoStatistic] {
        [
            "transport": VideoStatistic(type: "transport", values: ["selectedCandidatePairId": "selected"]),
            "selected": VideoStatistic(type: "candidate-pair", values: [
                "currentRoundTripTime": rtt, "availableOutgoingBitrate": 5_000_000
            ]),
            "other": VideoStatistic(type: "candidate-pair", values: [
                "state": "succeeded", "nominated": true,
                "currentRoundTripTime": 0.9, "availableOutgoingBitrate": 1_000_000
            ]),
            "video": VideoStatistic(type: "outbound-rtp", values: [
                "kind": "video", "packetsSent": 100, "framesPerSecond": 30
            ]),
            "audio": VideoStatistic(type: "outbound-rtp", values: [
                "kind": "audio", "mediaType": "video", "packetsSent": 1_000, "framesPerSecond": 5
            ]),
            "remoteVideo": VideoStatistic(type: "remote-inbound-rtp", values: [
                "mediaType": "video", "packetsLost": 2
            ]),
            "negativeLoss": VideoStatistic(type: "remote-inbound-rtp", values: [
                "kind": "video", "packetsLost": -3
            ]),
            "remoteAudio": VideoStatistic(type: "remote-inbound-rtp", values: [
                "kind": "audio", "packetsLost": 50
            ])
        ]
    }
}
