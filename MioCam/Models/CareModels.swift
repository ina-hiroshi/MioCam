//
//  CareModels.swift
//  MioCam
//
//  泣き声・鳴き声の記録、カメラの遠隔操作、カメラ側で流す音のモデル
//

import Foundation

/// 検知する音の種類（Firestore には rawValue で保存する）
enum CareSoundKind: String, Codable, CaseIterable, Sendable {
    case cry
    case bark
    case meow

    /// 鳴き声（ペット）か
    var isPet: Bool { self != .cry }
}

/// `/cameras/{cameraId}/events/{eventId}`
struct CareEvent: Identifiable, Equatable, Sendable {
    let id: String
    let cameraId: String
    let kind: CareSoundKind
    let occurredAt: Date
}

/// カメラ側の端末で流す音
enum SoundscapeKind: String, Codable, CaseIterable, Sendable {
    case lullaby
    case whiteNoise
}

enum CameraFacing: String, Codable, Sendable {
    case back
    case front
}

/// `/cameras/{cameraId}/controls/current`。モニターからカメラへの操作の依頼
struct CameraControl: Equatable, Sendable {
    var facing: CameraFacing = .back
    var torch: Bool = false
    /// nil は停止
    var soundscape: SoundscapeKind?
    /// 0...1
    var volume: Double = 0.5

    func canToggleTorch(available: Bool?) -> Bool {
        torch || (facing == .back && available == true)
    }
}
