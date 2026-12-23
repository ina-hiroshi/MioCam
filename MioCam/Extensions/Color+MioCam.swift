//
//  Color+MioCam.swift
//  MioCam
//
//  Created on 2026-02-06.
//

import SwiftUI

extension Color {
    // MARK: - Background Colors
    
    /// プライマリ背景色（ライト: #FFF8F0, ダーク: #1C1C1E）
    static let mioPrimary = Color("MioPrimary")
    
    /// セカンダリ背景色（ライト: #FFFFFF, ダーク: #2C2C2E）
    static let mioSecondaryBg = Color("MioSecondaryBg")
    
    // MARK: - Text Colors
    
    /// プライマリテキスト色（ライト: #2D2D2D, ダーク: #F5F5F5）
    static let mioTextPrimary = Color("MioTextPrimary")
    
    /// セカンダリテキスト色（ライト: #6B6460, ダーク: #B9B2AD）
    static let mioTextSecondary = Color("MioTextSecondary")
    
    // MARK: - Accent Colors
    
    /// アクセントカラー（メイン）（ライト: #B34E14, ダーク: #FFB088）
    static let mioAccent = Color("MioAccent")
    
    /// アクセントカラー（サブ）（ライト: #1F7474, ダーク: #8ED8D8）
    static let mioAccentSub = Color("MioAccentSub")
    
    /// アクセント色の上の文字色（ライト: #FFFFFF, ダーク: #1C1C1E）
    static let mioOnAccent = Color("MioOnAccent")

    // MARK: - Status Colors
    
    /// 成功/オンライン色（ライト: #1F7A3E, ダーク: #7BD69A）
    static let mioSuccess = Color("MioSuccess")
    
    /// 警告色（ライト: #795900, ダーク: #F2C94C）
    static let mioWarning = Color("MioWarning")
    
    /// エラー/オフライン色（ライト: #C22F2F, ダーク: #FF8A80）
    static let mioError = Color("MioError")
}
