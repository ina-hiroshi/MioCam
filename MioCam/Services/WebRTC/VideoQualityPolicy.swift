import Foundation

/// ビデオ品質
enum VideoQuality {
    case p1080p
    case p720p
}

/// 帯域幅指標
struct BandwidthMetrics {
    let availableBitrate: Int64  // bps
    let averagePacketLossRate: Double  // 0.0-1.0
    let averageRtt: Double  // ms
    let averageFrameRate: Double  // fps
    let sessionCount: Int
}

struct VideoStatistic {
    let type: String
    let values: [String: Any]

    var isVideo: Bool {
        ((values["kind"] ?? values["mediaType"]) as? String) == "video"
    }

    func number(_ key: String) -> Double? {
        (values[key] as? NSNumber)?.doubleValue
    }
}

enum VideoQualityPolicy {
    static func aggregateBandwidthMetrics(from reports: [[String: VideoStatistic]]) -> BandwidthMetrics {
        var bitrates: [Double] = []
        var lossRates: [Double] = []
        var roundTripTimes: [Double] = []
        var frameRates: [Double] = []

        for report in reports {
            let selectedPair = report.values.lazy
                .filter { $0.type == "transport" }
                .compactMap { $0.values["selectedCandidatePairId"] as? String }
                .compactMap { report[$0] }
                .first { $0.type == "candidate-pair" }
            let pair = selectedPair ?? report.values.first {
                $0.type == "candidate-pair" &&
                ($0.values["state"] as? String) == "succeeded" &&
                ($0.values["nominated"] as? Bool) == true
            }
            if let bitrate = pair?.number("availableOutgoingBitrate") {
                bitrates.append(bitrate)
            }
            if let seconds = pair?.number("currentRoundTripTime") {
                roundTripTimes.append(seconds * 1_000)
            }

            let outbound = report.values.filter { $0.type == "outbound-rtp" && $0.isVideo }
            let remoteInbound = report.values.filter { $0.type == "remote-inbound-rtp" && $0.isVideo }
            let packetsSent = outbound.compactMap { $0.number("packetsSent") }.reduce(0, +)
            let lostCounts = remoteInbound.compactMap { $0.number("packetsLost") }
            if packetsSent > 0, !lostCounts.isEmpty {
                let packetsLost = lostCounts.reduce(0) { $0 + max(0, $1) }
                lossRates.append(packetsLost / packetsSent)
            }
            let videoFrameRates = outbound.compactMap { $0.number("framesPerSecond") }
            if !videoFrameRates.isEmpty {
                frameRates.append(average(videoFrameRates, fallback: 30))
            }
        }

        return BandwidthMetrics(
            availableBitrate: bitrates.isEmpty ? 10_000_000 * Int64(reports.count) : Int64(bitrates.reduce(0, +)),
            averagePacketLossRate: average(lossRates, fallback: 0),
            averageRtt: average(roundTripTimes, fallback: 0),
            averageFrameRate: average(frameRates, fallback: 30),
            sessionCount: reports.count
        )
    }

    private static func average(_ values: [Double], fallback: Double) -> Double {
        values.isEmpty ? fallback : values.reduce(0, +) / Double(values.count)
    }

    /// 帯域幅に基づいて品質を判定
    static func determineQuality(
        bandwidthMetrics: BandwidthMetrics,
        monitorCount: Int,
        currentQuality: VideoQuality
    ) -> VideoQuality {
        // セッションがない場合はデフォルトで1080p
        guard bandwidthMetrics.sessionCount > 0, monitorCount > 0 else {
            return .p1080p
        }
        
        // フレームレートチェック（ヒステリシス付き）
        // 1080p → 720p: 15fps未満で切り替え（閾値緩和により1080p維持を優先）
        // 720p → 1080p: 26fps以上で戻す（頻繁な切り替えを防ぐ）
        if currentQuality == .p1080p && bandwidthMetrics.averageFrameRate < 15.0 {
            // フレームレートが15fps未満の場合は解像度を下げる
            return .p720p
        } else if currentQuality == .p720p && bandwidthMetrics.averageFrameRate >= 26.0 {
            // 720pから1080pに戻す条件: フレームレートが26fps以上かつ、2台以下接続
            if monitorCount <= 2 {
                return .p1080p
            }
            // 3台以上接続の場合は帯域幅もチェック（後続のロジックで判定）
            // ここでは何も返さず、後続のロジックで判定される
        }
        
        // 2台以下接続の場合は統計情報に関係なく1080p（フレームレートチェックは上で実施済み）
        if monitorCount <= 2 {
            return .p1080p
        }
        
        // 3台以上接続の場合のみ帯域幅に応じて判定
        // 1080pに必要な帯域幅: 4.5Mbps × 接続台数
        let requiredBitrateFor1080p = Int64(4_500_000) * Int64(monitorCount)
        
        // 統計情報が取得できていない可能性がある場合（デフォルト値の10Mbps × セッション数）
        // この場合は帯域幅に余裕があると仮定して720pを維持（安全側に倒す）
        let defaultBitrate = Int64(10_000_000) * Int64(bandwidthMetrics.sessionCount)
        let isUsingDefaultBitrate = bandwidthMetrics.availableBitrate >= defaultBitrate * 9 / 10
        
        // 現在の品質に応じたヒステリシス
        let isCurrently1080p = currentQuality == .p1080p
        
        if isCurrently1080p {
            // 1080p → 720p: 帯域幅が不足（必要帯域幅の90%未満）またはパケットロス率5%以上
            // ただし、統計情報が取得できていない場合は720pに下げる（安全側に倒す）
            if isUsingDefaultBitrate {
                return .p720p
            }
            
            let hasEnoughBandwidth = bandwidthMetrics.availableBitrate >= Int64(Double(requiredBitrateFor1080p) * 0.9)
            // パケットロス率が取得できていない場合は0.0なので、条件を満たす
            let hasLowPacketLoss = bandwidthMetrics.averagePacketLossRate < 0.05
            // RTTが取得できていない場合は0.0なので、条件を満たす
            let hasLowRtt = bandwidthMetrics.averageRtt < 200 && bandwidthMetrics.averageRtt > 0
            
            if hasEnoughBandwidth && hasLowPacketLoss && hasLowRtt {
                return .p1080p
            } else {
                return .p720p
            }
        } else {
            // 720p → 1080p: 帯域幅が十分（必要帯域幅の100%以上）かつパケットロス率5%以下
            // 統計情報が取得できていない場合は720pを維持（安全側に倒す）
            if isUsingDefaultBitrate {
                return .p720p
            }
            
            // 720pから1080pに上げる条件を緩和（100%以上、パケットロス5%以下、RTTは取得できていない場合は無視）
            let hasEnoughBandwidth = bandwidthMetrics.availableBitrate >= requiredBitrateFor1080p
            let hasLowPacketLoss = bandwidthMetrics.averagePacketLossRate < 0.05
            // RTTが0の場合は統計情報が取得できていないと判断し、条件から除外
            let hasLowRtt = bandwidthMetrics.averageRtt == 0 || bandwidthMetrics.averageRtt < 200
            
            if hasEnoughBandwidth && hasLowPacketLoss && hasLowRtt {
                return .p1080p
            } else {
                return .p720p
            }
        }
    }
    
}
