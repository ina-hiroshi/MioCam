//
//  CameraSettingsSheet.swift
//  MioCam
//
//  カメラ側設定シート
//

import SwiftUI

/// カメラ側設定シート
struct CameraSettingsSheet: View {
    @EnvironmentObject var authService: AuthenticationService
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    let onStopCamera: () -> Void
    
    @State private var showQRCode = false
    @State private var showRegeneratePairingCodeAlert = false
    @State private var showStopCameraAlert = false
    @State private var showNameUpdateError = false
    @State private var pairedCountLoaded = false
    @State private var cameraName: String = ""
    
    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        Button {
                            showQRCode = true
                        } label: {
                            disclosure(String(localized: "show_qr", table: "Camera"))
                        }
                        .disabled(viewModel.pairingCode == nil)

                        NavigationLink {
                            PairedMonitorsView(viewModel: viewModel) { showQRCode = true }
                        } label: {
                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    Text(String(localized: "people", table: "Camera")).fixedSize()
                                    Spacer()
                                    peopleCount.fixedSize()
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(String(localized: "people", table: "Camera"))
                                    peopleCount
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .disabled(viewModel.cameraId == nil)

                        Button {
                            showRegeneratePairingCodeAlert = true
                        } label: {
                            disclosure(String(localized: "regenerate_code", table: "Camera"))
                        }
                        .disabled(viewModel.cameraId == nil)
                    }

                    Section {
                        NavigationLink {
                            cameraNameEditor
                        } label: {
                            infoRow(String(localized: "camera_name"), viewModel.deviceName)
                                .frame(minHeight: 44)
                        }
                        .disabled(viewModel.cameraId == nil)
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            alertToggle(String(localized: "sound_alerts", table: "Camera"), isOn: Binding(
                                get: { viewModel.soundAlertsEnabled },
                                set: { enabled in Task { await viewModel.setSoundAlerts(enabled) } }
                            ))

                            Text(String(localized: "sound_privacy", table: "Camera"))
                                .font(.subheadline)
                        }

                        alertToggle(String(localized: "battery_alerts", table: "Camera"), isOn: Binding(
                            get: { viewModel.batteryAlertsEnabled },
                            set: { enabled in Task { await viewModel.setBatteryAlerts(enabled) } }
                        ))
                    }
                    .disabled(viewModel.cameraId == nil)

                    Section {
                        Button(role: .destructive) {
                            showStopCameraAlert = true
                        } label: {
                            Text(String(localized: "stop_camera", table: "Camera"))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    Section(header: Text(String(localized: "connected_monitors"))) {
                        if viewModel.connectedMonitors.isEmpty {
                            HStack {
                                Image(systemName: "eye.slash")
                                    .foregroundStyle(Color.mioTextPrimary)
                                    .frame(width: 24)
                                Text(String(localized: "no_connected_monitors"))
                                    .foregroundStyle(Color.mioTextPrimary)
                            }
                        } else {
                            // ユーザー単位でグループ化（同じuserIdのモニターをまとめる）
                            let groupedMonitors = Dictionary(grouping: viewModel.connectedMonitors) { $0.monitorUserId }
                        
                            ForEach(Array(groupedMonitors.keys.sorted()), id: \.self) { userId in
                                if let monitors = groupedMonitors[userId],
                                   let firstMonitor = monitors.first {
                                    let isAudioEnabled = viewModel.connectedMonitors.first(where: { $0.monitorUserId == userId })?.isAudioEnabled ?? false
                                
                                    VStack(alignment: .leading, spacing: 4) {
                                        Toggle(isOn: Binding(
                                            get: { isAudioEnabled },
                                            set: { viewModel.toggleAudioForUser(userId: userId, enabled: $0) }
                                        )) {
                                            Label(
                                                firstMonitor.displayName,
                                                systemImage: isAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill"
                                            )
                                        }
                                        .frame(minHeight: 44)

                                        // デバイス名を表示（複数ある場合は全て表示）
                                        ForEach(monitors, id: \.id) { monitor in
                                            Text(monitor.deviceName)
                                                .font(.system(.caption))
                                                .foregroundStyle(Color.mioTextPrimary)
                                                .padding(.leading, 28)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                
                    Section {
                        infoRow(
                            String(localized: "account"),
                            authService.currentUser?.displayName ?? String(localized: "anonymous_user")
                        )
                        infoRow(
                            String(localized: "version"),
                            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
                        )
                    }
                }
                .listRowBackground(Color.mioSecondaryBg)
            }
            .foregroundStyle(Color.mioTextPrimary)
            .scrollContentBackground(.hidden)
            .background(Color.mioPrimary)
            .navigationTitle(String(localized: "camera_settings", table: "Camera"))
            .task(id: viewModel.cameraId) {
                pairedCountLoaded = false
                guard viewModel.cameraId != nil else { return }
                do {
                    try await viewModel.loadPairedMonitors()
                    if !Task.isCancelled { pairedCountLoaded = true }
                } catch {
                    pairedCountLoaded = false
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "done")) {
                        dismiss()
                    }
                }
            }
        }
        .sheet(isPresented: $showQRCode) {
            qrCodeSheet
        }
        .confirmationDialog(String(localized: "regenerate_code", table: "Camera"), isPresented: $showRegeneratePairingCodeAlert, titleVisibility: .visible) {
            Button(String(localized: "regenerate"), role: .destructive) {
                Task {
                    await viewModel.regeneratePairingCode()
                }
            }
            Button(String(localized: "cancel"), role: .cancel) {}
        } message: {
            if viewModel.connectedMonitors.isEmpty {
                Text(String(localized: "regenerate_pairing_alert_message"))
            } else {
                Text(String(localized: "regenerate_pairing_alert_detail"))
            }
        }
        .confirmationDialog(String(localized: "stop_camera", table: "Camera"), isPresented: $showStopCameraAlert, titleVisibility: .visible) {
            Button(String(localized: "stop"), role: .destructive) {
                dismiss()
                onStopCamera()
            }
            Button(String(localized: "cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "stop_camera_alert_message"))
        }
        .alert(String(localized: "error"), isPresented: $showNameUpdateError) {
            Button("OK") {
                showNameUpdateError = false
            }
        } message: {
            Text(String(localized: "camera_not_registered"))
        }
    }
    
    private var cameraNameEditor: some View {
        Form {
            Group {
                TextField(String(localized: "camera_name_placeholder"), text: $cameraName)
                    .frame(minHeight: 44)
                    .onSubmit(saveCameraName)
                Button(action: saveCameraName) {
                    Text(String(localized: "done")).frame(minWidth: 44, minHeight: 44)
                }
                .disabled(cameraName.isEmpty)
            }
            .listRowBackground(Color.mioSecondaryBg)
        }
        .navigationTitle(String(localized: "camera_name"))
        .onAppear { cameraName = viewModel.deviceName }
    }

    private func saveCameraName() {
        guard !cameraName.isEmpty else { return }
        guard viewModel.cameraId != nil else {
            showNameUpdateError = true
            return
        }
        let name = cameraName
        Task { await viewModel.updateDeviceName(name) }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).fixedSize()
                Spacer(minLength: 12)
                Text(value).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(value).font(.subheadline)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func alertToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).accessibilityHidden(true)
                Toggle(title, isOn: isOn)
                    .labelsHidden()
                    .accessibilityLabel(title)
                    .frame(minWidth: 44, minHeight: 44)
            }
        } else {
            Toggle(title, isOn: isOn).frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private var peopleCount: some View {
        if pairedCountLoaded {
            Text(String(format: String(localized: "people_count", table: "Camera"), viewModel.pairedMonitors.count))
                .font(.subheadline)
        }
    }

    private func disclosure(_ title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(Color.mioTextPrimary)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var qrCodeSheet: some View {
        NavigationStack {
            ScrollView {
                if let cameraId = viewModel.cameraId, let pairingCode = viewModel.pairingCode {
                    CameraPairingContent(cameraId: cameraId, pairingCode: pairingCode)
                        .frame(maxWidth: .infinity)
                        .padding(16)
                }
            }
            .background(Color.mioPrimary.ignoresSafeArea())
            .navigationTitle(String(localized: "qr_code_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "close")) { showQRCode = false }
                }
            }
        }
    }
}

#Preview {
    CameraSettingsSheet(viewModel: CameraViewModel()) {}
        .environmentObject(AuthenticationService.shared)
}
