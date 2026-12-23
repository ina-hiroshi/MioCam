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
    @EnvironmentObject var authService: AuthenticationService
    @EnvironmentObject var subscriptionService: SubscriptionService
    @EnvironmentObject var consentService: ConsentService
    @ObservedObject var viewModel: MonitorViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    
    let cameraLink: MonitorLinkModel
    /// fullScreenCover(item:)ではdismiss()だけでは閉じない場合があるため、親でbindingをnilにするためのコールバック
    var onDismiss: (() -> Void)?
    
    /// MonitorViewModelのcameraStatusesを参照（observeCamera重複を避け、Firestore read削減）
    private var cameraInfo: CameraModel? {
        viewModel.cameraStatuses[cameraLink.cameraId]
    }
    
    @State private var showSettings = false
    @State private var showOverlay = true
    @State private var hideOverlayTask: Task<Void, Never>?
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    
    @StateObject private var session: LiveSession
    @State private var showOfflineAlert = false
    @State private var showEndMonitorConfirmation = false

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
        
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.videoTrack === rhs.videoTrack && lhs.zoomScale == rhs.zoomScale && lhs.refreshToken == rhs.refreshToken
        }
        
        var body: some View {
            if let track = videoTrack {
                VideoView(videoTrack: track, contentMode: .scaleAspectFit, refreshToken: refreshToken)
                    .scaleEffect(zoomScale)
                    .ignoresSafeArea()
            }
        }
    }
    
    var body: some View {
        ZStack {
            // 背景 + オーバーレイ切替用タップエリア
            Color.black
                .ignoresSafeArea()
                .onTapGesture { if !session.isConnecting && !session.isReconnecting && !session.connectionTimedOut { toggleOverlay() } }
            
            // 映像表示エリア（EquatableViewで分離、refreshTokenでトラック再アタッチ）
            EquatableView(content: VideoPlayerView(videoTrack: session.videoTrack, zoomScale: zoomScale, refreshToken: session.videoRefreshID))
                .gesture(magnificationGesture)
                .gesture(doubleTapGesture)
                .onTapGesture { if !session.isConnecting && !session.isReconnecting && !session.connectionTimedOut { toggleOverlay() } }
            
            // 接続中/再接続中オーバーレイ（映像トラック未着の間も表示）
            if session.isConnecting || session.isReconnecting || session.connectionTimedOut || (session.hasEverConnected && session.videoTrack == nil && !session.connectionTimedOut) {
                connectionOverlay
            }
            
            // ステータスオーバーレイ
            if showOverlay && !session.isConnecting && !session.isReconnecting {
                statusOverlay
            }
        }
        .navigationTitle(cameraInfo?.deviceName ?? String(localized: "live_view_title"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            AdBannerView()
        }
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
        .sheet(isPresented: $showSettings) {
            MonitorSettingsSheet(
                viewModel: viewModel,
                cameraLink: cameraLink,
                cameraInfo: cameraInfo,
                isCameraAudioEnabled: session.isCameraAudioEnabled,
                onCameraAudioEnabledChange: { enabled in
                    Task { await session.setCameraAudio(enabled) }
                }
            ) {
                onDismiss?() ?? dismiss()
            }
            .environmentObject(authService)
        }
        .alert(String(localized: "connection_error"), isPresented: $showOfflineAlert) {
            Button("OK") {
                // 即座に閉じる。クリーンアップはonDisappearでバックグラウンド実行
                onDismiss?() ?? dismiss()
            }
        } message: {
            if let message = session.offlineMessage {
                Text(message)
            }
        }
        .onChange(of: viewModel.cameraStatuses[cameraLink.cameraId]?.isOnline) { newValue in
            session.cameraOnlineChanged(newValue)
        }
        .onChange(of: session.offlineMessage) { message in
            showOfflineAlert = message != nil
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
        .alert(String(localized: "end_monitor_title"), isPresented: $showEndMonitorConfirmation) {
            Button(String(localized: "continue"), role: .cancel) {}
            Button(String(localized: "end_monitor"), role: .destructive) {
                // 即座に閉じてUXを向上。クリーンアップはonDisappearでバックグラウンド実行
                onDismiss?() ?? dismiss()
            }
        } message: {
            Text(String(localized: "end_monitor_message"))
        }
    }
    
    // MARK: - 接続中オーバーレイ
    
    private var connectionOverlay: some View {
        ZStack {
            // 閉じるボタン（左上、最前面で常にタップ可能）
            VStack {
                HStack {
                    Button {
                        showEndMonitorConfirmation = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(.ultraThinMaterial))
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 16)
                    .padding(.top, 8)
                    Spacer()
                }
                Spacer()
            }
            .zIndex(1)
            
            // 接続状態表示（中央）
            VStack(spacing: 16) {
                if session.isReconnecting {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 48))
                        .foregroundColor(.white.opacity(0.7))
                } else if session.connectionTimedOut {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundColor(.mioError)
                } else {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.5)
                }
                
                Text(session.connectionTimedOut ? String(localized: "connection_timeout") : (session.isReconnecting ? String(localized: "reconnecting") : String(localized: "connecting")))
                    .font(.system(.body, design: .rounded))
                    .foregroundColor(.white.opacity(0.8))
                
                if let error = session.errorMessage {
                    Text(error)
                        .font(.system(.caption))
                        .foregroundColor(.mioError)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                
                if session.connectionTimedOut {
                    Text(String(localized: "connection_please_retry"))
                        .font(.system(.caption))
                        .foregroundColor(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                
                // リトライボタン（タイムアウト時のみ表示）
                if session.connectionTimedOut {
                    Button {
                        session.retry()
                    } label: {
                        Text(String(localized: "retry"))
                            .font(.system(.body, design: .rounded))
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color.mioAccent)
                            )
                    }
                    .padding(.top, 8)
                }
            }
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.black.opacity(0.7))
            )
        }
    }
    
    // MARK: - ステータスオーバーレイ
    
    private var statusOverlay: some View {
        VStack {
            statusBadgesBar
                .padding(.horizontal, 16)
                .padding(.top, 8)
            Spacer()
            controlBar
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
        }
    }
    
    private var statusBadgesBar: some View {
        HStack {
            if cameraInfo?.isOnline == true {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.mioSuccess)
                            .frame(width: 8, height: 8)
                            .padding(6)
                            .background(
                                Capsule()
                                    .fill(.ultraThinMaterial)
                            )
                        ForEach(Array(session.connectedUsers.enumerated()), id: \.offset) { _, name in
                            Text(name)
                                .font(.system(.caption))
                                .fontWeight(.medium)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule()
                                        .fill(.ultraThinMaterial)
                                )
                        }
                    }
                }
            }
            
            Spacer()
            
            if let battery = cameraInfo?.batteryLevel {
                HStack(spacing: 4) {
                    Image(systemName: BatteryDisplay.icon(level: battery))
                        .font(.system(size: 12))
                    Text("\(battery)%")
                        .font(.system(.caption, design: .monospaced))
                }
                .foregroundColor(BatteryDisplay.color(level: battery, defaultColor: .white))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(.ultraThinMaterial)
                )
            }
        }
    }
    
    private var controlBar: some View {
        HStack {
            settingsButton
            Spacer()
            speakerButton
            Spacer()
            micButton
            Spacer()
            closeButton
        }
    }
    
    private var settingsButton: some View {
        Button {
            showSettings = true
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 20))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(.ultraThinMaterial)
                )
        }
    }
    
    private var speakerButton: some View {
        Button {
            session.toggleSpeaker()
        } label: {
            Image(systemName: speakerIconName)
                .font(.system(size: 20))
                .foregroundColor(session.isCameraAudioEnabled ? .white : .white.opacity(0.7))
                .frame(width: 44, height: 44)
                .background {
                    Group {
                        if session.isCameraAudioEnabled {
                            Circle().fill(.ultraThinMaterial)
                        } else {
                            Circle().fill(Color.mioAccent.opacity(0.35))
                        }
                    }
                }
        }
        .accessibilityLabel(
            session.isCameraAudioEnabled
                ? (session.isSpeakerMuted ? String(localized: "unmute_speaker") : String(localized: "mute_speaker"))
                : String(localized: "enable_camera_audio")
        )
    }
    
    private var speakerIconName: String {
        if !session.isCameraAudioEnabled {
            return "speaker.slash.fill"
        }
        return session.isSpeakerMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
    }
    
    private var micButton: some View {
        Button {
            // ボタンは押下中のみ有効（DragGestureで処理）
        } label: {
            ZStack {
                if session.isMicActive {
                    Circle()
                        .stroke(Color.mioAccent.opacity(0.4), lineWidth: 2)
                        .frame(width: 72, height: 72)
                        .scaleEffect(session.isMicActive ? 1.3 : 1.0)
                        .opacity(session.isMicActive ? 0 : 1)
                        .animation(.easeOut(duration: 1.0).repeatForever(autoreverses: false), value: session.isMicActive)
                }
                
                Circle()
                    .stroke(style: session.isMicActive ? StrokeStyle(lineWidth: 2) : StrokeStyle(lineWidth: 2, dash: [4, 4]))
                    .frame(width: 60, height: 60)
                    .foregroundColor(session.isMicActive ? .mioAccent : .white.opacity(0.5))
                
                Image(systemName: "mic.fill")
                    .font(.system(size: 22))
                    .foregroundColor(session.isMicActive ? .white : .white.opacity(0.7))
                    .frame(width: 60, height: 60)
                    .background(
                        Group {
                            if session.isMicActive {
                                Circle().fill(Color.mioAccent)
                            } else {
                                Circle().fill(.ultraThinMaterial)
                            }
                        }
                    )
                    .scaleEffect(session.isMicActive ? 1.1 : 1.0)
                    .animation(.easeInOut(duration: 0.15), value: session.isMicActive)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !session.isMicActive {
                        session.setMic(true)
                    }
                }
                .onEnded { _ in
                    if session.isMicActive {
                        session.setMic(false)
                    }
                }
        )
    }
    
    private var closeButton: some View {
        Button {
            showEndMonitorConfirmation = true
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(.ultraThinMaterial)
                )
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
        withAnimation(.easeInOut(duration: 0.3)) {
            showOverlay.toggle()
        }
        
        // 3秒後に自動非表示
        hideOverlayTask?.cancel()
        if showOverlay {
            hideOverlayTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled {
                    withAnimation(.easeInOut(duration: 0.3)) {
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
