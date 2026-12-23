import Foundation
import CoreFoundation

struct PairedMonitor: Identifiable, Equatable {
    let monitorUserId: String
    let displayName: String?
    let pairedAt: Date?

    var id: String { monitorUserId }

    init?(dictionary: [String: Any]) {
        guard let userId = dictionary["monitorUserId"] as? String, !userId.isEmpty,
              let name = dictionary["displayName"],
              let timestamp = dictionary["pairedAt"] else { return nil }

        if let name = name as? String {
            displayName = name
        } else if name is NSNull {
            displayName = nil
        } else {
            return nil
        }

        if let milliseconds = timestamp as? NSNumber,
           CFGetTypeID(milliseconds) != CFBooleanGetTypeID(),
           milliseconds.doubleValue.isFinite {
            pairedAt = Date(timeIntervalSince1970: milliseconds.doubleValue / 1_000)
        } else if timestamp is NSNull {
            pairedAt = nil
        } else {
            return nil
        }
        monitorUserId = userId
    }
}
