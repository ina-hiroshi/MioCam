import Foundation

struct SoundEventPolicy {
    // 実機で調整する仮の値
    static let confidenceThreshold = 0.65
    static let silenceInterval: TimeInterval = 60

    private var recentWindows: [(date: Date, kinds: Set<CareSoundKind>)] = []
    private var lastHeard: [CareSoundKind: Date] = [:]

    mutating func ingest(_ confidences: [CareSoundKind: Double], at date: Date) -> [CareSoundKind] {
        recentWindows.removeAll { date.timeIntervalSince($0.date) >= Self.silenceInterval }
        for kind in CareSoundKind.allCases {
            if let last = lastHeard[kind], date.timeIntervalSince(last) >= Self.silenceInterval {
                lastHeard.removeValue(forKey: kind)
                for index in recentWindows.indices {
                    recentWindows[index].kinds.remove(kind)
                }
            }
        }
        let heard = Set(confidences.filter { $0.value >= Self.confidenceThreshold }.keys)
        recentWindows.append((date, heard))
        if recentWindows.count > 3 { recentWindows.removeFirst() }

        return CareSoundKind.allCases.filter { kind in
            guard heard.contains(kind) else { return false }
            if lastHeard[kind] != nil {
                lastHeard[kind] = date
                return false
            }
            guard recentWindows.filter({ $0.kinds.contains(kind) }).count >= 2 else { return false }
            lastHeard[kind] = date
            return true
        }
    }

    mutating func resetWindows() {
        recentWindows.removeAll()
    }
}
