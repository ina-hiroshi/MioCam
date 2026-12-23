import Combine
import Foundation

enum DeepLink: Equatable {
    case camera(String)
    case records

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "miocam", parts.user == nil, parts.password == nil,
              parts.port == nil, parts.query == nil, parts.fragment == nil else { return nil }
        switch parts.host {
        case "records" where parts.percentEncodedPath.isEmpty:
            self = .records
        case "camera":
            let path = parts.percentEncodedPath
            guard path.hasPrefix("/"), let id = String(path.dropFirst()).removingPercentEncoding,
                  Self.isValidCameraID(id) else { return nil }
            self = .camera(id)
        default:
            return nil
        }
    }

    static func isValidCameraID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 1_500 && !id.hasPrefix("__") &&
            id.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) ||
                    (48...57).contains(byte) || byte == 45 || byte == 95
            }
    }
}

@MainActor
final class DeepLinkRouter: ObservableObject {
    static let shared = DeepLinkRouter()
    @Published var pending: DeepLink?

    func open(_ url: URL) {
        if let link = DeepLink(url: url) { pending = link }
    }
}
