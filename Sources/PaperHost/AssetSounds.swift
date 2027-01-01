import AVFAudio
import Foundation
import PaperEngine

/// Plays a document sound from its original bytes on either host. A second trigger
/// restarts the same clip, while a different clip can play alongside it.
public final class AssetSounds {
    private var playing: [String: AVAudioPlayer] = [:]
    /// Imported Sound Kits' players, each on its own as Origami keys them.
    private var origami: [OrigamiSoundPlayer: AVAudioPlayer] = [:]

    public init() {}

    /// Returns false when the device should handle a built-in sound name.
    public func play(_ name: String, volume: Double, assets: [String: Data]) -> Bool {
        guard let data = assets[name] else { return false }
        playing.removeValue(forKey: name)?.stop()
        playing = playing.filter { $0.value.isPlaying }
        if let player = try? AVAudioPlayer(data: data) {
            player.volume = Float(volume)
            if player.play() { playing[name] = player }
        }
        return true
    }

    /// Does what an imported Sound Kit asks of one of its players. Only the document's
    /// own sounds play; a name it does not hold plays nothing.
    public func perform(_ sound: OrigamiSound, for player: OrigamiSoundPlayer, assets: [String: Data]) {
        switch sound {
        case let .play(name, volume):
            origami.removeValue(forKey: player)?.stop()
            origami = origami.filter { $0.value.isPlaying }
            guard let data = assets[name], let audio = try? AVAudioPlayer(data: data) else { return }
            audio.volume = Float(volume)
            if audio.play() { origami[player] = audio }
        case .pause:
            origami[player]?.pause()
        case let .volume(volume):
            origami[player]?.volume = Float(volume)
        case .stop:
            origami.removeValue(forKey: player)?.stop()
        }
    }

    public func stop() {
        for player in playing.values { player.stop() }
        playing.removeAll()
        for player in origami.values { player.stop() }
        origami.removeAll()
    }
}
