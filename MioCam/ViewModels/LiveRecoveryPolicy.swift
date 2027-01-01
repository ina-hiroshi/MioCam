import Foundation

/// カメラの状態が届いたときに、止まったライブをどう戻すかを決める
enum LiveRecoveryPolicy {
    enum Action: Equatable {
        case none
        case clearOfflineMessage
        case reconnect
    }

    static func action(isOnline: Bool, isConnected: Bool, isReconnectScheduled: Bool,
                       hasOfflineMessage: Bool, hasStoppedRetrying: Bool) -> Action {
        guard isOnline else { return .none }
        if isConnected || isReconnectScheduled {
            return hasOfflineMessage ? .clearOfflineMessage : .none
        }
        return hasOfflineMessage || hasStoppedRetrying ? .reconnect : .none
    }
}
