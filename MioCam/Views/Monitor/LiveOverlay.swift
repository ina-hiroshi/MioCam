import SwiftUI
import UIKit

struct LiveOverlay: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var viewModel: MonitorViewModel
    let cameraLink: MonitorLinkModel
    let onClose: () -> Void

    @State private var showingMore = false
    @State private var showingPhotoResult = false
    @State private var showingSavedPhoto = false
    @State private var showingCloseConfirmation = false
    @State private var isSavingPhoto = false

    private var camera: CameraModel? { viewModel.cameraStatuses[cameraLink.cameraId] }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if session.isAudioOnly {
                    Color.mioPrimary
                }
                LiveChrome(
                    cameraName: cameraLink.resolvedCameraName(deviceName: camera?.deviceName),
                    batteryLevel: camera?.batteryLevel,
                    isAudioOn: session.isCameraAudioEnabled && !session.isSpeakerMuted,
                    isMicActive: session.isMicActive,
                    isPiPAvailable: session.isPiPAvailable,
                    isLandscape: geometry.size.width > geometry.size.height,
                    actions: LiveChromeActions(
                        close: { showingCloseConfirmation = true },
                        togglePiP: session.togglePiP,
                        toggleAudio: toggleAudio,
                        setMic: session.setMic,
                        savePhoto: savePhoto,
                        showMore: { showingMore = true }
                    )
                )
                LiveStatusOverlay(session: session)
                if showingSavedPhoto {
                    Text(String(localized: "photo_saved", table: "Live"))
                        .font(.body)
                        .foregroundStyle(Color.mioTextPrimary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.mioPrimary, in: RoundedRectangle(cornerRadius: 12))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
        }
        .sheet(isPresented: $showingMore) {
            LiveMoreSheet(session: session, viewModel: viewModel, cameraLink: cameraLink)
        }
        .confirmationDialog(String(localized: "end_live", table: "Live"), isPresented: $showingCloseConfirmation) {
            Button(String(localized: "end", table: "Live"), role: .destructive, action: onClose)
        }
        .alert(photoMessage, isPresented: $showingPhotoResult) {
            Button(String(localized: "ok", table: "Live"), role: .cancel) {}
        }
    }

    private func toggleAudio() {
        if session.isCameraAudioEnabled {
            session.toggleSpeaker()
        } else {
            Task { await session.setCameraAudio(true) }
        }
    }

    private func savePhoto() {
        guard session.phase == .live, !session.isAudioOnly, !isSavingPhoto else { return }
        isSavingPhoto = true
        Task { @MainActor in
            await session.savePhoto()
            if case .saved = session.photoResult {
                showingSavedPhoto = true
                UIAccessibility.post(notification: .announcement,
                                     argument: String(localized: "photo_saved", table: "Live"))
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                showingSavedPhoto = false
            } else {
                showingPhotoResult = session.photoResult != nil
            }
            isSavingPhoto = false
        }
    }

    private var photoMessage: String {
        switch session.photoResult {
        case .saved: return String(localized: "photo_saved", table: "Live")
        case .denied: return String(localized: "photo_denied", table: "Live")
        case .failed: return String(localized: "photo_failed", table: "Live")
        case nil: return ""
        }
    }
}
