import AVFoundation
import SoundAnalysis

@MainActor
final class SoundEventMonitor {
    private static let labels: [String: CareSoundKind] = [
        "baby_crying": .cry, "dog_bark": .bark, "dog_howl": .bark,
        "dog_whimper": .bark, "cat_meow": .meow
    ]

    private let engine = AVAudioEngine()
    private var observer: ResultsObserver?
    private var notifications: [NSObjectProtocol] = []
    private var onWindow: (([CareSoundKind: Double], Date) -> Void)?
    private var interrupted = false
    private var hasTap = false
    private var tapHardwareFormat: AVAudioFormat?

    func start(onWindow: @escaping ([CareSoundKind: Double], Date) -> Void) {
        guard self.onWindow == nil else { return }
        self.onWindow = onWindow
        let center = NotificationCenter.default
        for (name, object) in [
            (AVAudioSession.interruptionNotification, AVAudioSession.sharedInstance() as AnyObject),
            (AVAudioSession.routeChangeNotification, AVAudioSession.sharedInstance() as AnyObject),
            (.AVAudioEngineConfigurationChange, engine as AnyObject)
        ] {
            notifications.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] notification in
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                Task { @MainActor in
                    guard let self, self.onWindow != nil else { return }
                    if name == AVAudioSession.interruptionNotification, let type {
                        self.interrupted = type == AVAudioSession.InterruptionType.began.rawValue
                    }
                    // 起動そのものが経路の変化を知らせることがある。動いていて形式も同じなら作り直さない
                    if name == AVAudioSession.routeChangeNotification, self.engine.isRunning,
                       self.engine.inputNode.inputFormat(forBus: 0) == self.tapHardwareFormat { return }
                    self.rebuild()
                }
            })
        }
        rebuild()
    }

    func stop() {
        onWindow = nil
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        notifications.removeAll()
        interrupted = false
        removeTap()
    }

    private func removeTap() {
        observer = nil
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
    }

    private func rebuild() {
        removeTap()
        guard !interrupted, AVAudioSession.sharedInstance().recordPermission == .granted else { return }
        let input = engine.inputNode
        let hardwareFormat = input.inputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else { return }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            let known = Set(request.knownClassifications)
            let labels = Self.labels.filter { known.contains($0.key) }
            guard !labels.isEmpty else { return }
            let analyzer = SNAudioStreamAnalyzer(format: format)
            let observer = ResultsObserver(labels: labels) { [weak self] source, result, date in
                Task { @MainActor in
                    guard let self, self.observer === source else { return }
                    self.onWindow?(result, date)
                }
            }
            try analyzer.add(request, withObserver: observer)
            self.observer = observer
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
                analyzer.analyze(buffer, atAudioFramePosition: time.sampleTime)
            }
            hasTap = true
            tapHardwareFormat = hardwareFormat
            try engine.start()
        } catch {
            removeTap()
            print("音の検知を開始できません: \(error)")
        }
    }
}

private final class ResultsObserver: NSObject, SNResultsObserving {
    private let labels: [String: CareSoundKind]
    private let onResult: (ResultsObserver, [CareSoundKind: Double], Date) -> Void

    init(labels: [String: CareSoundKind], onResult: @escaping (ResultsObserver, [CareSoundKind: Double], Date) -> Void) {
        self.labels = labels
        self.onResult = onResult
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        var confidences: [CareSoundKind: Double] = [:]
        for classification in result.classifications {
            guard let kind = labels[classification.identifier] else { continue }
            confidences[kind] = max(confidences[kind] ?? 0, classification.confidence)
        }
        onResult(self, confidences, Date())
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        print("音の判定エラー: \(error)")
    }

    func requestDidComplete(_ request: SNRequest) {}
}
