//
//  AppDelegate.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import UIKit
import UserNotifications
import FirebaseCore
import FirebaseMessaging
import FirebaseCrashlytics

@MainActor
class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        // Firebase初期化（AppDelegateで実施 - MioCamApp.initから移動）
        FirebaseApp.configure()
        
        // Crashlytics初期化
        Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(true)
        
        // 認証サービス初期化（Firebase初期化後に実施、同期的に実行してauthStateListenerを確実に設定）
        AuthenticationService.shared.setup()
        
        // プッシュ通知・広告はスクリーンショット撮影時は初期化しない（システムダイアログ回避）
        if AppStoreScreenshotLaunch.current == nil {
            PushNotificationService.shared.initialize()
            ConsentService.shared.startConsentAndAdsFlowIfNeeded()
        }
        
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.allowed
    }
    
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard let aps = userInfo["aps"] as? [String: Any],
              aps["content-available"] as? Int == 1 else {
            completionHandler(.noData)
            return
        }
        WidgetSync.shared.reload()
        completionHandler(.newData)
    }

    // APNsトークン取得成功時
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Messaging.messaging().apnsToken = deviceToken
    }
    
    // APNsトークン取得失敗時
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Failed to register for remote notifications: \(error)")
    }
}

@MainActor
enum OrientationLock {
    private(set) static var allowed: UIInterfaceOrientationMask = .portrait

    static func setLive(_ live: Bool) {
        allowed = live ? [.portrait, .landscapeLeft, .landscapeRight] : .portrait
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
        where scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive {
            var controller = scene.windows.first(where: \.isKeyWindow)?.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
            if !live {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
                    print("画面を縦向きに戻せませんでした: \(error.localizedDescription)")
                }
            }
        }
    }
}
