import SwiftUI

struct LiveStatusOverlay: View {
    @ObservedObject var session: LiveSession
    var soundEvent: CareEvent? = nil
    var isLandscape = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    static func isRequired(for session: LiveSession) -> Bool {
        session.phase != .live || session.isAudioOnly || session.offlineMessage != nil
            || session.errorMessage != nil || (session.hasEverConnected && session.videoTrack == nil)
    }

    var body: some View {
        if Self.isRequired(for: session) {
            LiveSoundTimeline(event: soundEvent) { sound in
                ViewThatFits(in: .vertical) {
                    card(sound).fixedSize(horizontal: false, vertical: true)
                    ScrollView { card(sound).frame(maxWidth: .infinity) }
                }
                .padding(.horizontal, 12)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: sound != nil)
            }
        }
    }

    private func card(_ sound: SoundNoticeState?) -> some View {
        VStack(spacing: 12) {
            if let message = session.offlineMessage {
                Label(message, systemImage: "exclamationmark.circle")
                retryButton
            } else if let message = session.errorMessage {
                Label(message, systemImage: "exclamationmark.circle")
                retryButton
            } else {
                switch session.phase {
                case .connecting:
                    ProgressView { Text(String(localized: "connecting", table: "Live")) }
                case .reconnecting:
                    ProgressView { Text(String(localized: "reconnecting", table: "Live")) }
                case .timedOut:
                    Label(String(localized: "timed_out", table: "Live"), systemImage: "clock")
                    retryButton
                case .live where session.isAudioOnly:
                    if let sound {
                        LiveSoundPanel(state: sound, isLandscape: isLandscape).transition(.opacity)
                    }
                    Label(String(localized: "audio_only_status", table: "Live"), systemImage: "waveform")
                    Button { session.setAudioOnly(false) } label: {
                        Text(String(localized: "restore_video", table: "Live")).frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                case .live:
                    ProgressView { Text(String(localized: "connecting", table: "Live")) }
                }
            }
        }
        .font(.body)
        .multilineTextAlignment(.center)
        .foregroundStyle(Color.mioTextPrimary)
        .tint(Color.mioTextPrimary)
        .padding(16)
        .background(Color.mioPrimary, in: RoundedRectangle(cornerRadius: 20))
        // 映像の上の部品なので、端末のライト・ダークに関係なく暗い見た目にする
        .environment(\.colorScheme, .dark)
    }

    private var retryButton: some View {
        Button { session.retry() } label: {
            Text(String(localized: "retry", table: "Live")).frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
    }
}
