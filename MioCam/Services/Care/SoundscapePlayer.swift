import AVFoundation

@MainActor
final class SoundscapePlayer {
    private var player: AVAudioPlayer?
    private(set) var kind: SoundscapeKind?
    private(set) var volume = 0.5

    func apply(_ kind: SoundscapeKind?, volume: Double) {
        self.volume = volume.isFinite ? min(1, max(0, volume)) : 0.5
        if let kind, kind == self.kind, let player, player.isPlaying {
            player.volume = Float(self.volume)
            return
        }
        stop()
        guard let kind else { return }
        let name = kind == .lullaby ? "lullaby" : "white_noise"
        guard let url = Bundle.main.url(forResource: name, withExtension: "caf") else {
            print("音源が見つかりません: \(name)")
            return
        }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.numberOfLoops = -1
            player.volume = Float(self.volume)
            guard player.play() else {
                print("音源を再生できません: \(name)")
                return
            }
            self.player = player
            self.kind = kind
        } catch {
            print("音源の再生エラー: \(error)")
        }
    }

    func stop() {
        player?.stop()
        player = nil
        kind = nil
    }
}
