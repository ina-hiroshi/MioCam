import FirebaseFunctions
import UIKit
import WidgetKit

@MainActor
final class WidgetSync {
    static let shared = WidgetSync()

    private enum Operation: Equatable { case enable, disable }
    private var pending: (id: UUID, operation: Operation, task: Task<Void, Never>)?

    private init() {}

    func enable() async {
        await enqueue(.enable)
    }

    func disable() async {
        await enqueue(.disable)
    }

    func reload() {
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func enqueue(_ operation: Operation) async {
        if let pending, pending.operation == operation {
            await pending.task.value
            return
        }
        let previous = pending?.task
        let id = UUID()
        let task = Task {
            await previous?.value
            await perform(operation)
        }
        pending = (id, operation, task)
        await task.value
        if pending?.id == id { pending = nil }
    }

    private func perform(_ operation: Operation) async {
        let functions = Functions.functions(region: "asia-northeast1")
        switch operation {
        case .enable:
            guard KeychainWidgetCredential.read() == nil,
                  let deviceID = UIDevice.current.identifierForVendor else { return }
            do {
                let result = try await functions.httpsCallable("issueWidgetToken").call(["deviceId": deviceID.uuidString])
                if let token = (result.data as? [String: Any])?["token"] as? String,
                   KeychainWidgetCredential.save(token) {
                    reload()
                }
            } catch {
                print("ウィジェットのトークンを発行できませんでした")
            }
        case .disable:
            KeychainWidgetCredential.delete()
            reload()
            guard let deviceID = UIDevice.current.identifierForVendor else { return }
            do {
                _ = try await functions.httpsCallable("revokeWidgetToken").call(["deviceId": deviceID.uuidString])
            } catch {
                print("ウィジェットのトークンを失効できませんでした")
            }
        }
    }
}
