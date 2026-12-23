import AppIntents
import CryptoKit
import Foundation
import WidgetKit

struct CameraWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    var cameraID: String? = nil
    var stale = false

    var camera: WidgetCamera? {
        guard let cameraID else { return snapshot?.cameras.first }
        return snapshot?.cameras.first(where: { $0.id == cameraID })
    }

    var unavailableMessageKey: String {
        if snapshot != nil, cameraID != nil, camera == nil { return "reselect_camera" }
        return stale ? "stale" : "connect"
    }

    static func sample(cameraID: String? = nil) -> CameraWidgetEntry {
        let now = Date()
        let date = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: now) ?? now
        return CameraWidgetEntry(date: date, snapshot: .sample(at: date), cameraID: cameraID)
    }
}

private actor WidgetSnapshots {
    static let shared = WidgetSnapshots()

    struct Result {
        let snapshot: WidgetSnapshot?
        var stale = false
    }

    private struct Cache: Codable {
        let credentialHash: Data
        let snapshot: WidgetSnapshot
    }

    private let defaults = UserDefaults.standard
    private let cacheKey = "widgetSnapshot"
    private var pending: (token: String, task: Task<Result, Never>)?

    private func hash(_ token: String) -> Data { Data(SHA256.hash(data: Data(token.utf8))) }

    private func cached(token: String) -> WidgetSnapshot? {
        guard let data = defaults.data(forKey: cacheKey),
              let cache = try? JSONDecoder().decode(Cache.self, from: data),
              cache.credentialHash == hash(token) else { return nil }
        return cache.snapshot
    }

    func cameras() -> [WidgetCamera] {
        guard let token = KeychainWidgetCredential.read() else { return [] }
        return cached(token: token)?.cameras ?? []
    }

    func load() async -> Result {
        guard let token = KeychainWidgetCredential.read() else {
            defaults.removeObject(forKey: cacheKey)
            return Result(snapshot: nil)
        }
        if let pending, pending.token == token { return await pending.task.value }
        let task = Task { await fetch(token: token) }
        pending = (token, task)
        let result = await task.value
        if pending?.token == token { pending = nil }
        return result
    }

    private func fetch(token: String) async -> Result {
        guard let url = URL(string: "https://asia-northeast1-miocam-9bf20.cloudfunctions.net/widgetSnapshot") else {
            return Result(snapshot: nil)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard KeychainWidgetCredential.read() == token else { return Result(snapshot: nil) }
            if let response = response as? HTTPURLResponse {
                if response.statusCode == 401 {
                    defaults.removeObject(forKey: cacheKey)
                    KeychainWidgetCredential.delete()
                    return Result(snapshot: nil)
                }
                if response.statusCode == 200 {
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .millisecondsSince1970
                    let snapshot = try decoder.decode(WidgetSnapshot.self, from: data)
                    let cache = Cache(credentialHash: hash(token), snapshot: snapshot)
                    if let encoded = try? JSONEncoder().encode(cache) { defaults.set(encoded, forKey: cacheKey) }
                    return Result(snapshot: snapshot)
                }
            }
        } catch {
            // 通信失敗時は取得済みの時刻をそのまま使う。
        }
        guard KeychainWidgetCredential.read() == token else { return Result(snapshot: nil) }
        return Result(snapshot: cached(token: token), stale: true)
    }
}

private func cameraTimeline(cameraID: String? = nil) async -> Timeline<CameraWidgetEntry> {
    let result = await WidgetSnapshots.shared.load()
    let now = Date()
    let cameraID = result.snapshot?.cameraID(chosen: cameraID, lastViewed: LastViewedCamera.read()) ?? cameraID
    let entries = (0..<6).map { step in
        CameraWidgetEntry(date: now.addingTimeInterval(Double(step) * 300), snapshot: result.snapshot,
                          cameraID: cameraID, stale: result.stale)
    }
    return Timeline(entries: entries, policy: .after(now.addingTimeInterval(1800)))
}

struct StaticCameraProvider: TimelineProvider {
    func placeholder(in context: Context) -> CameraWidgetEntry { .sample() }

    func getSnapshot(in context: Context, completion: @escaping (CameraWidgetEntry) -> Void) {
        completion(.sample())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CameraWidgetEntry>) -> Void) {
        Task { completion(await cameraTimeline()) }
    }
}

@available(iOS 17.0, *)
struct ConfigurableCamera: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "camera_type"
    static let defaultQuery = CameraQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

@available(iOS 17.0, *)
struct CameraQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ConfigurableCamera] {
        let cameras = await WidgetSnapshots.shared.cameras()
        return identifiers.compactMap { id in
            cameras.first(where: { $0.id == id }).map { ConfigurableCamera(id: $0.id, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [ConfigurableCamera] {
        let cached = await WidgetSnapshots.shared.cameras()
        if !cached.isEmpty { return cached.map { ConfigurableCamera(id: $0.id, name: $0.name) } }
        let result = await WidgetSnapshots.shared.load()
        return (result.snapshot?.cameras ?? []).map { ConfigurableCamera(id: $0.id, name: $0.name) }
    }
}

@available(iOS 17.0, *)
struct ChooseWidgetCamera: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "camera_picker"
    static let description = IntentDescription("camera_picker_description")

    @Parameter(title: "camera_type")
    var camera: ConfigurableCamera?
}

@available(iOS 17.0, *)
struct IntentCameraProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CameraWidgetEntry { .sample() }

    func snapshot(for configuration: ChooseWidgetCamera, in context: Context) async -> CameraWidgetEntry {
        .sample(cameraID: configuration.camera?.id)
    }

    func timeline(for configuration: ChooseWidgetCamera, in context: Context) async -> Timeline<CameraWidgetEntry> {
        await cameraTimeline(cameraID: configuration.camera?.id)
    }
}
