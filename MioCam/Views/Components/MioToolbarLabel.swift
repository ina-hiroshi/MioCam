import SwiftUI

/// 画面の右上に置く、印と文字のボタンの中身。文字がとても大きいときは印だけにする。
/// ナビゲーションバーの Label は印だけになるため、HStack で組む
struct MioToolbarLabel: View {
    let title: String
    let systemImage: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            if !typeSize.isAccessibilitySize {
                Text(title).fixedSize()
            }
        }
        .font(.body)
        .foregroundStyle(Color.mioAccentSub)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
}
