import SwiftUI
import UIKit

struct LiveOverlay: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var viewModel: MonitorViewModel
    let cameraLink: MonitorLinkModel
    let onClose: () -> Void
    var controlsVisible = true
    var isLandscape = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var showingMore = false
    @State private var showingPhotoResult = false
    @State private var showingSavedPhoto = false
    @State private var showingCloseConfirmation = false
    @State private var isSavingPhoto = false

    private var camera: CameraModel? { viewModel.cameraStatuses[cameraLink.cameraId] }

    private var showsLiveControls: Bool {
        session.phase == .live && session.offlineMessage == nil && session.errorMessage == nil
            && (session.videoTrack != nil || session.isAudioOnly)
    }

    private var soundEvent: CareEvent? { viewModel.latestEvents[cameraLink.cameraId] }

    var body: some View {
        ZStack {
            if session.isAudioOnly {
                Color.mioPrimary
            }
            if controlsVisible {
                LiveChrome(
                    cameraName: cameraLink.resolvedCameraName(deviceName: camera?.deviceName),
                    batteryLevel: camera?.batteryLevel,
                    isAudioOn: session.isCameraAudioEnabled && !session.isSpeakerMuted,
                    isMicActive: session.isMicActive,
                    isPiPAvailable: session.isPiPAvailable && !session.isAudioOnly,
                    isLandscape: isLandscape,
                    actions: LiveChromeActions(
                        close: { showingCloseConfirmation = true },
                        togglePiP: session.togglePiP,
                        toggleAudio: toggleAudio,
                        setMic: session.setMic,
                        savePhoto: savePhoto,
                        showMore: { showingMore = true }
                    ),
                    showsLiveControls: showsLiveControls,
                    showsPhoto: session.videoTrack != nil && !session.isAudioOnly,
                    soundEvent: showsLiveControls && !session.isAudioOnly ? soundEvent : nil,
                    audioStatus: session.isAudioOnly && showsLiveControls ? LiveStatusOverlay(session: session, soundEvent: soundEvent, isLandscape: isLandscape) : nil
                )
            }
            if !controlsVisible && showsLiveControls && !session.isAudioOnly {
                LiveSoundTimeline(event: soundEvent) { state in
                    ZStack(alignment: .topLeading) {
                        if let state, state.isNew {
                            LiveSoundBadge(state: state).transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state?.isNew == true)
                }
                // ヘッダーが隠れても札の位置をそろえる。
                .padding(.leading, 12)
                .padding(.top, 44 + 8 + (isLandscape ? 20 : 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.colorScheme, .dark)
                .allowsHitTesting(false)
            }
            if !(controlsVisible && session.isAudioOnly && showsLiveControls) {
                LiveStatusOverlay(session: session, soundEvent: session.isAudioOnly && showsLiveControls ? soundEvent : nil,
                                  isLandscape: isLandscape)
                    .padding(.top, showsLiveControls ? 0 : 44)
            }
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
        .onChange(of: soundEvent?.id) { _ in
            guard showsLiveControls,
                  let state = SoundNoticeState.resolve(event: soundEvent, now: Date()),
                  state.isNew else { return }
            UIAccessibility.post(notification: .announcement, argument: state.name)
        }
        .sheet(isPresented: $showingMore) {
            LiveMoreSheet(session: session, viewModel: viewModel, cameraLink: cameraLink, onDisconnect: onClose)
        }
        .confirmationDialog(String(localized: "end_live", table: "Live"), isPresented: $showingCloseConfirmation) {
            Button(String(localized: "end", table: "Live"), role: .destructive, action: onClose)
        }
        .alert(photoMessage, isPresented: $showingPhotoResult) {
            if case .denied = session.photoResult {
                Button(String(localized: "open_settings", table: "Monitor")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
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
