import SwiftUI

struct LiveMoreSheet: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var viewModel: MonitorViewModel
    let cameraLink: MonitorLinkModel
    let onDisconnect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingCameraInformation = false
    @State private var selectedSound: SoundscapeKind = .lullaby
    @State private var volumeDraft: Double?
    @State private var pending: CameraControl?
    @State private var timeout: Task<Void, Never>?
    @State private var isSending = false
    @State private var failed = false

    private var camera: CameraModel? { viewModel.cameraStatuses[cameraLink.cameraId] }

    private var actual: CameraControl {
        CameraControl(facing: camera?.facing ?? .back, torch: camera?.isTorchOn ?? false,
                      soundscape: camera?.soundscape, volume: camera?.soundscapeVolume ?? 0.5)
    }

    private var canControl: Bool { camera?.heartbeatAt != nil && pending == nil }

    var body: some View {
        let isCameraAudioEnabled = session.isCameraAudioEnabled
        NavigationStack {
            Form {
                Group {
                    Section {
                        Picker(selection: Binding(get: { actual.facing }, set: { facing in
                            request {
                                $0.facing = facing
                                if facing == .front { $0.torch = false }
                            }
                        })) {
                            Text(String(localized: "front", table: "Live")).tag(CameraFacing.front)
                            Text(String(localized: "back", table: "Live")).tag(CameraFacing.back)
                        } label: {
                            Text(String(localized: "facing", table: "Live")).frame(minHeight: 44)
                        }
                        .disabled(!canControl)

                        Toggle(isOn: Binding(get: { actual.torch }, set: { enabled in
                            request { $0.torch = enabled }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(String(localized: "light", table: "Live"))
                                if camera?.heartbeatAt != nil && camera?.isTorchAvailable != true {
                                    Text(camera?.facing == .front
                                         ? String(localized: "light_back_only", table: "Live")
                                         : String(localized: "light_unavailable", table: "Live"))
                                        .font(.footnote)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .tint(Color.mioSuccess)
                        .disabled(!canControl || camera?.isTorchAvailable != true)

                        Toggle(isOn: Binding(get: { session.isAudioOnly }, set: { session.setAudioOnly($0) })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(String(localized: "audio_only", table: "Live"))
                                Text(String(localized: "audio_only_hint", table: "Live"))
                                    .font(.footnote).foregroundStyle(Color.mioTextSecondary)
                            }
                            .frame(minHeight: 44)
                        }
                        .tint(Color.mioSuccess)

                        soundControls.disabled(!canControl)

                        if camera != nil && camera?.heartbeatAt == nil {
                            Text(String(localized: "update_camera", table: "Live")).font(.footnote)
                        }
                        if pending != nil {
                            ProgressView { Text(String(localized: "applying", table: "Live")) }
                        }
                    }

                    Section {
                        Button {
                            dismiss()
                            DeepLinkRouter.shared.pending = .records
                        } label: {
                            HStack {
                                Text(String(localized: "records", table: "Live"))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color.mioTextSecondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                        }
                        Button {
                            showingCameraInformation = true
                        } label: {
                            Text(String(localized: "camera_info", table: "Live")).frame(minHeight: 44)
                        }
                    }
                }
                .listRowBackground(Color.mioSecondaryBg)
            }
            .scrollContentBackground(.hidden)
            .background(Color.mioPrimary)
            .foregroundStyle(Color.mioTextPrimary)
            .tint(Color.mioAccentSub)
            .navigationTitle(String(localized: "more", table: "Live"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Text(String(localized: "close", table: "Live"))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
            .alert(String(localized: "control_failed", table: "Live"), isPresented: $failed) {
                Button(String(localized: "ok", table: "Live"), role: .cancel) {}
            }
            .onChange(of: actual) { _ in acknowledge() }
        }
        .sheet(isPresented: $showingCameraInformation) {
            MonitorSettingsSheet(
                viewModel: viewModel,
                cameraLink: cameraLink,
                cameraInfo: camera,
                isCameraAudioEnabled: isCameraAudioEnabled,
                onCameraAudioEnabledChange: { enabled in
                    Task { await session.setCameraAudio(enabled) }
                },
                onDisconnect: onDisconnect
            )
        }
    }

    private var soundControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "soundscapes", table: "Live")).font(.body.weight(.semibold))
            ViewThatFits(in: .horizontal) {
                HStack { soundPicker; playbackButton }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { soundPicker; playbackButton }
            }
            Text(String(localized: "volume", table: "Live")).font(.footnote)
            Slider(value: Binding(get: { volumeDraft ?? actual.volume }, set: { volumeDraft = $0 }),
                   in: 0...1, onEditingChanged: { editing in
                if !editing, let volume = volumeDraft {
                    volumeDraft = nil
                    request { $0.volume = volume }
                }
            })
            .frame(minHeight: 44)
            .accessibilityLabel(String(localized: "volume", table: "Live"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: request { $0.volume = min(1, $0.volume + 0.1) }
                case .decrement: request { $0.volume = max(0, $0.volume - 0.1) }
                @unknown default: break
                }
            }
        }
    }

    private var soundPicker: some View {
        Picker(selection: Binding(get: { actual.soundscape ?? selectedSound }, set: { sound in
            selectedSound = sound
            if actual.soundscape != nil { request { $0.soundscape = sound } }
        })) {
            Text(String(localized: "lullaby", table: "Live")).tag(SoundscapeKind.lullaby)
            Text(String(localized: "white_noise", table: "Live")).tag(SoundscapeKind.whiteNoise)
        } label: {
            Text(String(localized: "track", table: "Live"))
        }
        .labelsHidden()
        .frame(minHeight: 44)
    }

    private var playbackButton: some View {
        Button {
            request { $0.soundscape = $0.soundscape == nil ? selectedSound : nil }
        } label: {
            Text(actual.soundscape == nil
                 ? String(localized: "play", table: "Live")
                 : String(localized: "stop", table: "Live"))
                .fontWeight(.semibold)
                .foregroundStyle(canControl ? Color.mioAccentSub : Color.mioTextSecondary)
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
    }

    private func request(_ update: (inout CameraControl) -> Void) {
        guard canControl else { return }
        var control = actual
        update(&control)
        guard control != actual else { return }
        pending = control
        isSending = true

        Task { @MainActor in
            do {
                try await CameraControlService.shared.send(control, cameraId: cameraLink.cameraId)
                isSending = false
                acknowledge()
            } catch {
                isSending = false
                pending = nil
                failed = true
                return
            }
            guard pending != nil else { return }
            timeout = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 10_000_000_000) }
                catch { return }
                pending = nil
                failed = true
            }
        }
    }

    private func acknowledge() {
        if !isSending, pending == actual {
            timeout?.cancel()
            timeout = nil
            pending = nil
        }
    }
}
