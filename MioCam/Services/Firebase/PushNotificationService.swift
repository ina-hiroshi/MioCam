//
//  PushNotificationService.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import Foundation
import UIKit
import FirebaseMessaging
import FirebaseFirestore
import UserNotifications

/// プッシュ通知サービス（Firebase Cloud Messaging）
class PushNotificationService: NSObject {
    static let shared = PushNotificationService()
    
    private let db = FirestoreService.shared.db
    private let messaging = Messaging.messaging()
    
    private override init() {
        super.init()
    }
    
    /// プッシュ通知サービスを初期化
    func initialize() {
        UNUserNotificationCenter.current().delegate = self
        messaging.delegate = self

    }

    @MainActor private var registration: (userId: String, soundAlerts: Bool)?
    @MainActor private var registrationID = UUID()

    @MainActor
    func registerMonitorDevice(userId: String, soundAlerts: Bool) async {
        guard AppStoreScreenshotLaunch.current == nil,
              !AuthenticationService.shared.isSigningOut,
              AuthenticationService.shared.currentUser?.uid == userId else { return }
        registration = (userId, soundAlerts)
        let id = UUID()
        registrationID = id
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            guard registrationID == id else { return }
            if granted { UIApplication.shared.registerForRemoteNotifications() }
            let token = try await messaging.token()
            guard registrationID == id else { return }
            await updateMonitorToken(token)
        } catch {
            print("モニター通知の登録に失敗しました: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func updateMonitorToken(_ token: String) async {
        guard let registration, !AuthenticationService.shared.isSigningOut,
              AuthenticationService.shared.currentUser?.uid == registration.userId,
              let document = monitorDocument(userId: registration.userId) else { return }
        do {
            try await document.setData([
                "token": token,
                "soundAlerts": registration.soundAlerts,
                "updatedAt": FieldValue.serverTimestamp()
            ])
        } catch {
            print("モニター通知の更新に失敗しました: \(error.localizedDescription)")
        }
    }

    @MainActor
    func unregisterMonitorDevice(userId: String) async {
        if registration?.userId == userId {
            registration = nil
            registrationID = UUID()
        }
        do {
            try await monitorDocument(userId: userId)?.delete()
        } catch {
            print("モニター通知の登録解除に失敗しました: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func monitorDocument(userId: String) -> DocumentReference? {
        guard let deviceID = UIDevice.current.identifierForVendor?.uuidString else { return nil }
        return db.collection("users").document(userId).collection("devices").document(deviceID)
    }

    /// FCMトークンをカメラドキュメントに保存
    func saveTokenToCamera(cameraId: String) async throws {
        // messaging.token()はStringを返す（Optionalではない）
        let token = try await messaging.token()
        
        try await db.collection("cameras").document(cameraId).updateData([
            "pushToken": token
        ])
    }
}

// MARK: - UNUserNotificationCenterDelegate
extension PushNotificationService: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // フォアグラウンドで通知を受信した場合の処理
        completionHandler([.banner, .sound, .badge])
    }
    
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let cameraId = response.notification.request.content.userInfo["cameraId"] as? String
        Task { @MainActor in
            defer { completionHandler() }
            guard let cameraId, DeepLink.isValidCameraID(cameraId),
                  let url = URL(string: "miocam://camera/\(cameraId)") else { return }
            DeepLinkRouter.shared.open(url)
        }
    }
}

// MARK: - MessagingDelegate
extension PushNotificationService: MessagingDelegate {
    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let fcmToken else { return }
        Task { @MainActor in await updateMonitorToken(fcmToken) }
    }
}
