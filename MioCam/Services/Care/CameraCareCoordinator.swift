import AVFoundation
import FirebaseFirestore

@MainActor
final class CameraCareCoordinator {
    private let capture = CameraCaptureService.shared
    private let firestore = CameraFirestoreService.shared
    private let monitor = SoundEventMonitor()
    private let player = SoundscapePlayer()
    private var policy = SoundEventPolicy()
    private var listener: ListenerRegistration?
    private var controlsTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var activation: UUID?
    private var soundAlertsEnabled = false
    private(set) var cameraId: String?

    func start(cameraId: String, facing: CameraFacing, soundAlertsEnabled: Bool,
               batteryLevel: @escaping () -> Int?) async throws {
        stop()
        let activation = UUID()
        self.activation = activation
        try await CameraControlService.shared.clear(cameraId: cameraId)
        guard self.activation == activation else { throw CancellationError() }

        try await capture.setFacing(facing == .front ? .front : .back)
        guard self.activation == activation else { throw CancellationError() }
        try await publishState(cameraId: cameraId)
        guard self.activation == activation else { throw CancellationError() }
        try await firestore.writeHeartbeat(cameraId: cameraId, batteryLevel: batteryLevel())
        guard self.activation == activation else { throw CancellationError() }
        self.cameraId = cameraId
        setSoundAlerts(soundAlertsEnabled)

        let (requests, continuation) = AsyncStream<CameraControl>.makeStream()
        listener = CameraControlService.shared.observe(cameraId: cameraId) { control in
            continuation.yield(control)
        }
        controlsTask = Task { [weak self] in
            for await control in requests {
                guard !Task.isCancelled, let self else { return }
                await self.apply(control, cameraId: cameraId, activation: activation)
            }
        }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 300_000_000_000)
                } catch { return }
                guard let self, self.activation == activation else { return }
                do {
                    try await self.firestore.writeHeartbeat(cameraId: cameraId, batteryLevel: batteryLevel())
                } catch {
                    print("カメラの生存通知エラー: \(error)")
                }
            }
        }
    }

    func setSoundAlerts(_ enabled: Bool) {
        guard enabled != soundAlertsEnabled, let cameraId else { return }
        soundAlertsEnabled = enabled
        if enabled {
            monitor.start { [weak self] confidences, date in
                guard let self else { return }
                for kind in self.policy.ingest(confidences, at: date) {
                    let activation = self.activation
                    Task { [weak self] in
                        guard let self, self.activation == activation, self.soundAlertsEnabled else { return }
                        do {
                            try await CareEventService.shared.add(kind: kind, occurredAt: date, cameraId: cameraId)
                        } catch {
                            print("音の記録の保存エラー: \(error)")
                        }
                    }
                }
            }
        } else {
            monitor.stop()
            policy.resetWindows()
        }
    }

    private func apply(_ control: CameraControl, cameraId: String, activation: UUID) async {
        do {
            try await capture.setFacing(control.facing == .front ? .front : .back)
        } catch {
            print("カメラの切り替えエラー: \(error)")
        }
        guard self.activation == activation else { return }
        capture.setTorch(control.torch)
        player.apply(control.soundscape, volume: control.volume)
        do {
            try await publishState(cameraId: cameraId)
        } catch {
            print("カメラ操作の状態の保存エラー: \(error)")
        }
    }

    func captureStateChanged() async {
        guard let cameraId else { return }
        do {
            try await publishState(cameraId: cameraId)
        } catch {
            print("カメラの状態の保存エラー: \(error)")
        }
    }

    private func publishState(cameraId: String) async throws {
        let state = capture.controlState
        try await firestore.writeControlState(cameraId: cameraId, facing: state.facing,
                                              torch: state.torch, torchAvailable: state.available,
                                              soundscape: player.kind, volume: player.volume)
    }

    func stop() {
        activation = nil
        cameraId = nil
        listener?.remove()
        listener = nil
        controlsTask?.cancel()
        controlsTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        monitor.stop()
        policy = SoundEventPolicy()
        soundAlertsEnabled = false
        player.stop()
    }
}
