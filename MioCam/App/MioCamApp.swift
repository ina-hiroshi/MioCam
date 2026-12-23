//
//  MioCamApp.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import SwiftUI
import UIKit
import FirebaseCore
import FirebaseAuth

@main
struct MioCamApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var authService = AuthenticationService.shared
    
    init() {
        // Firebase初期化はAppDelegate.didFinishLaunchingWithOptionsで実施
    }
    
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(authService)
                .environmentObject(SubscriptionService.shared)
                .environmentObject(ConsentService.shared)
                .tint(.mioAccent)
                .onOpenURL { url in
                    guard url.scheme?.lowercased() == "miocam" else { return }
                    let components = url.pathComponents
                    switch url.host?.lowercased() {
                    case "camera" where components.count == 2 && components[1] != "/":
                        DeepLinkRouter.shared.pending = .camera(components[1])
                    case "records" where components.isEmpty || components == ["/"]:
                        DeepLinkRouter.shared.pending = .records
                    default:
                        break
                    }
                }
        }
    }
}

/// メインコンテンツビュー（認証状態に応じて画面を切り替え）
struct ContentView: View {
    @EnvironmentObject var authService: AuthenticationService
    @EnvironmentObject var subscriptionService: SubscriptionService

    var body: some View {
        Group {
            if let screen = AppStoreScreenshotLaunch.current {
                AppStoreScreenshotHostView(screen: screen)
            } else if authService.isAuthenticated {
                RoleSelectionView()
            } else {
                SignInWithAppleView()
            }
        }
        .onChange(of: authService.currentUser?.uid) { newUserId in
            guard AppStoreScreenshotLaunch.current == nil else { return }
            subscriptionService.startObserving(userId: newUserId)
        }
        .task {
            guard AppStoreScreenshotLaunch.current == nil else { return }
            subscriptionService.startObserving(userId: authService.currentUser?.uid)
        }
    }
}

/// 役割選択画面
struct RoleSelectionView: View {
    @EnvironmentObject var authService: AuthenticationService
    @EnvironmentObject var subscriptionService: SubscriptionService
    @StateObject private var onboardingReplayPresenter = OnboardingReplayPresenter()
    @State private var showAppSettings = false

    @ObservedObject private var deepLinkRouter = DeepLinkRouter.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var path: [AppRole] = []

    enum AppRole: Hashable {
        case camera
        case monitor
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 20) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { actions }
                        VStack(alignment: .trailing, spacing: 8) { actions }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)

                    VStack(spacing: 8) {
                        Image("AppIconImage")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 112, height: 112)
                            .clipShape(RoundedRectangle(cornerRadius: 26))
                            .accessibilityHidden(true)
                        Text("app_name")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text("select_role_prompt")
                            .foregroundStyle(Color.mioTextSecondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 20)

                    VStack(spacing: 10) {
                        roleLink(.camera, title: "camera_role", detail: "camera_role_desc",
                                 symbol: "video", color: .mioAccent)
                        roleLink(.monitor, title: "monitor_role", detail: "monitor_role_desc",
                                 symbol: "display", color: .mioAccentSub)
                    }

                    Button {
                        try? authService.signOut()
                    } label: {
                        Text("sign_out")
                            .font(.footnote)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
                .padding(16)
                .foregroundStyle(Color.mioTextPrimary)
            }
            .background(Color.mioPrimary.ignoresSafeArea())
            .onAppear(perform: openPendingLink)
            .onChange(of: deepLinkRouter.pending) { _ in openPendingLink() }
            .onboardingReplaySheets(presenter: onboardingReplayPresenter)
            .sheet(isPresented: $showAppSettings) {
                AppSettingsSheet()
                    .environmentObject(authService)
                    .environmentObject(subscriptionService)
                    .environmentObject(ConsentService.shared)
                    .environmentObject(onboardingReplayPresenter)
            }
            .navigationDestination(for: AppRole.self) { role in
                switch role {
                case .camera:
                    CameraModeView()
                        .environmentObject(authService)
                case .monitor:
                    MonitorModeView()
                        .environmentObject(authService)
                }
            }
        }
    }

    private func openPendingLink() {
        guard deepLinkRouter.pending != nil, path.last != .monitor else { return }
        path = [.monitor]
    }

    @ViewBuilder
    private var actions: some View {
        Button {
            onboardingReplayPresenter.startReplay()
        } label: {
            Text("role_help")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, minHeight: 44)
                .padding(.horizontal, 8)
        }
        Button {
            showAppSettings = true
        } label: {
            Text("settings_title")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, minHeight: 44)
                .padding(.horizontal, 8)
        }
    }

    private func roleLink(
        _ role: AppRole, title: LocalizedStringKey, detail: LocalizedStringKey,
        symbol: String, color: Color
    ) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(spacing: 14))

        return NavigationLink(value: role) {
            layout {
                Image(systemName: symbol)
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.bold())
                    Text(detail).font(.subheadline)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .foregroundStyle(Color.mioOnAccent)
            .background(color, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}
