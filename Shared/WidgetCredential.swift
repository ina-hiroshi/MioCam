import Foundation
import Security

/// アプリとウィジェットが共有キーチェーンでやり取りする値
enum KeychainWidgetCredential {
    static func read() -> String? { SharedKeychainItem.token.read() }
    @discardableResult static func save(_ token: String) -> Bool { SharedKeychainItem.token.save(token) }
    static func delete() { SharedKeychainItem.token.delete() }
}

/// モニターで最後に見たカメラ。カメラを選んでいないウィジェットは、これを表示する
enum LastViewedCamera {
    static func read() -> String? { SharedKeychainItem.lastViewedCamera.read() }
    @discardableResult static func save(_ id: String) -> Bool { SharedKeychainItem.lastViewedCamera.save(id) }
    static func delete() { SharedKeychainItem.lastViewedCamera.delete() }
}

private struct SharedKeychainItem {
    static let token = SharedKeychainItem(account: "widgetSnapshot")
    static let lastViewedCamera = SharedKeychainItem(account: "lastViewedCamera")

    let account: String

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.itoguchi.MioCam.widget",
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "WidgetKeychainGroup") as? String ?? ""
        ]
    }

    func read() -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String) -> Bool {
        let value = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var attributes = query.merging(value) { _, new in new }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
