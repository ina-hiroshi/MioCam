import Foundation
import FirebaseAuth
import FirebaseFirestore

final class CameraControlService {
    static let shared = CameraControlService()

    private func document(_ cameraId: String) -> DocumentReference {
        FirestoreService.shared.db.collection("cameras").document(cameraId)
            .collection("controls").document("current")
    }

    func send(_ control: CameraControl, cameraId: String) async throws {
        guard let uid = Auth.auth().currentUser?.uid else {
            throw NSError(domain: "CameraControlService", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ログインが必要です"])
        }
        try await document(cameraId).setData([
            "facing": control.facing.rawValue, "torch": control.torch,
            "soundscape": control.soundscape.map { $0.rawValue as Any } ?? NSNull(),
            "volume": control.volume.isFinite ? min(1, max(0, control.volume)) : 0.5,
            "requestedBy": uid, "requestedAt": FieldValue.serverTimestamp()
        ])
    }

    func observe(cameraId: String, onChange: @escaping (CameraControl) -> Void) -> ListenerRegistration {
        document(cameraId).addSnapshotListener { snapshot, error in
            if let error { print("カメラ操作の監視エラー: \(error)") }
            guard let data = snapshot?.data(),
                  let rawFacing = data["facing"] as? String,
                  let facing = CameraFacing(rawValue: rawFacing),
                  let torch = data["torch"] as? Bool,
                  let volume = data["volume"] as? Double, volume.isFinite,
                  (0...1).contains(volume) else { return }
            let soundscape = (data["soundscape"] as? String).flatMap(SoundscapeKind.init(rawValue:))
            guard soundscape != nil || data["soundscape"] is NSNull else { return }
            onChange(CameraControl(facing: facing, torch: torch, soundscape: soundscape, volume: volume))
        }
    }

    func clear(cameraId: String) async throws {
        try await document(cameraId).delete()
    }
}
