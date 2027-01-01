import AVFoundation
import Foundation
import PaperEngine

/// One voice owns one utterance. Replacing it cannot enqueue speech behind an old
/// utterance or attribute its late delegate calls to a new one.
protocol OrigamiSpeechVoice: AnyObject {
    func speak(text: String, language: String?, report: @escaping (NSRange?) -> Void)
    func pause() -> Bool
    func resume() -> Bool
    func stop()
}

@MainActor
private final class SystemSpeechVoice: NSObject, OrigamiSpeechVoice, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var report: ((NSRange?) -> Void)?

    func speak(text: String, language: String?, report: @escaping (NSRange?) -> Void) {
        let utterance = AVSpeechUtterance(string: text)
        if let language { utterance.voice = AVSpeechSynthesisVoice(language: language) }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        self.report = report
        synthesizer.delegate = self
        synthesizer.speak(utterance)
    }

    func pause() -> Bool { synthesizer.pauseSpeaking(at: .immediate) }
    func resume() -> Bool { synthesizer.continueSpeaking() }

    func stop() {
        report = nil
        synthesizer.delegate = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                       utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in self?.report?(range) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in self?.report?(nil) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in self?.report?(nil) }
    }
}

/// DRTTSManager's Play is a level: pause while off, resume while on. Completion
/// does not loop. Delegate callbacks wake the graph instead of polling for words.
final class OrigamiSpeechPlayers {
    private typealias Speech = OrigamiSpeechSynthesis
    private struct Player {
        let request: Speech.Request
        let voice: any OrigamiSpeechVoice
        var playing = true
    }

    var makeVoice: () -> any OrigamiSpeechVoice = { SystemSpeechVoice() }
    private var players: [Speech.Key: Player] = [:]
    // Each AVSpeechSynthesizer owns system resources, even when paused. Don't
    // let a large imported loop create thousands or queue rows to speak later.
    static let voiceLimit = 16

    isolated deinit {
        for player in players.values { player.voice.stop() }
    }

    func stop(runtime: Runtime) {
        guard !players.isEmpty else { return }
        for player in players.values {
            player.request.finish()
            player.voice.stop()
        }
        players.removeAll()
        runtime.setNeedsFrame()
    }

    func sync(runtime: Runtime) {
        let speech = runtime.speechSynthesis
        guard !speech.requests.isEmpty || !players.isEmpty else { return }
        for (key, player) in players where speech.requests[key] !== player.request {
            players.removeValue(forKey: key)
            player.voice.stop()
        }
        for key in speech.order {
            guard let request = speech.requests[key] else { continue }
            if let player = players[key] {
                guard player.playing != request.play else { continue }
                let changed = request.play ? player.voice.resume() : player.voice.pause()
                if changed {
                    players[key]?.playing = request.play
                } else {
                    // A refused pause must not leave an audible, uncontrollable voice.
                    players.removeValue(forKey: key)
                    player.voice.stop()
                    request.finish()
                    runtime.setNeedsFrame()
                }
                continue
            }
            guard request.beginSpeaking() else { continue }
            guard players.count < Self.voiceLimit else {
                request.finish()
                continue
            }
            let voice = makeVoice()
            players[key] = Player(request: request, voice: voice)
            voice.speak(text: request.text, language: request.language) { [weak self, weak runtime, weak request] range in
                guard let self, let runtime, let request, !request.finished,
                      runtime.speechSynthesis.requests[key] === request, players[key]?.request === request else { return }
                if let range {
                    guard request.play else { return }
                    request.highlight(range)
                } else {
                    players.removeValue(forKey: key)
                    request.finish()
                }
                runtime.setNeedsFrame()
                runtime.onWake?()
            }
        }
    }
}
