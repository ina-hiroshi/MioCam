//
//  AppStoreScreenshotLaunch.swift
//  MioCam
//
//  App Store スクリーンショット撮影用（シミュレータ起動引数）
//

import SwiftUI

/// 起動引数 `-AppStoreScreenshot <id>` で表示する画面（App Store モックアップ順）
enum AppStoreScreenshot: String, CaseIterable {
    case liveNursery = "live_nursery"
    case liveLivingroom = "live_livingroom"
    case widgetsHome = "widgets_home"
    case widgetLarge = "widget_large"
    case widgetsLock = "widgets_lock"
    case records
    case monitorList = "monitor_list"
    case pairedPeople = "paired_people"
    case qrCode = "qr_code"
    case roleSelection = "role_selection"

    var outputFilename: String {
        let index = Self.allCases.firstIndex(of: self)! + 1
        return String(format: "%02d_%@.png", index, rawValue)
    }
}

enum AppStoreScreenshotLaunch {
    static var current: AppStoreScreenshot? {
        if let stored = UserDefaults.standard.string(forKey: "APPSTORE_SCREENSHOT"),
           let screen = AppStoreScreenshot(rawValue: stored) {
            return screen
        }

        if let env = ProcessInfo.processInfo.environment["APPSTORE_SCREENSHOT"],
           let screen = AppStoreScreenshot(rawValue: env) {
            return screen
        }

        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-AppStoreScreenshot"),
              index + 1 < args.count else { return nil }
        return AppStoreScreenshot(rawValue: args[index + 1])
    }
}

/// スクリーンショット撮影時のルートビュー
struct AppStoreScreenshotHostView: View {
    let screen: AppStoreScreenshot

    var body: some View {
        Group {
            switch screen {
            case .liveNursery, .liveLivingroom:
                AppStoreMockLiveView(isLivingRoom: screen == .liveLivingroom)
            case .widgetsHome, .widgetLarge, .widgetsLock:
                AppStoreMockFeed(imageName: "AppStoreMockFeedLivingRoom", blurRadius: 26)
                    .overlay(alignment: .top) {
                        if screen == .widgetsLock {
                            Text(verbatim: "9:41")
                                .font(.largeTitle.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .foregroundStyle(Color.mioTextPrimary)
                                .background(Color.mioPrimary, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
            case .records:
                NavigationStack { AppStoreMockRecordsView() }
            case .monitorList:
                NavigationStack { AppStoreMockMonitorListView() }
            case .pairedPeople:
                NavigationStack { AppStoreMockPairedPeopleView() }
            case .qrCode:
                AppStoreMockQRSheetView()
            case .roleSelection:
                RoleSelectionView()
            }
        }
        .statusBarHidden(false)
    }
}
