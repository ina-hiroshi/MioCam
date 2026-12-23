//
//  MonitorViewModel.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import Foundation
import Combine
import FirebaseFirestore

/// モニター側の状態を管理するViewModel
@MainActor
class MonitorViewModel: ObservableObject {
    @Published var pairedCameras: [MonitorLinkModel] = []
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var cameraStatuses: [String: CameraModel] = [:]
    
    @Published private(set) var latestEvents: [String: CareEvent] = [:]
    @Published private(set) var records: [CareEvent] = []
    @Published private(set) var hasMoreRecords = true
    @Published private(set) var soundAlertsEnabled = UserDefaults.standard.object(forKey: "monitorSoundAlerts") as? Bool ?? true

    private var eventListeners: [String: ListenerRegistration] = [:]
    private var observationID = UUID()
    private var monitorUserId: String?
    private var recordRequestID = UUID()
    private var isLoadingRecords = false
    private let recordsPageSize = 20

    nonisolated static func mergeRecords(_ batches: [[CareEvent]]) -> [CareEvent] {
        var seen: [String: Set<String>] = [:]
        return batches.flatMap { $0 }.sorted { left, right in
            if left.occurredAt != right.occurredAt { return left.occurredAt > right.occurredAt }
            if left.cameraId != right.cameraId { return left.cameraId < right.cameraId }
            return left.id < right.id
        }.filter { seen[$0.cameraId, default: []].insert($0.id).inserted }
    }

    func loadRecords() async {
        resetRecords()
        await loadMoreRecords()
    }

    func loadMoreRecords() async {
        guard hasMoreRecords, !isLoadingRecords else { return }
        isLoadingRecords = true
        let requestID = recordRequestID
        defer { if recordRequestID == requestID { isLoadingRecords = false } }
        let cameraIDs = Set(pairedCameras.map(\.cameraId))
        let before = records.last?.occurredAt
        let limit = recordsPageSize + 1
        do {
            let batches = try await withThrowingTaskGroup(of: [CareEvent].self) { group in
                for cameraID in cameraIDs {
                    group.addTask {
                        var fetchLimit = limit
                        while true {
                            try Task.checkCancellation()
                            let batch = try await CareEventService.shared.fetch(cameraId: cameraID, before: before, limit: fetchLimit)
                            guard batch.count == fetchLimit,
                                  batch.last?.occurredAt == batch[limit - 2].occurredAt else { return batch }
                            // 日付カーソルで同時刻の記録を飛ばさないため、境界の続きも取得する。
                            fetchLimit += limit
                        }
                    }
                }
                var batches: [[CareEvent]] = []
                for try await batch in group { batches.append(batch) }
                return batches
            }
            guard recordRequestID == requestID, !Task.isCancelled else { return }
            let merged = Self.mergeRecords(batches)
            // 日付だけのカーソルで取りこぼさないよう、末尾と同時刻の取得済み記録も表示する。
            let boundary = merged.prefix(recordsPageSize).last?.occurredAt
            let page = merged.prefix { event in
                guard let boundary else { return false }
                return event.occurredAt >= boundary
            }
            errorMessage = nil
            records = Self.mergeRecords([records, Array(page)])
            hasMoreRecords = merged.count > page.count || batches.contains { $0.count >= limit }
        } catch {
            guard recordRequestID == requestID, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func resetRecords() {
        recordRequestID = UUID()
        isLoadingRecords = false
        records = []
        hasMoreRecords = true
    }

    func setSoundAlerts(_ enabled: Bool) async {
        soundAlertsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "monitorSoundAlerts")
        if let monitorUserId = monitorUserId ?? AuthenticationService.shared.currentUser?.uid {
            await PushNotificationService.shared.registerMonitorDevice(userId: monitorUserId, soundAlerts: enabled)
        }
    }

    private let monitorLinkService = MonitorLinkService.shared
    private let signalingService = SignalingService.shared
    private var monitorLinkListener: ListenerRegistration?
    private var cameraListeners: [String: ListenerRegistration] = [:]
    
    /// ペアリング済みカメラ一覧を取得
    func loadPairedCameras(monitorUserId: String) async {
        isLoading = true
        errorMessage = nil
        
        do {
            pairedCameras = try await monitorLinkService.getPairedCameras(monitorUserId: monitorUserId)
        } catch {
            errorMessage = error.localizedDescription
        }
        
        isLoading = false
    }
    
    /// ペアリング済みカメラ一覧をリアルタイム監視開始
    func startObservingPairedCameras(monitorUserId: String) {
        stopObservingPairedCameras()
        self.monitorUserId = monitorUserId
        let observationID = self.observationID
        Task { [weak self] in
            guard let self, self.observationID == observationID, !AuthenticationService.shared.isSigningOut else { return }
            async let registration: Void = PushNotificationService.shared.registerMonitorDevice(
                userId: monitorUserId, soundAlerts: soundAlertsEnabled
            )
            await WidgetSync.shared.enable()
            await registration
        }
        
        monitorLinkListener = monitorLinkService.observePairedCameras(monitorUserId: monitorUserId) { [weak self] result in
            Task { @MainActor in
                guard self?.observationID == observationID else { return }
                switch result {
                case .success(let cameras):
                    let oldCameraIds = Set(self?.cameraListeners.keys.map { $0 } ?? [])
                    let newCameraIds = Set(cameras.map { $0.cameraId })
                    
                    if oldCameraIds != newCameraIds { self?.resetRecords() }
                    self?.pairedCameras = cameras
                    self?.isLoading = false
                    
                    // 追加されたカメラの監視を開始
                    for camera in cameras {
                        if !oldCameraIds.contains(camera.cameraId) {
                            self?.startObservingCamera(cameraId: camera.cameraId)
                        }
                    }
                    
                    // 削除されたカメラの監視を停止
                    for oldCameraId in oldCameraIds {
                        if !newCameraIds.contains(oldCameraId) {
                            self?.stopObservingCamera(cameraId: oldCameraId)
                        }
                    }
                case .failure(let error):
                    self?.errorMessage = error.localizedDescription
                    self?.isLoading = false
                }
            }
        }
        
        // 既存のカメラの監視を開始
        for camera in pairedCameras {
            startObservingCamera(cameraId: camera.cameraId)
        }
    }
    
    /// 個別のカメラの状態を監視開始
    private func startObservingCamera(cameraId: String) {
        // 既に監視中の場合はスキップ
        guard cameraListeners[cameraId] == nil else { return }
        
        let observationID = self.observationID
        eventListeners[cameraId] = CareEventService.shared.observeLatest(cameraId: cameraId) { [weak self] event in
            Task { @MainActor in
                guard let self, self.observationID == observationID, self.eventListeners[cameraId] != nil else { return }
                self.latestEvents[cameraId] = event
            }
        }

        cameraListeners[cameraId] = CameraFirestoreService.shared.observeCamera(
            cameraId: cameraId
        ) { [weak self] result in
            Task { @MainActor in
                guard self?.observationID == observationID, self?.cameraListeners[cameraId] != nil else { return }
                switch result {
                case .success(let camera):
                    if let camera = camera {
                        self?.cameraStatuses[cameraId] = camera
                    } else {
                        self?.cameraStatuses.removeValue(forKey: cameraId)
                    }
                case .failure:
                    break
                }
            }
        }
    }
    
    /// 個別のカメラの監視を停止
    private func stopObservingCamera(cameraId: String) {
        eventListeners.removeValue(forKey: cameraId)?.remove()
        latestEvents.removeValue(forKey: cameraId)
        cameraListeners[cameraId]?.remove()
        cameraListeners.removeValue(forKey: cameraId)
        cameraStatuses.removeValue(forKey: cameraId)
    }
    
    /// ペアリング済みカメラ一覧の監視を停止
    func stopObservingPairedCameras() {
        observationID = UUID()
        monitorUserId = nil
        eventListeners.values.forEach { $0.remove() }
        eventListeners.removeAll()
        latestEvents.removeAll()
        monitorLinkListener?.remove()
        monitorLinkListener = nil
        
        // 全てのカメラ監視を停止
        cameraListeners.values.forEach { $0.remove() }
        cameraListeners.removeAll()
        cameraStatuses.removeAll()
    }
    
    /// QRコードからカメラ情報を取得してペアリング
    /// Cloud Function 経由で pairingCode を検証し、monitorLink を作成
    func pairWithCamera(cameraId: String, pairingCode: String, monitorUserId: String) async throws -> Bool {
        do {
            try await monitorLinkService.verifyPairingAndCreateLink(
                cameraId: cameraId,
                pairingCode: pairingCode,
                monitorUserId: monitorUserId
            )
        } catch {
            let nsError = error as NSError
            if nsError.domain == "FunctionsErrorDomain" {
                throw NSError(domain: "MonitorViewModel", code: -1, userInfo: [NSLocalizedDescriptionKey: nsError.localizedDescription])
            }
            throw error
        }
        
        // ペアリング済みカメラ一覧を再読み込み
        await loadPairedCameras(monitorUserId: monitorUserId)
        
        return true
    }
    
    /// ペアリングを解除
    func unpairCamera(monitorUserId: String, cameraId: String) async {
        isLoading = true
        errorMessage = nil
        
        do {
            try await monitorLinkService.deactivateMonitorLink(monitorUserId: monitorUserId, cameraId: cameraId)
            await loadPairedCameras(monitorUserId: monitorUserId)
        } catch {
            errorMessage = error.localizedDescription
        }
        
        isLoading = false
    }
}
