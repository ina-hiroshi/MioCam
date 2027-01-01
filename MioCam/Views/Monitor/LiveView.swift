//
//  LiveView.swift
//  MioCam
//
//  ライブビュー画面（モニター側）
//

import SwiftUI
import WebRTC
import FirebaseFirestore

/// ライブビュー画面
struct LiveView: View {
    @ObservedObject var viewModel: MonitorViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    
    let cameraLink: MonitorLinkModel
    /// fullScreenCover(item:)ではdismiss()だけでは閉じない場合があるため、親でbindingをnilにするためのコールバック
    var onDismiss: (() -> Void)?
    
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showOverlay = true
    @State private var hideOverlayTask: Task<Void, Never>?
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    
    @StateObject private var session: LiveSession
    private var cameraInfo: CameraModel? { viewModel.cameraStatuses[cameraLink.cameraId] }

    private var keepsOverlayVisible: Bool {
        LiveStatusOverlay.isRequired(for: session)
    }

    @MainActor
    init(viewModel: MonitorViewModel, cameraLink: MonitorLinkModel, onDismiss: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.cameraLink = cameraLink
        self.onDismiss = onDismiss
        _session = StateObject(wrappedValue: LiveSession(viewModel: viewModel, cameraLink: cameraLink))
    }

    /// ビデオ表示専用ビュー（他の状態変更から分離）
    private struct VideoPlayerView: View, Equatable {
        let videoTrack: RTCVideoTrack?
        let zoomScale: CGFloat
        let refreshToken: Int
        let sizeDelegate: PictureInPictureController
        
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.videoTrack === rhs.videoTrack && lhs.zoomScale == rhs.zoomScale && lhs.refreshToken == rhs.refreshToken
        }
        
        var body: some View {
            if let track = videoTrack {
                VideoView(videoTrack: track, contentMode: .scaleAspectFit, refreshToken: refreshToken, sizeDelegate: sizeDelegate)
                    .scaleEffect(zoomScale)
                    .ignoresSafeArea()
            }
        }
    }
    
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                videoSurface
                LiveOverlay(
                    session: session,
                    viewModel: viewModel,
                    cameraLink: cameraLink,
                    onClose: { onDismiss?() ?? dismiss() },
                    controlsVisible: showOverlay || keepsOverlayVisible,
                    isLandscape: geometry.size.width > geometry.size.height
                )
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if geometry.size.width <= geometry.size.height {
                    AdBannerView()
                }
            }
        }
        .navigationTitle(cameraInfo?.deviceName ?? String(localized: "live_view_title"))
        .navigationBarTitleDisplayMode(.inline)
        .background {
            PictureInPictureSource(controller: session.pictureInPicture)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onAppear { OrientationLock.setLive(true) }
        .task { await session.start() }
        .onDisappear {
            OrientationLock.setLive(false)
            hideOverlayTask?.cancel()
            Task { await session.stop() }
        }
        .onChange(of: viewModel.cameraStatuses[cameraLink.cameraId]?.isOnline) { newValue in
            session.cameraOnlineChanged(newValue)
        }
        // カメラの生存通知が届いたら、止まった再接続を1回やり直す
        .onChange(of: viewModel.cameraStatuses[cameraLink.cameraId]?.lastSeenAt) { _ in
            session.cameraOnlineChanged(viewModel.cameraStatuses[cameraLink.cameraId]?.isOnline)
        }
        .onChange(of: keepsOverlayVisible) { required in
            if required {
                hideOverlayTask?.cancel()
                showOverlay = true
            }
        }
        .onChange(of: voiceOverEnabled) { enabled in
            if enabled { hideOverlayTask?.cancel() }
        }
        .onChange(of: scenePhase) { newPhase in
            #if DEBUG
            // DecompressionSessionRemote err=-12903 等の映像デコーダエラーと相関を取るため、
            // アプリ状態遷移をログ出力（ネットワーク切替・バックグラウンド遷移時の把握用）
            switch newPhase {
            case .active:
                print("VideoDebug: scenePhase → active (フォアグラウンド)")
            case .inactive:
                print("VideoDebug: scenePhase → inactive")
            case .background:
                print("VideoDebug: scenePhase → background (バックグラウンド)")
            @unknown default:
                break
            }
            #endif
            // フォアグラウンド復帰時にトラックを再アタッチ（FigApplicationStateMonitor エラー後の表示復旧）
            if newPhase == .active { session.refreshVideo() }
        }
    }

    private var videoSurface: some View {
        ZStack {
            Color.black
            EquatableView(content: VideoPlayerView(videoTrack: session.videoTrack, zoomScale: zoomScale,
                                                   refreshToken: session.videoRefreshID, sizeDelegate: session.pictureInPicture))
                .allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .gesture(magnificationGesture.simultaneously(with: doubleTapGesture.exclusively(before: singleTapGesture)))
        .accessibilityRepresentation {
            if !showOverlay && !keepsOverlayVisible {
                Button(String(localized: "show_controls", table: "Live"), action: toggleOverlay)
            }
        }
    }

    // MARK: - Gestures
    
    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let delta = value / lastZoomScale
                lastZoomScale = value
                zoomScale = min(max(zoomScale * delta, 1.0), 3.0)
            }
            .onEnded { _ in
                lastZoomScale = 1.0
            }
    }
    
    private var singleTapGesture: some Gesture {
        TapGesture().onEnded { toggleOverlay() }
    }

    private var doubleTapGesture: some Gesture {
        TapGesture(count: 2)
            .onEnded {
                withAnimation(.spring()) {
                    if zoomScale > 1.0 {
                        zoomScale = 1.0
                    } else {
                        zoomScale = 2.0
                    }
                }
            }
    }
    
    // MARK: - Actions
    
    private func toggleOverlay() {
        guard !keepsOverlayVisible else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
            showOverlay.toggle()
        }
        
        // 3秒後に自動非表示
        hideOverlayTask?.cancel()
        if showOverlay && !voiceOverEnabled {
            hideOverlayTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled && !keepsOverlayVisible && !voiceOverEnabled {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        showOverlay = false
                    }
                }
            }
        }
    }
    
}

#Preview {
    let link = MonitorLinkModel(
        id: "test",
        monitorUserId: "user1",
        cameraId: "camera1",
        cameraDeviceName: "リビングのカメラ",
        pairedAt: Timestamp(date: Date()),
        isActive: true
    )
    
    LiveView(viewModel: MonitorViewModel(), cameraLink: link)
        .environmentObject(AuthenticationService.shared)
        .environmentObject(SubscriptionService.shared)
        .environmentObject(ConsentService.shared)
}
