//
//  MonitorSettingsSheet.swift
//  MioCam
//
//  モニター側設定シート
//

import SwiftUI
import FirebaseFirestore

/// モニター側設定シート
struct MonitorSettingsSheet: View {
    @EnvironmentObject var authService: AuthenticationService
    @ObservedObject var viewModel: MonitorViewModel
    @Environment(\.dismiss) private var dismiss
    
    let cameraLink: MonitorLinkModel
    let cameraInfo: CameraModel?
    var isCameraAudioEnabled: Bool
    var onCameraAudioEnabledChange: (Bool) -> Void
    let onDisconnect: () -> Void
    
    @State private var showDisconnectAlert = false
    
    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text(String(localized: "camera_info"))) {
                    detail(String(localized: "camera_name"), cameraLink.resolvedCameraName(deviceName: cameraInfo?.deviceName))
                    if let camera = cameraInfo {
                        detail(String(localized: "device_model"), camera.deviceModel ?? String(localized: "unknown"))
                        detail(String(localized: "connection_status"), camera.isOnline ? String(localized: "online") : String(localized: "offline"))
                        if let batteryLevel = camera.batteryLevel {
                            detail(String(localized: "battery"), "\(batteryLevel)%")
                        }
                    }
                }
                .listRowBackground(Color.mioSecondaryBg)

                // カメラ音声
                Section(header: Text(String(localized: "camera_audio"))) {
                    Toggle(isOn: Binding(
                        get: { isCameraAudioEnabled },
                        set: { onCameraAudioEnabledChange($0) }
                    )) {
                        HStack {
                            Image(systemName: isCameraAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .foregroundColor(.mioTextPrimary)
                                .accessibilityHidden(true)
                            Text(String(localized: "camera_audio_listen"))
                                .frame(minHeight: 44)
                        }
                    }
                }
                .listRowBackground(Color.mioSecondaryBg)

                // 接続解除
                Section {
                    Button(role: .destructive) {
                        showDisconnectAlert = true
                    } label: {
                        HStack {
                            Spacer()
                            Text(String(localized: "disconnect_camera"))
                                .fontWeight(.semibold)
                                .frame(minHeight: 44)
                            Spacer()
                        }
                    }
                }
                .listRowBackground(Color.mioSecondaryBg)

                Section {
                    detail(String(localized: "account"), authService.currentUser?.displayName ?? String(localized: "anonymous_user"))
                    detail(String(localized: "version"), Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
                }
                .listRowBackground(Color.mioSecondaryBg)
            }
            .scrollContentBackground(.hidden)
            .background(Color.mioPrimary.ignoresSafeArea())
            .foregroundStyle(Color.mioTextPrimary)
            .tint(.mioTextPrimary)
            .navigationTitle(String(localized: "monitor_settings_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "done")) {
                        dismiss()
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .confirmationDialog(String(localized: "disconnect"), isPresented: $showDisconnectAlert, titleVisibility: .visible) {
            Button(String(localized: "disconnect_button"), role: .destructive) {
                disconnect()
            }
            Button(String(localized: "cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "disconnect_confirm_message"))
        }
    }
    
    private func detail(_ title: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                Text(value).fontWeight(.semibold)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(value).fontWeight(.semibold)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions
    
    private func disconnect() {
        guard let userId = authService.currentUser?.uid else { return }
        
        Task {
            await viewModel.unpairCamera(monitorUserId: userId, cameraId: cameraLink.cameraId)
            dismiss()
            onDisconnect()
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
    
    let camera = CameraModel(
        id: "camera1",
        ownerUserId: "owner1",
        pairingCode: "ABC123",
        deviceName: "リビングのカメラ",
        deviceModel: "iPhone 12",
        osVersion: "16.0",
        pushToken: nil,
        isOnline: true,
        batteryLevel: 85,
        lastSeenAt: Timestamp(date: Date()),
        createdAt: Timestamp(date: Date()),
        connectedMonitorCount: 1
    )
    
    MonitorSettingsSheet(
        viewModel: MonitorViewModel(),
        cameraLink: link,
        cameraInfo: camera,
        isCameraAudioEnabled: false,
        onCameraAudioEnabledChange: { _ in }
    ) {}
        .environmentObject(AuthenticationService.shared)
}

extension View {
    func monitorPhotoFeedback(
        _ result: LiveSession.PhotoResult?,
        onDismiss: @escaping () -> Void
    ) -> some View {
        modifier(MonitorPhotoFeedback(result: result, clearResult: onDismiss))
    }
}

private struct MonitorPhotoFeedback: ViewModifier {
    let result: LiveSession.PhotoResult?
    let clearResult: () -> Void

    @Environment(\.openURL) private var openURL

    private var title: String {
        switch result {
        case .saved: String(localized: "photo_saved", table: "Monitor")
        case .denied: String(localized: "photo_denied", table: "Monitor")
        case .failed: String(localized: "photo_failed", table: "Monitor")
        case nil: ""
        }
    }

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(
            get: { result != nil },
            set: { if !$0 { clearResult() } }
        )) {
            if case .denied = result {
                Button(String(localized: "open_settings", table: "Monitor")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button(String(localized: "done"), role: .cancel) {}
        }
    }
}
