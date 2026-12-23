import SwiftUI

private struct MioGlass<Surface: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: Surface
    let overLiveVideo: Bool

    private let liveBackground = Color(red: 22.0 / 255, green: 22.0 / 255, blue: 24.0 / 255)

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(overLiveVideo ? liveBackground : Color.mioSecondaryBg, in: shape)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(overLiveVideo ? .regular.tint(liveBackground.opacity(0.85)) : .regular, in: shape)
        } else if overLiveVideo {
            content
                .background(liveBackground.opacity(0.38), in: shape)
                .background(.ultraThinMaterial, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    /// 映像に重ねる操作の背景。複数のガラス操作は呼び出し側でまとめる。
    func mioGlass<Surface: Shape>(in shape: Surface, overLiveVideo: Bool = false) -> some View {
        modifier(MioGlass(shape: shape, overLiveVideo: overLiveVideo))
    }
}
