//
//  MonitorModeView.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import SwiftUI
import FirebaseFirestore

/// モニターモード画面
struct MonitorModeView: View {
    @EnvironmentObject var authService: AuthenticationService
    @EnvironmentObject var subscriptionService: SubscriptionService
    @EnvironmentObject var consentService: ConsentService
    @StateObject private var viewModel = MonitorViewModel()
    @State private var showQRScanner = false
    @State private var pairingError: String?
    @State private var showPairingError = false
    @State private var isPairing = false
    @State private var selectedCameraLink: MonitorLinkModel?
    @State private var allowMonitorMainFlow = UserEngagementStore.shared.hasCompletedMonitorRoleOnboarding
    @State private var showMonitorOnboarding = false
    
    @ObservedObject private var router = DeepLinkRouter.shared
    @State private var didLoadCameras = false
    @State private var showRecords = false

    var body: some View {
        cameraListView
        .navigationTitle(String(localized: "cameras_title", table: "Monitor"))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showQRScanner = true
                } label: {
                    ScanQRToolbarLabel()
                }
            }
        }
        .foregroundStyle(Color.mioTextPrimary)
        .onChange(of: router.pending) { _ in openPendingLink() }
        .onChange(of: selectedCameraLink != nil) { _ in openPendingLink() }
        .onChange(of: showRecords) { _ in openPendingLink() }
        .onChange(of: showQRScanner) { _ in openPendingLink() }
        .sheet(isPresented: $showRecords) {
            NavigationStack {
                RecordsView(viewModel: viewModel, cameraNames: cameraNames)
            }
        }
        .onAppear {
            if !allowMonitorMainFlow {
                showMonitorOnboarding = true
            }
        }
        .task(id: allowMonitorMainFlow) {
            guard allowMonitorMainFlow else { return }
            guard let userId = authService.currentUser?.uid else { return }
            viewModel.isLoading = true
            await viewModel.loadPairedCameras(monitorUserId: userId)
            viewModel.startObservingPairedCameras(monitorUserId: userId)
            didLoadCameras = viewModel.errorMessage == nil
            openPendingLink()
        }
        .fullScreenCover(isPresented: $showMonitorOnboarding) {
            RoleOnboardingView(role: .monitor) {
                UserEngagementStore.shared.markMonitorOnboardingComplete()
                showMonitorOnboarding = false
                allowMonitorMainFlow = true
            }
        }
        .onDisappear {
            viewModel.stopObservingPairedCameras()
        }
        .fullScreenCover(isPresented: $showQRScanner) {
            QRScannerView { cameraId, pairingCode in
                Task { await pairCamera(cameraId: cameraId, pairingCode: pairingCode) }
            }
        }
        .fullScreenCover(item: $selectedCameraLink) { link in
            LiveView(viewModel: viewModel, cameraLink: link) {
                selectedCameraLink = nil
                // モニター切り替え（ライブ視聴終了）の節目でインタースティシャル広告を検討表示
                InterstitialAdService.shared.presentIfEligible(
                    shouldShowAds: subscriptionService.shouldShowAds,
                    canRequestAds: consentService.canRequestAds,
                    isMobileAdsReady: consentService.isMobileAdsReady,
                    from: UIApplication.topViewControllerForAds()
                )
            }
            .environmentObject(authService)
            .environmentObject(subscriptionService)
            .environmentObject(consentService)
        }
        .alert(String(localized: "pairing_error"), isPresented: $showPairingError) {
            Button("OK") {
                pairingError = nil
                showPairingError = false
            }
        } message: {
            if let error = pairingError {
                Text(error)
            }
        }
        .alert(String(localized: "error"), isPresented: .init(
            get: { !showRecords && viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            if let msg = viewModel.errorMessage {
                Text(msg)
            }
        }
    }
    
    /// 同じcameraIdの重複を排除（最も新しいpairedAtのリンクを優先）
    private var uniquePairedCameras: [MonitorLinkModel] {
        var seen: Set<String> = []
        return viewModel.pairedCameras
            .filter { link in
                if seen.contains(link.cameraId) { return false }
                seen.insert(link.cameraId)
                return true
            }
    }
    
    private var cameraNames: [String: String] {
        Dictionary(uniqueKeysWithValues: uniquePairedCameras.map { link in
            (link.cameraId, link.resolvedCameraName(deviceName: viewModel.cameraStatuses[link.cameraId]?.deviceName))
        })
    }

    private var cameraListView: some View {
        List {
            Section {
                if isPairing || viewModel.isLoading {
                    ProgressView(isPairing ? String(localized: "pairing_in_progress") : String(localized: "loading"))
                        .listRowBackground(Color.mioSecondaryBg)
                } else if uniquePairedCameras.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "no_paired_cameras"))
                        Button(String(localized: "scan_qr", table: "Monitor")) { showQRScanner = true }
                            .frame(minHeight: 44)
                    }
                    .listRowBackground(Color.mioSecondaryBg)
                }
                ForEach(uniquePairedCameras, id: \.cameraId) { link in
                    let status = viewModel.cameraStatuses[link.cameraId]
                    let isOnline = link.isActive && status?.isOnline == true
                    Button {
                        selectedCameraLink = link
                    } label: {
                        CameraRow(
                            name: link.resolvedCameraName(deviceName: status?.deviceName),
                            isOnline: isOnline,
                            batteryLevel: status?.batteryLevel,
                            latest: viewModel.latestEvents[link.cameraId],
                            lastSeen: status?.lastSeenAt?.dateValue()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isOnline || isPairing)
                    .listRowBackground(Color.mioSecondaryBg)
                }
            }
            Section {
                Button {
                    showRecords = true
                } label: {
                    HStack(spacing: 10) {
                        Label(String(localized: "records_link", table: "Monitor"), systemImage: "list.bullet.rectangle")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 50)
                }
                .listRowBackground(Color.mioSecondaryBg)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.mioPrimary.ignoresSafeArea())
        .tint(.mioTextPrimary)
    }

    private func openPendingLink() {
        guard allowMonitorMainFlow, !showMonitorOnboarding, !showQRScanner,
              selectedCameraLink == nil, !showRecords, let pending = router.pending else { return }
        switch pending {
        case .records:
            router.pending = nil
            showRecords = true
        case .camera(let id):
            guard didLoadCameras else { return }
            router.pending = nil
            selectedCameraLink = uniquePairedCameras.first { $0.cameraId == id && $0.isActive }
        }
    }

    // MARK: - ペアリング処理
    
    private func pairCamera(cameraId: String, pairingCode: String) async {
        guard let userId = authService.currentUser?.uid else { return }
        isPairing = true
        pairingError = nil
        
        do {
            _ = try await viewModel.pairWithCamera(
                cameraId: cameraId,
                pairingCode: pairingCode,
                monitorUserId: userId
            )
        } catch {
            pairingError = error.localizedDescription
            showPairingError = true
        }
        
        isPairing = false
    }
}

#Preview {
    NavigationStack {
        MonitorModeView()
            .environmentObject(AuthenticationService.shared)
            .environmentObject(SubscriptionService.shared)
            .environmentObject(ConsentService.shared)
    }
}

struct ScanQRToolbarLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private let title = String(localized: "scan_qr", table: "Monitor")

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                Label(title, systemImage: "qrcode.viewfinder")
                    .fixedSize()
            }
            Image(systemName: "qrcode.viewfinder")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.mioTextPrimary)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(title)
    }
}
