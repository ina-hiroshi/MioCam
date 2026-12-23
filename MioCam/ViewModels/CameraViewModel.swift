//
//  CameraViewModel.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import Foundation
import UIKit
import Combine
import FirebaseFirestore
import WebRTC
import AudioToolbox
import AVFoundation

/// 接続中のモニター情報
struct ConnectedMonitorInfo: Identifiable {
    let id: String           // sessionId
    let monitorUserId: String
    let monitorDeviceId: String
    let displayName: String  // Apple IDのユーザー名
    let deviceName: String   // デバイス名
    var isAudioEnabled: Bool = false  // デフォルトOFF

    func isOlderSession(than sessionId: String, monitorUserId: String, monitorDeviceId: String) -> Bool {
        id != sessionId && self.monitorUserId == monitorUserId && self.monitorDeviceId == monitorDeviceId
    }
}

/// カメラ側の状態を管理するViewModel
@MainActor
class CameraViewModel: ObservableObject {
    @Published var cameraId: String?
    @Published var pairingCode: String?
    @Published var deviceName: String = ""
    @Published var isOnline: Bool = false
    @Published var batteryLevel: Int?
    @Published var connectedMonitorCount: Int = 0
    @Published private(set) var pairedMonitors: [PairedMonitor] = []
    @Published var connectedMonitors: [ConnectedMonitorInfo] = []
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published private(set) var soundAlertsEnabled = true
    @Published private(set) var batteryAlertsEnabled = true
    @Published private(set) var soundscape: SoundscapeKind?
    @Published private(set) var facing: CameraFacing = .back
    @Published private(set) var isTorchOn = false

    private let care = CameraCareCoordinator()
    private var registration: UUID?
    
    /// 音声を許可済みのユーザーID（セッション中のみ保持）
    private var audioAllowedUserIds: Set<String> = []
    
    /// 処理済みセッションIDを追跡（重複処理防止）
    private var regeneratingCameraId: String?
    private var revokingMonitorIds: Set<String> = []
    private var processedSessionIds: Set<String> = []
    private var incomingSessions: [String: SessionModel] = [:]
    private var processedRestartGenerations: [String: Int] = [:]
    
    private let cameraService = CameraFirestoreService.shared
    private let signalingService = SignalingService.shared
    private let webRTCService = WebRTCService.shared
    private let backgroundAudioService = BackgroundAudioService.shared
    
    private var cameraListener: ListenerRegistration?
    private var sessionListener: ListenerRegistration?
    private var connectedSessionListener: ListenerRegistration?
    private var batteryObserver: NSObjectProtocol?
    /// ICE候補リスナーの管理（カメラ側）
    private var iceCandidateListeners: [String: ListenerRegistration] = [:]
    
    /// 帯域幅監視用のタスク
    private var bandwidthMonitorTask: Task<Void, Never>?
    /// 現在の品質状態
    private var currentQuality: VideoQuality = .p1080p
    /// 統計情報の更新間隔（秒）
    private let statsUpdateInterval: TimeInterval = 3.0
    /// 品質切り替えの頻度抑制用: 連続して同じ判定が出た回数
    private var consecutiveQualityDecision: (quality: VideoQuality, count: Int) = (.p1080p, 0)
    /// 品質切り替えに必要な連続判定回数（頻繁な切り替えを防ぐ）
    private let qualityChangeThreshold: Int = 2
    
    init() {
        deviceName = UIDevice.current.name
    }
    
    // MARK: - Camera Registration
    
    /// カメラを登録（既存カメラがあれば復元、なければ新規作成）
    func registerCamera(ownerUserId: String) async {
        guard registration == nil else { return }
        let registration = UUID()
        self.registration = registration
        isLoading = true
        errorMessage = nil
        defer {
            if self.registration == registration { isLoading = false }
        }
        
        do {
            let deviceModel = UIDevice.current.model
            let osVersion = UIDevice.current.systemVersion
            
            var id: String
            
            // 既存のカメラを確認
            if let existingCamera = try await cameraService.getExistingCamera(ownerUserId: ownerUserId) {
                // 既存カメラを復元
                id = existingCamera.id ?? ""
                guard !id.isEmpty else {
                    throw NSError(domain: "CameraViewModel", code: -1, userInfo: [NSLocalizedDescriptionKey: "カメラIDが無効です"])
                }
                
                // オンライン状態に復元
                try await cameraService.restoreExistingCamera(
                    cameraId: id,
                    ownerUserId: ownerUserId,
                    deviceName: deviceName
                )
            } else {
                // 新規カメラを作成
                id = try await cameraService.registerCamera(
                    ownerUserId: ownerUserId,
                    deviceName: deviceName,
                    deviceModel: deviceModel,
                    osVersion: osVersion
                )
            }
            
            guard self.registration == registration else { return }
            cameraId = id
            soundAlertsEnabled = true
            batteryAlertsEnabled = true
            facing = .back
            soundscape = nil
            isTorchOn = false
            
            // カメラ情報を取得
            if let camera = try await cameraService.getCamera(cameraId: id) {
                guard self.registration == registration else { return }
                pairingCode = camera.pairingCode
                readCareSettings(camera)
                // deviceNameも設定
                if !camera.deviceName.isEmpty {
                    deviceName = camera.deviceName
                }
            }
            
            if let deviceId = UIDevice.current.identifierForVendor?.uuidString {
                try await cameraService.removeMonitorDevice(userId: ownerUserId, deviceId: deviceId)
            }
            guard self.registration == registration else { return }
            
            // 起動時に古い接続済みセッションとwaitingセッションをクリーンアップ（アプリクラッシュ時の残存セッションを削除）
            do {
                try await signalingService.cleanupAllConnectedSessions(cameraId: id)
                try await signalingService.cleanupAllWaitingSessions(cameraId: id)
                // 接続モニター数を0にリセット（クリーンアップ後は接続がないため）
                try await cameraService.updateConnectedMonitorCount(cameraId: id, count: 0)
                connectedMonitorCount = 0
                connectedMonitors.removeAll()
            } catch {
                print("セッションクリーンアップエラー: \(error.localizedDescription)")
            }
            
            guard self.registration == registration else { return }

            // WebRTCのローカルビデオトラックをセットアップ（セッション監視開始前に準備）
            webRTCService.setupLocalVideoTrack(captureService: CameraCaptureService.shared)
            
            // WebRTCのローカルオーディオトラックをセットアップ（セッション監視開始前に準備）
            webRTCService.setupLocalAudioTrack()
            
            // WebRTCデリゲートを設定（Answer/ICE Candidate送信に必須。セッション監視開始前に設定）
            webRTCService.delegate = self
            
            backgroundAudioService.startForCameraMode()
            setupBatteryMonitoring()
            try await care.start(cameraId: id, facing: facing, soundAlertsEnabled: soundAlertsEnabled) { [weak self] in
                let level = self?.currentBatteryLevel()
                self?.lastReportedBatteryLevel = level
                return level
            }
            guard self.registration == registration else { return }

            startObservingCamera(cameraId: id)
            startObservingSessions(cameraId: id)
            startObservingConnectedSessions(cameraId: id)

            // 初期品質を設定（1台想定で1080p/30fps）
            // 帯域幅監視が有効なため、初期は1080pで開始（帯域幅監視が自動調整する）
            currentQuality = .p1080p
            let preset: AVCaptureSession.Preset = .hd1920x1080
            let frameRate: Int32 = 30
            CameraCaptureService.shared.updateQuality(preset: preset, frameRate: frameRate)
            WebRTCService.shared.updateVideoEncodingForAllSessions(for1080p: true)
            
            // 帯域幅監視を開始
            startBandwidthMonitoring()
            
        } catch {
            guard self.registration == registration else { return }
            errorMessage = error.localizedDescription
            stopCamera()
        }
    }

    private func readCareSettings(_ camera: CameraModel) {
        soundAlertsEnabled = camera.soundAlertsEnabled ?? true
        batteryAlertsEnabled = camera.batteryAlertsEnabled ?? true
        facing = camera.facing ?? .back
        isTorchOn = camera.isTorchOn ?? false
        soundscape = camera.soundscape
        care.setSoundAlerts(soundAlertsEnabled)
    }

    func setSoundAlerts(_ enabled: Bool) async {
        guard let cameraId = care.cameraId else { return }
        if !enabled { care.setSoundAlerts(false) }
        do {
            try await cameraService.setAlerts(cameraId: cameraId, sound: enabled)
        } catch {
            if care.cameraId == cameraId { care.setSoundAlerts(soundAlertsEnabled) }
            errorMessage = error.localizedDescription
        }
    }

    func setBatteryAlerts(_ enabled: Bool) async {
        guard let cameraId = care.cameraId else { return }
        do {
            try await cameraService.setAlerts(cameraId: cameraId, battery: enabled)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Camera Observation
    
    /// カメラの状態を監視開始
    private func startObservingCamera(cameraId: String) {
        cameraListener = cameraService.observeCamera(cameraId: cameraId) { [weak self] result in
            Task { @MainActor in
                guard self?.care.cameraId == cameraId else { return }
                switch result {
                case .success(let camera):
                    if let camera = camera {
                        self?.readCareSettings(camera)
                        self?.pairingCode = camera.pairingCode
                        self?.isOnline = camera.isOnline
                        self?.batteryLevel = camera.batteryLevel
                        // connectedMonitorCountは、ローカルのconnectedMonitorsと同期を保つため、
                        // Firestoreの値で上書きしない（切断時の即座の更新を優先）
                        // self?.connectedMonitorCount = camera.connectedMonitorCount
                        // deviceNameも更新
                        if !camera.deviceName.isEmpty {
                            self?.deviceName = camera.deviceName
                        }
                    }
                case .failure(let error):
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }
    
    /// 新規セッション（モニター接続）を監視
    /// Firestoreスナップショットリスナーは初回で現在のwaitingセッションを返すため、observeNewSessionsのみで十分
    private func startObservingSessions(cameraId: String) {
        let registration = self.registration
        sessionListener = signalingService.observeNewSessions(cameraId: cameraId) { [weak self] result in
            Task { @MainActor in
                guard let self, self.registration == registration else { return }
                switch result {
                case .success(let sessions):
                    for session in sessions {
                        guard self.registration == registration else { return }
                        await self.handleNewSession(session, cameraId: cameraId)
                    }
                case .failure(let error):
                    print("セッション監視エラー: \(error.localizedDescription)")
                }
            }
        }
    }
    
    /// 新しいセッション（モニター接続要求）を処理
    private func handleNewSession(_ session: SessionModel, cameraId: String) async {
        guard self.cameraId == cameraId,
              regeneratingCameraId != cameraId,
              !revokingMonitorIds.contains(session.monitorUserId),
              let sessionId = session.id,
              incomingSessions[sessionId] == nil,
              let offerDict = session.offer,
              let offer = RTCSessionDescription.from(dict: offerDict) else {
            return
        }
        
        // 重複処理を防止
        guard !processedSessionIds.contains(sessionId) else {
            return
        }
        processedSessionIds.insert(sessionId)
        incomingSessions[sessionId] = session
        defer { incomingSessions.removeValue(forKey: sessionId) }
        
        let olderSessions = connectedMonitors.filter {
            $0.isOlderSession(than: sessionId, monitorUserId: session.monitorUserId, monitorDeviceId: session.monitorDeviceId)
        }
        closeMonitorSessions(ids: Set(olderSessions.map(\.id)), cameraId: cameraId, stopsCaptureWhenEmpty: false)

        do {
            // カメラが停止中（省電力）の場合は再起動
            if !CameraCaptureService.shared.isRunning {
                try await CameraCaptureService.shared.startCapture()
                await care.captureStateChanged()
                let preset: AVCaptureSession.Preset = currentQuality == .p1080p ? .hd1920x1080 : .hd1280x720
                let frameRate: Int32 = 30
                CameraCaptureService.shared.updateQuality(preset: preset, frameRate: frameRate)
                WebRTCService.shared.updateVideoEncodingForAllSessions(for1080p: currentQuality == .p1080p)
            }
            
            guard processedSessionIds.contains(sessionId) else { return }

            // 表示名を取得（セッションから取得、なければデバイス名を使用）
            let displayName = session.displayName ?? session.monitorDeviceName
            
            // WebRTCでOfferを処理してAnswerを生成
            try await webRTCService.handleIncomingSession(sessionId: sessionId, offer: offer, monitorUserId: session.monitorUserId)
            
            guard processedSessionIds.contains(sessionId) else {
                webRTCService.closeSession(sessionId: sessionId)
                return
            }

            // モニター側からのICE Candidatesを監視（カメラ側）
            let listener = signalingService.observeICECandidates(
                cameraId: cameraId,
                sessionId: sessionId
            ) { [weak self] result in
                Task { @MainActor in
                    switch result {
                    case .success(let candidates):
                        let monitorCandidates = candidates.filter { $0.sender == .monitor }
                        #if DEBUG
                        print("Camera: モニターICE候補受信 - モニター側:\(monitorCandidates.count)件")
                        for c in monitorCandidates {
                            print("Camera: 候補内容 - \(String(c.candidate.prefix(120)))")
                        }
                        #endif
                        
                        for candidateModel in monitorCandidates {
                            guard let iceCandidate = RTCIceCandidate.from(dict: [
                                "candidate": candidateModel.candidate,
                                "sdpMid": candidateModel.sdpMid as Any,
                                "sdpMLineIndex": candidateModel.sdpMLineIndex ?? 0
                            ]) else {
                                continue
                            }
                            
                            // 同期版addICECandidate（async/awaitデッドロック回避）
                            self?.webRTCService.addICECandidate(sessionId: sessionId, candidate: iceCandidate)
                        }
                    case .failure(let error):
                        print("セッションICE候補監視エラー: \(error.localizedDescription)")
                    }
                }
            }
            iceCandidateListeners[sessionId] = listener
            
            // 接続モニター情報を追加
            let isAudioEnabled = session.isAudioEnabled ?? false
            if isAudioEnabled {
                audioAllowedUserIds.insert(session.monitorUserId)
            }
            let monitorInfo = ConnectedMonitorInfo(
                id: sessionId,
                monitorUserId: session.monitorUserId,
                monitorDeviceId: session.monitorDeviceId,
                displayName: displayName,
                deviceName: session.monitorDeviceName,
                isAudioEnabled: isAudioEnabled
            )
            connectedMonitors.append(monitorInfo)
            // カメラ役の端末は別室に置かれ画面も消灯しているため、レビュー依頼は出さず記録のみ行う。
            UserEngagementStore.shared.registerSuccessfulConnectionEvent(allowReviewPrompt: false)
            
            webRTCService.setAudioEnabled(sessionId: sessionId, enabled: isAudioEnabled)
            
            // Firestore と WebRTC の状態を揃える（モニター側が先に ON にしていた場合など）
            if isAudioEnabled {
                try await signalingService.updateAudioEnabled(
                    cameraId: cameraId,
                    sessionId: sessionId,
                    enabled: true
                )
            }
            
            // 接続モニター数を更新（connectedMonitors.countを使用して同期を保つ）
            // 値が変わった場合のみFirestoreを更新（読み書きを最小限に）
            let newCount = connectedMonitors.count
            if connectedMonitorCount != newCount {
                connectedMonitorCount = newCount
                try await cameraService.updateConnectedMonitorCount(cameraId: cameraId, count: newCount)
            }
            
            // 帯域幅監視が品質を自動調整するため、ここでは調整しない
            
        } catch {
            print("セッション処理エラー: \(error.localizedDescription)")
            // エラーの場合は再処理できるようにする
            processedSessionIds.remove(sessionId)
            
            // エラー時はconnectedMonitorsに追加しない（接続台数が増えないようにする）
            // セッションはFirestoreに残るが、statusはwaitingのままなので問題ない
        }
    }
    
    /// 接続済みセッションの監視（切断検知用）
    /// 切断検知は webRTCService(_:didChangeState:for:) に委ねる
    private func startObservingConnectedSessions(cameraId: String) {
        let registration = self.registration
        connectedSessionListener = signalingService.observeConnectedSessions(cameraId: cameraId) { [weak self] result in
            Task { @MainActor in
                guard self?.registration == registration, registration != nil else { return }
                switch result {
                case .success(let sessions):
                    // 現在のconnectedMonitorsと比較して、削除されたセッションを検知
                    let currentSessionIds = Set(self?.connectedMonitors.map { $0.id } ?? [])
                    let firestoreSessionIds = Set(sessions.map { $0.id ?? "" }.filter { !$0.isEmpty })
                    
                    // 削除されたセッション（Firestoreに存在しない）
                    let removedSessionIds = currentSessionIds.subtracting(firestoreSessionIds)
                    
                    self?.closeMonitorSessions(ids: removedSessionIds, cameraId: cameraId, deleteFromFirestore: false)
                    
                    // モニター側からの音声 ON/OFF を Firestore 経由で反映
                    for session in sessions {
                        guard let sessionId = session.id,
                              let index = self?.connectedMonitors.firstIndex(where: { $0.id == sessionId }) else {
                            continue
                        }
                        self?.handleRestartOfferIfNeeded(session, sessionId: sessionId, cameraId: cameraId)
                        let enabled = session.isAudioEnabled ?? false
                        let userId = self!.connectedMonitors[index].monitorUserId
                        let previous = self!.connectedMonitors[index].isAudioEnabled
                        guard previous != enabled else { continue }
                        
                        self!.connectedMonitors[index].isAudioEnabled = enabled
                        if enabled {
                            self!.audioAllowedUserIds.insert(userId)
                        } else {
                            self!.audioAllowedUserIds.remove(userId)
                        }
                        self!.webRTCService.setAudioEnabled(sessionId: sessionId, enabled: enabled)
                    }
                case .failure(let error):
                    print("接続済みセッション監視エラー: \(error.localizedDescription)")
                }
            }
        }
    }
    
    private func handleRestartOfferIfNeeded(_ session: SessionModel, sessionId: String, cameraId: String) {
        guard let generation = session.restartGeneration,
              let offerData = session.restartOffer,
              let offer = RTCSessionDescription.from(dict: offerData),
              offer.type == .offer else { return }
        if let processedGeneration = processedRestartGenerations[sessionId], processedGeneration >= generation {
            return
        }

        // 監視の通知が重なっても同じOfferを処理しない
        processedRestartGenerations[sessionId] = generation
        Task { @MainActor in
            do {
                let answer = try await self.webRTCService.handleRestartOffer(sessionId: sessionId, offer: offer)
                guard self.processedRestartGenerations[sessionId] == generation else { return }
                try await self.signalingService.setRestartAnswer(
                    cameraId: cameraId, sessionId: sessionId, answer: answer.toDict(), generation: generation
                )
            } catch {
                print("ICE再起動のOffer処理エラー: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Quality Adjustment
    
    /// 帯域幅指標を集計
    // MARK: - Bandwidth Monitoring
    
    /// 帯域幅監視タスクを開始
    private func startBandwidthMonitoring() {
        stopBandwidthMonitoring()  // 既存のタスクがあれば停止
        
        bandwidthMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.updateQualityBasedOnBandwidth()
                try? await Task.sleep(nanoseconds: UInt64((self?.statsUpdateInterval ?? 3.0) * 1_000_000_000))
            }
        }
    }
    
    /// 帯域幅監視タスクを停止
    private func stopBandwidthMonitoring() {
        bandwidthMonitorTask?.cancel()
        bandwidthMonitorTask = nil
    }
    
    /// 帯域幅に基づいて品質を更新
    private func updateQualityBasedOnBandwidth() async {
        // ゴーストクライアントをクリーンアップ（切断/失敗/クローズ状態で残っているPeerConnection）
        let closedGhostIds = webRTCService.closeGhostClients()
        if let cameraId {
            closeMonitorSessions(ids: Set(closedGhostIds), cameraId: cameraId)
        }

        // 接続台数が0の場合は前回の品質を維持（接続確立前は品質変更しない）
        guard connectedMonitorCount > 0 else {
            return
        }
        
        let stats = await webRTCService.getAllSessionStats()
        
        // 統計情報が取得できない場合（接続確立前など）は前回の品質を維持
        guard !stats.isEmpty else {
            return
        }
        
        // 全セッションの統計情報から帯域幅指標を集計
        let reports = stats.values.map { report in
            report.statistics.mapValues { VideoStatistic(type: $0.type, values: $0.values) }
        }
        let metrics = VideoQualityPolicy.aggregateBandwidthMetrics(from: reports)
        
        // デバッグログ（開発時のみ）
        #if DEBUG
        print("BandwidthMetrics: availableBitrate=\(metrics.availableBitrate / 1_000_000)Mbps, packetLoss=\(metrics.averagePacketLossRate * 100)%, rtt=\(metrics.averageRtt)ms, frameRate=\(String(format: "%.1f", metrics.averageFrameRate))fps, sessions=\(metrics.sessionCount), monitorCount=\(connectedMonitorCount)")
        #endif
        
        // 品質判定
        let targetQuality = VideoQualityPolicy.determineQuality(
            bandwidthMetrics: metrics,
            monitorCount: connectedMonitorCount,
            currentQuality: currentQuality
        )
        
        // 品質切り替えの頻度抑制: 連続して同じ判定が複数回出た場合のみ切り替え
        if targetQuality == consecutiveQualityDecision.quality {
            consecutiveQualityDecision.count += 1
        } else {
            consecutiveQualityDecision = (targetQuality, 1)
        }
        
        // 品質が変更された場合、かつ連続判定回数が閾値を超えた場合のみ更新
        if targetQuality != currentQuality && consecutiveQualityDecision.count >= qualityChangeThreshold {
            #if DEBUG
            print("Quality change: \(currentQuality) -> \(targetQuality) (consecutive: \(consecutiveQualityDecision.count))")
            #endif
            await applyQuality(targetQuality)
            currentQuality = targetQuality
            // 切り替え後はカウントをリセット
            consecutiveQualityDecision = (targetQuality, 0)
        }
        
        // 1080pを維持しつつ、フレームレートを24fps以上に保つ
        let is1080p = currentQuality == .p1080p
        
        if is1080p {
            // 1080pの場合
            if metrics.averageFrameRate < 24.0 {
                // フレームレートが24fps未満の場合、まずビットレートを調整してフレームレートを回復を試みる
                webRTCService.adjustBitrateForFrameRate(for1080p: true, currentFrameRate: metrics.averageFrameRate)
                
                // それでもフレームレートが低い場合はバランス型に切り替え（解像度を下げてフレームレートを回復）
                if metrics.averageFrameRate < 15.0 {
                    webRTCService.updateVideoEncodingBasedOnFrameRate(for1080p: true, currentFrameRate: metrics.averageFrameRate)
                    #if DEBUG
                    print("Frame rate too low (\(String(format: "%.1f", metrics.averageFrameRate))fps), switching to balanced degradation preference")
                    #endif
                } else {
                    // 20-24fpsの場合は解像度優先を維持（ビットレート調整のみ）
                    webRTCService.updateVideoEncodingForAllSessions(for1080p: true, preferResolution: true)
                    #if DEBUG
                    print("Frame rate low (\(String(format: "%.1f", metrics.averageFrameRate))fps), adjusting bitrate while maintaining resolution")
                    #endif
                }
            } else {
                // フレームレートが24fps以上の場合は解像度優先を維持
                webRTCService.updateVideoEncodingForAllSessions(for1080p: true, preferResolution: true)
            }
        } else {
            // 720pの場合も解像度優先を維持
            webRTCService.updateVideoEncodingForAllSessions(for1080p: false, preferResolution: true)
        }
    }
    
    /// 品質を適用
    private func applyQuality(_ quality: VideoQuality) async {
        let is1080p = quality == .p1080p
        let preset: AVCaptureSession.Preset = is1080p ? .hd1920x1080 : .hd1280x720
        let frameRate: Int32 = 30
        
        CameraCaptureService.shared.updateQuality(preset: preset, frameRate: frameRate)
        // 解像度を優先（デフォルト）
        webRTCService.updateVideoEncodingForAllSessions(for1080p: is1080p, preferResolution: true)
    }
    
    // MARK: - Status Updates
    
    /// カメラの状態を更新
    func updateStatus(isOnline: Bool, batteryLevel: Int?) async {
        guard let cameraId = cameraId else { return }
        
        do {
            try await cameraService.updateCameraStatus(
                cameraId: cameraId,
                isOnline: isOnline,
                batteryLevel: batteryLevel
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    
    /// ペアリングコードを再生成（未接続状態でも可能）
    func regeneratePairingCode() async {
        guard let cameraId, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        regeneratingCameraId = cameraId
        defer {
            regeneratingCameraId = nil
            isLoading = false
        }

        let sessionIds = processedSessionIds.union(connectedMonitors.map(\.id)).union(incomingSessions.keys)
        closeMonitorSessions(ids: sessionIds, cameraId: cameraId)
        do {
            let newCode = try await MonitorLinkService.shared.regeneratePairingCode(cameraId: cameraId)
            guard self.cameraId == cameraId else { return }
            pairingCode = newCode
            pairedMonitors.removeAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadPairedMonitors() async throws {
        guard let cameraId else { return }
        let monitors = try await MonitorLinkService.shared.listCameraMonitors(cameraId: cameraId)
        guard self.cameraId == cameraId else { return }
        pairedMonitors = monitors
    }

    func revokeMonitor(_ monitor: PairedMonitor) async throws {
        guard let cameraId else { return }
        guard revokingMonitorIds.insert(monitor.id).inserted else { return }
        defer { revokingMonitorIds.remove(monitor.id) }

        closeMonitorSessions(ids: monitorSessionIds(for: monitor.id), cameraId: cameraId)
        let code = try await MonitorLinkService.shared.revokeMonitor(cameraId: cameraId, monitorUserId: monitor.id)
        guard self.cameraId == cameraId else { return }
        pairingCode = code
        pairedMonitors.removeAll { $0.id == monitor.id }
    }

    private func monitorSessionIds(for userId: String) -> Set<String> {
        let connectedIds = connectedMonitors.filter { $0.monitorUserId == userId }.map(\.id)
        let incomingIds = incomingSessions.filter { $0.value.monitorUserId == userId }.keys
        return Set(connectedIds).union(incomingIds)
    }

    private func closeMonitorSessions(
        ids: Set<String>,
        cameraId: String,
        deleteFromFirestore: Bool = true,
        stopsCaptureWhenEmpty: Bool = true
    ) {
        guard !ids.isEmpty else { return }
        for id in ids {
            iceCandidateListeners.removeValue(forKey: id)?.remove()
            webRTCService.closeSession(sessionId: id)
            processedSessionIds.remove(id)
            processedRestartGenerations.removeValue(forKey: id)
        }
        connectedMonitors.removeAll { ids.contains($0.id) }

        let count = connectedMonitors.count
        if connectedMonitorCount != count {
            connectedMonitorCount = count
            Task.detached {
                try? await CameraFirestoreService.shared.updateConnectedMonitorCount(cameraId: cameraId, count: count)
            }
            // つなぎ直しでは直後に同じ端末が接続するので、撮影を止めない（止めると新しい接続の映像が出ない）
            if count == 0 && stopsCaptureWhenEmpty {
                CameraCaptureService.shared.stopCapture()
                Task { await self.care.captureStateChanged() }
                playDisconnectionSound()
            }
        }

        if deleteFromFirestore {
            for id in ids {
                Task.detached {
                    try? await SignalingService.shared.updateSessionStatus(cameraId: cameraId, sessionId: id, status: .disconnected)
                    try? await SignalingService.shared.deleteSession(cameraId: cameraId, sessionId: id)
                }
            }
        }
    }

    /// カメラのデバイス名を更新（未接続状態でも可能）
    func updateDeviceName(_ newName: String) async {
        guard let cameraId = cameraId else {
            return
        }
        guard !newName.isEmpty else {
            return
        }
        
        deviceName = newName
        
        do {
            // Firestoreのカメラドキュメントを更新
            try await cameraService.updateDeviceName(cameraId: cameraId, deviceName: newName)
            
        } catch {
            errorMessage = "カメラ名の更新に失敗しました: \(error.localizedDescription)"
        }
    }
    
    // MARK: - Battery Monitoring
    
    private var lastReportedBatteryLevel: Int? = nil
    private let batteryChangeThreshold: Int = 5
    
    private func setupBatteryMonitoring() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        
        batteryObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.batteryLevelDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.care.cameraId != nil,
                      let currentLevel = self.currentBatteryLevel() else { return }
                let batteryChanged = self.lastReportedBatteryLevel.map {
                    abs($0 - currentLevel) >= self.batteryChangeThreshold ||
                        ($0 <= 20) != (currentLevel <= 20)
                } ?? true
                if batteryChanged {
                    self.lastReportedBatteryLevel = currentLevel
                    await self.updateStatus(isOnline: true, batteryLevel: currentLevel)
                }
            }
        }
    }

    private func currentBatteryLevel() -> Int? {
        let level = UIDevice.current.batteryLevel
        return level >= 0 ? Int(level * 100) : nil
    }

    // MARK: - Cleanup
    
    func stopCamera() {
        registration = nil
        isLoading = false
        let careWasActive = care.cameraId != nil
        care.stop()
        isTorchOn = false
        soundscape = nil
        if let batteryObserver {
            NotificationCenter.default.removeObserver(batteryObserver)
            self.batteryObserver = nil
        }

        // 帯域幅監視を停止
        stopBandwidthMonitoring()
        
        // WebRTC接続を終了
        webRTCService.closeAllSessions()
        processedRestartGenerations.removeAll()
        
        // バックグラウンドオーディオを停止
        backgroundAudioService.stopForCameraMode()
        
        // カメラキャプチャを停止
        CameraCaptureService.shared.stopCapture()
        
        // ICE候補リスナーを停止
        for (_, listener) in iceCandidateListeners {
            listener.remove()
        }
        iceCandidateListeners.removeAll()
        
        // Firestoreリスナーを停止
        if let cameraId = cameraId {
            cameraService.stopObservingCamera(cameraId: cameraId)
        }
        cameraListener?.remove()
        cameraListener = nil
        sessionListener?.remove()
        sessionListener = nil
        connectedSessionListener?.remove()
        connectedSessionListener = nil
        
        // 接続モニター情報をクリア
        connectedMonitors.removeAll()
        connectedMonitorCount = 0
        
        // オフライン状態に更新
        if let cameraId {
            Task {
                guard registration == nil else { return }
                do {
                    if careWasActive {
                        try await cameraService.markCareCameraOffline(cameraId: cameraId)
                    } else {
                        try await cameraService.updateCameraStatus(cameraId: cameraId, isOnline: false, batteryLevel: nil)
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
    
    deinit {
        cameraListener?.remove()
        sessionListener?.remove()
        connectedSessionListener?.remove()
        
        if let observer = batteryObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        
        signalingService.stopAllObservers()
    }
}

// MARK: - WebRTCServiceDelegate

extension CameraViewModel: WebRTCServiceDelegate {
    nonisolated func webRTCService(_ service: WebRTCService, didChangeState state: WebRTCConnectionState, for sessionId: String) {
        Task { @MainActor in
            switch state {
            case .connected:
                // 接続が確立した時に音声を再生
                playConnectionSound()
                
            case .disconnected, .failed:
                print("WebRTC: ICEの復旧を待機 - \(sessionId)")

            case .closed:
                guard let cameraId else { return }
                closeMonitorSessions(ids: [sessionId], cameraId: cameraId)
            default:
                break
            }
        }
    }
    
    nonisolated func webRTCService(_ service: WebRTCService, didReceiveRemoteVideoTrack track: RTCVideoTrack, for sessionId: String) {
        // カメラ側では使用しない
    }
    
    nonisolated func webRTCService(_ service: WebRTCService, didGenerateICECandidate candidate: RTCIceCandidate, for sessionId: String) {
        Task { @MainActor in
            #if DEBUG
            print("Camera: ICE候補生成・送信 - \(candidate.sdp.prefix(100))")
            #endif
            guard let cameraId = self.cameraId, self.processedSessionIds.contains(sessionId) else { return }
            
            do {
                try await self.signalingService.addICECandidate(
                    cameraId: cameraId,
                    sessionId: sessionId,
                    candidate: candidate.sdp,
                    sdpMid: candidate.sdpMid,
                    sdpMLineIndex: candidate.sdpMLineIndex,
                    sender: .camera
                )
            } catch {
                print("ICE Candidate送信エラー: \(error.localizedDescription)")
            }
        }
    }
    
    nonisolated func webRTCService(_ service: WebRTCService, didGenerateAnswer sdp: RTCSessionDescription, for sessionId: String) {
        Task { @MainActor in
            guard let cameraId = self.cameraId, self.processedSessionIds.contains(sessionId) else { return }
            
            do {
                try await self.signalingService.setAnswer(
                    cameraId: cameraId,
                    sessionId: sessionId,
                    answer: sdp.toDict()
                )
            } catch {
                print("Answer送信エラー: \(error.localizedDescription)")
            }
        }
    }
    
    nonisolated func webRTCService(_ service: WebRTCService, didGenerateOffer sdp: RTCSessionDescription, for sessionId: String) {
        // カメラ側では使用しない（モニター側のみ）
    }
    
    nonisolated func webRTCService(_ service: WebRTCService, didReceiveRemoteAudioTrack track: RTCAudioTrack, for sessionId: String) {
        // カメラ側では使用しない（モニター側のみ）
    }
    
    // MARK: - Sound Effects
    
    /// 接続時の音声を再生（ピンポーン）
    private func playConnectionSound() {
        // カスタム音声ファイル「ピンポーン」を再生
        if let soundURL = Bundle.main.url(forResource: "connection_sound", withExtension: "caf") {
            var soundID: SystemSoundID = 0
            AudioServicesCreateSystemSoundID(soundURL as CFURL, &soundID)
            AudioServicesPlaySystemSound(soundID)
        } else {
            // 音声ファイルが見つからない場合はシステムサウンドを使用
            // 接続時: 着信音（上昇する音）
            AudioServicesPlaySystemSound(1005) // kSystemSoundID_NewMail
        }
    }
    
    /// 切断時の音声を再生（ポーン）- カメラ停止時のみ呼び出す。スピーカー出力を保証
    private func playDisconnectionSound() {
        if let soundURL = Bundle.main.url(forResource: "disconnection_sound", withExtension: "caf"),
           let player = try? AVAudioPlayer(contentsOf: soundURL) {
            try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.speaker)
            player.volume = 1.0
            player.play()
        } else {
            // 音声ファイルが見つからない場合はシステムサウンドを使用
            AudioServicesPlaySystemSound(1007) // kSystemSoundID_MailReceived
        }
    }
    
    // MARK: - Audio Control
    
    /// 特定ユーザーの音声を有効/無効にする（カメラ設定から。Firestore 経由でモニター側にも反映）
    func toggleAudioForUser(userId: String, enabled: Bool) {
        // audioAllowedUserIdsを更新
        if enabled {
            audioAllowedUserIds.insert(userId)
        } else {
            audioAllowedUserIds.remove(userId)
        }
        
        // 該当ユーザーの全セッションに対して音声を制御
        webRTCService.setAudioEnabledForUser(userId: userId, enabled: enabled)
        
        // Firestoreのセッションドキュメントも更新（モニター側に通知）
        guard let cameraId = cameraId else { return }
        Task {
            for monitor in connectedMonitors where monitor.monitorUserId == userId {
                do {
                    try await signalingService.updateAudioEnabled(
                        cameraId: cameraId,
                        sessionId: monitor.id,
                        enabled: enabled
                    )
                } catch {
                    print("音声設定の更新に失敗しました: \(error.localizedDescription)")
                }
            }
        }
        
        // connectedMonitorsの該当ユーザーのisAudioEnabledを更新
        for index in connectedMonitors.indices {
            if connectedMonitors[index].monitorUserId == userId {
                connectedMonitors[index].isAudioEnabled = enabled
            }
        }
    }
}
