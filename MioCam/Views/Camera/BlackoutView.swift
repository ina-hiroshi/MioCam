//
//  BlackoutView.swift
//  MioCam
//
//  ブラックアウトモード画面（カメラ側）
//

import SwiftUI
import UIKit

/// ブラックアウトモード画面
struct BlackoutView: View {
    @EnvironmentObject var authService: AuthenticationService
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    
    /// カメラ停止時のコールバック（CameraModeViewで処理）
    var onStopCamera: (() -> Void)?
    
    @State private var showSettings = false
    @State private var showSettingsIcon = false
    @State private var originalBrightness: CGFloat = 0.5
    @State private var hideIconTask: Task<Void, Never>?
    
    /// アイコンを表示してから自動で非表示にするまでの秒数
    private let iconAutoHideSeconds: UInt64 = 3
    
    var body: some View {
        NavigationStack {
            ZStack {
                Color.mioPrimary
                    .environment(\.colorScheme, .dark)
                    .ignoresSafeArea()

                if !showSettingsIcon && !voiceOverEnabled {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { showSettingsIcon = true }
                        .accessibilityHidden(true)
                }

                if showSettingsIcon || voiceOverEnabled {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.largeTitle)
                            .foregroundStyle(Color.mioTextPrimary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "camera_settings", table: "Camera"))
                    .environment(\.colorScheme, .dark)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: showSettingsIcon) { isVisible in
                if isVisible {
                    scheduleIconAutoHide()
                } else {
                    hideIconTask?.cancel()
                    hideIconTask = nil
                }
                updateBrightness()
            }
            .onChange(of: showSettings) { _ in updateBrightness() }
            .onChange(of: voiceOverEnabled) { _ in updateBrightness() }
            .onAppear { enterBlackoutMode() }
            .onDisappear {
                hideIconTask?.cancel()
                exitBlackoutMode()
            }
            .sheet(isPresented: $showSettings) {
                CameraSettingsSheet(viewModel: viewModel) { onStopCamera?() }
                    .environmentObject(authService)
            }
        }
    }
    
    // MARK: - ブラックアウトモード制御
    
    /// 設定アイコンを一定時間後に自動で非表示にする
    private func scheduleIconAutoHide() {
        hideIconTask?.cancel()
        hideIconTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: iconAutoHideSeconds * 1_000_000_000)
                if !Task.isCancelled {
                    showSettingsIcon = false
                }
            } catch {
                // キャンセル時は何もしない
            }
            hideIconTask = nil
        }
    }
    
    private func enterBlackoutMode() {
        // 現在の輝度を保存
        originalBrightness = UIScreen.main.brightness
        
        // 画面輝度を最小化
        updateBrightness()
        
        // アイドルタイマーを無効化（画面が自動でオフにならないようにする）
        UIApplication.shared.isIdleTimerDisabled = true
        
        // 接続数が0のときはカメラを停止して省電力化（初回表示時、音声は再生しない）
        if viewModel.connectedMonitorCount == 0 {
            CameraCaptureService.shared.stopCapture()
        }
    }
    
    private func updateBrightness() {
        UIScreen.main.brightness = showSettings || showSettingsIcon || voiceOverEnabled ? originalBrightness : 0
    }

    private func exitBlackoutMode() {
        // 画面輝度を元に戻す
        UIScreen.main.brightness = originalBrightness
        
        // アイドルタイマーを有効化
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

#Preview {
    BlackoutView(viewModel: CameraViewModel(), onStopCamera: nil)
        .environmentObject(AuthenticationService.shared)
}
