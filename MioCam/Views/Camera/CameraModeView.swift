//
//  CameraModeView.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import SwiftUI
import AVFoundation

/// カメラモード画面
struct CameraModeView: View {
    @EnvironmentObject var authService: AuthenticationService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @StateObject private var viewModel = CameraViewModel()
    @State private var hasRegistered = false
    @State private var showError = false
    @State private var cameraPermissionDenied = false
    @State private var isCameraStarted = false
    @State private var showSettings = false
    @State private var shouldDismissToRoleSelection = false
    @State private var showBlackoutView = false
    @State private var allowCameraSetup = UserEngagementStore.shared.hasCompletedCameraRoleOnboarding
    @State private var showCameraOnboarding = false
    
    private let captureService = CameraCaptureService.shared
    
    var body: some View {
        ZStack {
            // カメラプレビュー背景
            if isCameraStarted {
                CameraPreviewView(captureService: captureService)
                    .ignoresSafeArea()
            } else {
                Color.mioPrimary
                    .ignoresSafeArea()
            }
            
            ScrollView {
                contentOverlay
                    .frame(maxWidth: .infinity)
                    .padding(16)
            }
            .safeAreaInset(edge: .bottom) {
                if hasRegistered || viewModel.cameraId != nil {
                    HStack {
                        Spacer()
                        settingsControl
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle(viewModel.deviceName.isEmpty ? String(localized: "camera") : viewModel.deviceName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSettings) {
            CameraSettingsSheet(viewModel: viewModel) {
                // カメラ停止時の処理
                viewModel.stopCamera()
                captureService.stopCapture()
                isCameraStarted = false
                hasRegistered = false
                shouldDismissToRoleSelection = true
            }
            .environmentObject(authService)
        }
        .onChange(of: shouldDismissToRoleSelection) { newValue in
            if newValue {
                showBlackoutView = false
                dismiss()
            }
        }
        .onAppear {
            if !allowCameraSetup {
                showCameraOnboarding = true
            }
        }
        .task(id: allowCameraSetup) {
            guard allowCameraSetup else { return }
            await setupCamera()
        }
        .fullScreenCover(isPresented: $showCameraOnboarding) {
            RoleOnboardingView(role: .camera) {
                UserEngagementStore.shared.markCameraOnboardingComplete()
                showCameraOnboarding = false
                allowCameraSetup = true
            }
        }
        .onDisappear {
            viewModel.stopCamera()
            captureService.stopCapture()
        }
        .alert(String(localized: "error"), isPresented: $showError) {
            Button("OK") {
                viewModel.errorMessage = nil
                showError = false
            }
        } message: {
            if let msg = viewModel.errorMessage {
                Text(msg)
            }
        }
        .alert(String(localized: "camera_access_alert_title"), isPresented: $cameraPermissionDenied) {
            Button(String(localized: "open_settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button(String(localized: "cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "camera_access_alert_message"))
        }
        // カメラ登録済みの場合はブラックアウトモードへ遷移（接続数に関係なく）
        .fullScreenCover(isPresented: $showBlackoutView) {
            BlackoutView(viewModel: viewModel) {
                // カメラ停止時の処理（BlackoutView → CameraModeView）
                viewModel.stopCamera()
                captureService.stopCapture()
                isCameraStarted = false
                hasRegistered = false
                shouldDismissToRoleSelection = true
            }
            .environmentObject(authService)
        }
    }
    
    // MARK: - コンテンツオーバーレイ
    
    @ViewBuilder
    private var contentOverlay: some View {
        if viewModel.isLoading {
            loadingView
        } else if cameraPermissionDenied {
            permissionDeniedView
        } else if hasRegistered {
            cameraInfoOverlay
        } else if viewModel.errorMessage != nil {
            errorView
        } else {
            loadingView
        }
    }
    
    // MARK: - ローディング表示
    
    private var loadingView: some View {
        VStack {
            Spacer()
            ProgressView(String(localized: "camera_preparing"))
                .foregroundStyle(Color.mioTextPrimary)
                .padding()
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.mioSecondaryBg)
                )
            Spacer()
        }
    }
    
    // MARK: - 権限拒否表示
    
    private var permissionDeniedView: some View {
        VStack(spacing: 16) {
            Spacer()
            
            Image(systemName: "camera.fill")
                .font(.largeTitle)
                .foregroundStyle(Color.mioTextPrimary)
            
            Text(String(localized: "camera_access_required"))
                .font(.system(.title3, design: .rounded))
                .fontWeight(.semibold)
                .foregroundStyle(Color.mioTextPrimary)
            
            Text(String(localized: "camera_access_hint"))
                .font(.system(.body))
                .foregroundStyle(Color.mioTextPrimary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text(String(localized: "open_settings"))
                    .font(.system(.body, design: .rounded))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.mioTextPrimary)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 14)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.mioSecondaryBg)
                    )
            }
            .padding(.top, 8)
            
            Spacer()
        }
    }
    
    // MARK: - エラー表示
    
    private var errorView: some View {
        VStack(spacing: 16) {
            Spacer()
            
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(Color.mioTextPrimary)
            
            Text(String(localized: "camera_registration_failed"))
                .font(.system(.title3, design: .rounded))
                .fontWeight(.semibold)
                .foregroundStyle(Color.mioTextPrimary)
            
            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.system(.body))
                    .foregroundStyle(Color.mioTextPrimary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            
            Button {
                Task {
                    await setupCamera()
                }
            } label: {
                Text(String(localized: "retry"))
                    .font(.system(.body, design: .rounded))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.mioTextPrimary)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 14)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.mioSecondaryBg)
                    )
            }
            .padding(.top, 8)
            
            Spacer()
        }
    }
    
    // MARK: - カメラ情報オーバーレイ（QRコード付き）
    
    @ViewBuilder
    private var settingsControl: some View {
        if reduceTransparency {
            settingsButton.background(Color.mioSecondaryBg, in: Circle())
        } else if #available(iOS 26.0, *) {
            GlassEffectContainer {
                settingsButton.buttonStyle(.glass)
            }
        } else {
            settingsButton.mioGlass(in: Circle())
        }
    }

    private var settingsButton: some View {
        Button {
            showSettings = true
        } label: {
            Image(systemName: "gearshape")
                .font(.title3)
                .frame(minWidth: 44, minHeight: 44)
        }
        .foregroundStyle(Color.mioTextPrimary)
        .accessibilityLabel(String(localized: "camera_settings", table: "Camera"))
    }

    private var cameraInfoOverlay: some View {
        VStack(spacing: 16) {
            Label(
                viewModel.isOnline ? String(localized: "online") : String(localized: "offline"),
                systemImage: viewModel.isOnline ? "checkmark.circle" : "xmark.circle"
            )
            if let cameraId = viewModel.cameraId, let pairingCode = viewModel.pairingCode {
                CameraPairingContent(cameraId: cameraId, pairingCode: pairingCode)
            }
            Text(String(localized: "waiting_for_monitors"))
                .font(.footnote)
        }
        .foregroundStyle(Color.mioTextPrimary)
        .padding(16)
        .background(Color.mioSecondaryBg, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Setup
    
    private func setupCamera() async {
        // カメラ権限チェック
        let cameraStatus = CameraCaptureService.authorizationStatus
        
        switch cameraStatus {
        case .notDetermined:
            let granted = await CameraCaptureService.requestAuthorization()
            if !granted {
                cameraPermissionDenied = true
                return
            }
        case .denied, .restricted:
            cameraPermissionDenied = true
            return
        case .authorized:
            break
        @unknown default:
            break
        }
        
        // マイク権限チェック
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch micStatus {
        case .notDetermined:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            // マイク権限が拒否されていてもカメラ機能は使用可能（音声のみ無効）
            print("マイク権限が拒否されています。音声機能は使用できません。")
        case .authorized:
            break
        @unknown default:
            break
        }
        
        // カメラ起動
        do {
            try await captureService.startCapture(position: .back)
            isCameraStarted = true
        } catch {
            viewModel.errorMessage = error.localizedDescription
            showError = true
            return
        }
        
        // カメラ登録
        if !hasRegistered, let userId = authService.currentUser?.uid {
            await viewModel.registerCamera(ownerUserId: userId)
            if viewModel.errorMessage == nil && viewModel.cameraId != nil {
                hasRegistered = true
                showBlackoutView = true
            } else if viewModel.errorMessage != nil {
                showError = true
            }
        }
    }
}

#Preview {
    NavigationStack {
        CameraModeView()
            .environmentObject(AuthenticationService.shared)
    }
}


struct CameraPairingContent: View {
    let cameraId: String
    let pairingCode: String
    @State private var showManualPairing = false

    var body: some View {
        VStack(spacing: 16) {
            if showManualPairing {
                copyButton(String(localized: "camera_id"), value: cameraId, display: cameraId)
                copyButton(
                    String(localized: "pairing_code"),
                    value: pairingCode,
                    display: QRCodeGenerator.formatPairingCode(pairingCode)
                )
            } else {
                Text(String(localized: "qr_instruction"))
                if let image = QRCodeGenerator.generateQRCode(cameraId: cameraId, pairingCode: pairingCode) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 220)
                        .padding(12)
                        .background(Color.mioSecondaryBg.environment(\.colorScheme, .light))
                        .accessibilityLabel(String(localized: "qr_code_title"))
                }
            }
            Button {
                showManualPairing.toggle()
            } label: {
                Text(showManualPairing ? String(localized: "back_to_qr") : String(localized: "pairing_alternative"))
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Color.mioTextPrimary)
        .tint(.mioTextPrimary)
    }

    private func copyButton(_ title: String, value: String, display: String) -> some View {
        Button {
            UIPasteboard.general.string = value
        } label: {
            VStack(spacing: 4) {
                Text(title).font(.subheadline)
                Text(display).font(.system(.title3, design: .monospaced)).bold()
                Text(String(localized: "tap_to_copy")).font(.caption)
            }
            .frame(minWidth: 44, minHeight: 44)
        }
    }
}
