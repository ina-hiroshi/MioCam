import SwiftUI

private struct MioGlass<Surface: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: Surface

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color.mioSecondaryBg, in: shape)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    /// 映像に重ねる操作の背景。複数のガラス操作は呼び出し側でまとめる。
    func mioGlass<Surface: Shape>(in shape: Surface) -> some View {
        modifier(MioGlass(shape: shape))
    }
}
