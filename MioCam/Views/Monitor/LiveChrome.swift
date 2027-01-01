import SwiftUI

struct LiveChromeActions {
    let close: () -> Void
    let togglePiP: () -> Void
    let toggleAudio: () -> Void
    let setMic: (Bool) -> Void
    let savePhoto: () -> Void
    let showMore: () -> Void

    static let preview = Self(close: {}, togglePiP: {}, toggleAudio: {},
                              setMic: { _ in }, savePhoto: {}, showMore: {})
}

struct LiveChrome: View {
    let cameraName: String
    let batteryLevel: Int?
    let isAudioOn: Bool
    let isMicActive: Bool
    let isPiPAvailable: Bool
    let isLandscape: Bool
    let actions: LiveChromeActions
    var showsLiveControls = true
    var showsPhoto = true
    var soundEvent: CareEvent? = nil
    var audioStatus: LiveStatusOverlay? = nil

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @GestureState private var holdingMic = false
    @State private var dimmed = false
    @ScaledMetric(relativeTo: .caption2) private var controlSize: CGFloat = 56

    private var displayName: String {
        let suffix = "のカメラ"
        guard locale.language.languageCode?.identifier == "ja", cameraName.hasSuffix(suffix),
              cameraName.count > suffix.count else { return cameraName }
        return String(cameraName.dropLast(suffix.count))
    }

    var body: some View {
        Group {
            if #available(iOS 26, *), !reduceTransparency {
                GlassEffectContainer(spacing: 8) { timedLayout }
            } else {
                timedLayout
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, isLandscape ? 20 : 0)
        .padding(.bottom, isLandscape ? 20 : 22)
        // 横向きは上下の余白をそろえる。下端の余白（ホームバー）は中央だけなので、右端の操作とは重ならない
        .ignoresSafeArea(.container, edges: isLandscape ? .bottom : [])
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onChange(of: holdingMic) { if !$0 { actions.setMic(false) } }
        .onChange(of: showsLiveControls) { if !$0 && isMicActive { actions.setMic(false) } }
        .onDisappear { if isMicActive { actions.setMic(false) } }
    }

    private var timedLayout: some View {
        LiveSoundTimeline(event: soundEvent) { state in
            layout(state)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state != nil)
        }
    }

    private func layout(_ sound: SoundNoticeState?) -> some View {
        Group {
            if !showsLiveControls {
                closeButton.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if typeSize.isAccessibilitySize || audioStatus != nil {
                ScrollView {
                    VStack(spacing: 8) {
                        headerWithSound(sound)
                        audioStatus?.fixedSize(horizontal: false, vertical: true)
                        controlBar(vertical: typeSize.isAccessibilitySize || isLandscape)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else if isLandscape {
                HStack(spacing: 8) {
                    headerWithSound(sound).frame(maxHeight: .infinity, alignment: .top)
                    ViewThatFits(in: .vertical) {
                        controlBar(vertical: true)
                        ScrollView { controlBar(vertical: true) }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 8) {
                        headerWithSound(sound)
                        Spacer(minLength: 8)
                        controlBar(vertical: false)
                    }
                    ScrollView {
                        VStack(spacing: 8) {
                            headerWithSound(sound)
                            controlBar(vertical: false)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func headerWithSound(_ sound: SoundNoticeState?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let sound {
                LiveSoundBadge(state: sound).transition(.opacity)
            }
        }
    }

    @ViewBuilder private var header: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                HStack {
                    closeButton
                    Spacer()
                    pipButton
                }
                nameBadge
            }
        } else {
            HStack(spacing: 8) {
                closeButton
                Spacer(minLength: 0)
                nameBadge
                Spacer(minLength: 0)
                pipButton
                if isLandscape || !isPiPAvailable {
                    Spacer().frame(width: 44)
                }
            }
        }
    }

    private var closeButton: some View {
        iconButton("xmark", label: String(localized: "close", table: "Live"), action: actions.close)
    }

    @ViewBuilder private var pipButton: some View {
        if !isLandscape && isPiPAvailable {
            iconButton("pip.enter", label: String(localized: "pip", table: "Live"), action: actions.togglePiP)
        }
    }

    private var nameBadge: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8))
                                                  : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Circle().fill(Color(red: 1, green: 90.0 / 255, blue: 79.0 / 255))
                .frame(width: 8, height: 8)
                .fixedSize()
                .opacity(dimmed && !reduceMotion ? 0.4 : 1)
                .task(id: reduceMotion) {
                    dimmed = false
                    guard !reduceMotion else { return }
                    while !Task.isCancelled {
                        withAnimation(.easeInOut(duration: 1.2)) { dimmed.toggle() }
                        do { try await Task.sleep(nanoseconds: 1_200_000_000) }
                        catch { return }
                    }
                }
            Text(displayName)
                .font(.callout.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            battery
        }
        .padding(.horizontal, 15)
        .frame(minHeight: 44)
        .modifier(LiveSurface(shape: Capsule()))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(batteryLevel.map {
            String(format: String(localized: "live_battery", table: "Live"), cameraName, $0)
        } ?? String(format: String(localized: "live_name", table: "Live"), cameraName))
    }

    @ViewBuilder private var battery: some View {
        if let batteryLevel {
            BatteryBadge(level: batteryLevel, showsPercent: batteryLevel <= 20)
        }
    }

    @ViewBuilder private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body)
                .frame(width: 44, height: 44)
                .modifier(LiveSurface(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func controlBar(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6))
                              : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            Button(action: actions.toggleAudio) {
                control(isAudioOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                        title: String(localized: "sound", table: "Live"))
            }
            .accessibilityValue(stateLabel(isAudioOn))

            Button {} label: {
                control(isMicActive ? "mic.badge.plus" : "mic.fill",
                        title: String(localized: "talk", table: "Live"), talk: true)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($holdingMic) { _, holding, _ in holding = true }
                    .onChanged { _ in if !isMicActive { actions.setMic(true) } }
                    .onEnded { _ in actions.setMic(false) }
            )
            .accessibilityValue(stateLabel(isMicActive))
            .accessibilityAction { actions.setMic(!isMicActive) }

            if showsPhoto {
                Button(action: actions.savePhoto) {
                    control("camera", title: String(localized: "photo", table: "Live"))
                }
            }

            Button(action: actions.showMore) {
                control("ellipsis", title: String(localized: "more", table: "Live"))
            }
        }
        .buttonStyle(.plain)
        .padding(6)
        // iPad で間隔が開きすぎないよう、iPhone の幅を上限にする
        .frame(maxWidth: vertical ? nil : 420, maxHeight: vertical && isLandscape && !typeSize.isAccessibilitySize ? 420 : nil)
        .modifier(LiveSurface(shape: RoundedRectangle(cornerRadius: 34)))
    }

    /// 丸の中にアイコンと文字を収めたボタン。丸の全体を押せる
    private func control(_ symbol: String, title: String, talk: Bool = false) -> some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .frame(height: controlSize * 0.38)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
        .frame(width: controlSize, height: controlSize)
        .background {
            if talk {
                Circle().fill(isMicActive ? Color(red: 140.0 / 255, green: 57.0 / 255, blue: 13.0 / 255)
                                          : Color.mioAccent)
                    .environment(\.colorScheme, .light)
            } else {
                Circle().fill(.white.opacity(0.12))
            }
        }
        .contentShape(Circle())
        // 縦向きは幅、横向きは高さに均等に並べ、ボタンの間隔の感覚をそろえる
        .frame(maxWidth: isLandscape || typeSize.isAccessibilitySize ? nil : .infinity,
               maxHeight: isLandscape && !typeSize.isAccessibilitySize ? .infinity : nil)
    }

    private func stateLabel(_ enabled: Bool) -> String {
        enabled ? String(localized: "on", table: "Live") : String(localized: "off", table: "Live")
    }
}

/// 映像に重ねる部品の地。ガラスは部品そのものに付ける。
/// `background` の中に置くと、`GlassEffectContainer` がガラスをアイコンの手前に描き、タップも届かなくなる
struct LiveSurface<Surface: InsettableShape>: ViewModifier {
    let shape: Surface

    func body(content: Content) -> some View {
        content
            .mioGlass(in: shape, overLiveVideo: true)
            .overlay {
                shape.strokeBorder(.white.opacity(0.44), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}
