import Foundation
import FirebaseFirestore

final class CareEventService {
    static let shared = CareEventService()

    private func collection(_ cameraId: String) -> CollectionReference {
        FirestoreService.shared.db.collection("cameras").document(cameraId).collection("events")
    }

    func add(kind: CareSoundKind, occurredAt: Date, cameraId: String) async throws {
        try await collection(cameraId).document().setData([
            "kind": kind.rawValue, "occurredAt": Timestamp(date: occurredAt),
            "createdAt": FieldValue.serverTimestamp()
        ])
    }

    func observeLatest(cameraId: String, onChange: @escaping (CareEvent?) -> Void) -> ListenerRegistration {
        collection(cameraId).order(by: "occurredAt", descending: true)
            .whereField("kind", in: CareSoundKind.allCases.map { $0.rawValue })
            .limit(to: 1).addSnapshotListener { snapshot, error in
                if let error { print("音の記録の監視エラー: \(error)") }
                guard let snapshot else { return }
                onChange(snapshot.documents.compactMap { self.decode($0, cameraId: cameraId) }.first)
            }
    }

    func fetch(cameraId: String, before: Date?, limit: Int) async throws -> [CareEvent] {
        guard limit > 0 else { return [] }
        var query = collection(cameraId).order(by: "occurredAt", descending: true)
            .whereField("kind", in: CareSoundKind.allCases.map { $0.rawValue })
        if let before {
            query = query.start(after: [Timestamp(date: before)])
        }
        let snapshot = try await query.limit(to: limit).getDocuments()
        return snapshot.documents.compactMap { decode($0, cameraId: cameraId) }
    }

    private func decode(_ document: QueryDocumentSnapshot, cameraId: String) -> CareEvent? {
        let data = document.data()
        guard let rawKind = data["kind"] as? String, let kind = CareSoundKind(rawValue: rawKind),
              let occurredAt = data["occurredAt"] as? Timestamp else { return nil }
        return CareEvent(id: document.documentID, cameraId: cameraId, kind: kind,
                         occurredAt: occurredAt.dateValue())
    }
}
