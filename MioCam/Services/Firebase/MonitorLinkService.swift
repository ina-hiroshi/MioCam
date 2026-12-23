//
//  MonitorLinkService.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import Foundation
import FirebaseFirestore
import FirebaseFunctions

/// モニターリンク（ペアリング記録）のFirestore操作サービス
class MonitorLinkService {
    static let shared = MonitorLinkService()
    
    private let db = FirestoreService.shared.db
    
    private init() {}
    
    /// ペアリング済みカメラ一覧を取得
    func getPairedCameras(monitorUserId: String) async throws -> [MonitorLinkModel] {
        let snapshot = try await db.collection("monitorLinks")
            .whereField("monitorUserId", isEqualTo: monitorUserId)
            .whereField("isActive", isEqualTo: true)
            .order(by: "pairedAt", descending: true)
            .getDocuments()
        
        return snapshot.documents.compactMap { doc in
            try? doc.data(as: MonitorLinkModel.self)
        }
    }
    
    /// ペアリングを解除（isActive: false）
    func deactivateMonitorLink(monitorUserId: String, cameraId: String) async throws {
        let linkId = "\(monitorUserId)_\(cameraId)"
        try await db.collection("monitorLinks").document(linkId).updateData([
            "isActive": false
        ])
    }
    
    /// ペアリングコードを検証し、monitorLink を作成する（Cloud Function 経由）
    /// セキュリティ強化: クライアントが cameras を直接読めないため、サーバー側で検証
    func verifyPairingAndCreateLink(cameraId: String, pairingCode: String, monitorUserId: String) async throws {
        let functions = Functions.functions(region: "asia-northeast1")
        _ = try await functions.httpsCallable("verifyPairingAndCreateLink").call([
            "cameraId": cameraId,
            "pairingCode": pairingCode
        ])
        // 成功時は monitorLink が Function 側で作成済み。失敗時は try で HttpsError が throw される
    }

    private enum ResponseError: LocalizedError {
        case invalidResponse

        var errorDescription: String? { String(localized: "paired_monitors_invalid_response") }
    }

    func listCameraMonitors(cameraId: String) async throws -> [PairedMonitor] {
        let functions = Functions.functions(region: "asia-northeast1")
        let result = try await functions.httpsCallable("listCameraMonitors").call(["cameraId": cameraId])
        guard let data = result.data as? [String: Any],
              let rows = data["monitors"] as? [[String: Any]] else {
            throw ResponseError.invalidResponse
        }
        return try rows.map { row in
            guard let monitor = PairedMonitor(dictionary: row) else { throw ResponseError.invalidResponse }
            return monitor
        }
    }

    func revokeMonitor(cameraId: String, monitorUserId: String) async throws -> String {
        try await callForPairingCode("revokeMonitor", data: [
            "cameraId": cameraId,
            "monitorUserId": monitorUserId
        ])
    }

    func regeneratePairingCode(cameraId: String) async throws -> String {
        try await callForPairingCode("regeneratePairingCode", data: ["cameraId": cameraId])
    }

    private func callForPairingCode(_ name: String, data: [String: String]) async throws -> String {
        let functions = Functions.functions(region: "asia-northeast1")
        let result = try await functions.httpsCallable(name).call(data)
        guard let response = result.data as? [String: Any],
              let code = response["pairingCode"] as? String,
              code.range(of: "^[A-Z0-9]{6}$", options: .regularExpression) == (code.startIndex..<code.endIndex) else {
            throw ResponseError.invalidResponse
        }
        return code
    }

    /// ペアリング済みカメラ一覧をリアルタイム監視
    func observePairedCameras(monitorUserId: String, completion: @escaping (Result<[MonitorLinkModel], Error>) -> Void) -> ListenerRegistration {
        return db.collection("monitorLinks")
            .whereField("monitorUserId", isEqualTo: monitorUserId)
            .whereField("isActive", isEqualTo: true)
            .order(by: "pairedAt", descending: true)
            .addSnapshotListener { snapshot, error in
                if let error = error {
                    completion(.failure(error))
                    return
                }
                
                guard let snapshot = snapshot else {
                    completion(.success([]))
                    return
                }
                
                let cameras = snapshot.documents.compactMap { doc in
                    try? doc.data(as: MonitorLinkModel.self)
                }
                
                completion(.success(cameras))
            }
    }
}
