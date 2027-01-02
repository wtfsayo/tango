#if canImport(UIKit)
import AVFAudio
import Foundation
import PaperEngine
import PaperHost

extension PlayerDevice {
    /// The phone's microphone, as `Microphone` asks for it: record permission, asked only
    /// once the person allowed the prototype in the player (`requestConsent`), and one input
    /// whose buffers become `AudioReading`s, as the Mac's Viewer measures them.
    static func phoneMicrophone() -> Microphone {
        let input = MicrophoneInput()
        return Microphone(
            authorization: {
                switch AVAudioApplication.shared.recordPermission {
                case .granted: .allowed
                case .undetermined: .notDetermined
                case .denied: .denied
                @unknown default: .denied
                }
            },
            requestAuthorization: { answer in
                AVAudioApplication.requestRecordPermission { granted in
                    Task { @MainActor in answer(granted) }
                }
            },
            start: { input.start($0) },
            stop: { input.stop() }
        )
    }

    /// One input at a time. Its tap hands each buffer to an `AudioAnalyzer` and lets it go:
    /// only the reading (levels, bands, a 32-point waveform, the spectrum) leaves the tap.
    /// Nothing is written to a file, kept or sent. No background mode: it hears only while
    /// the player is in front, and `PlayerView` stops it when the app leaves the front.
    final class MicrophoneInput {
        private var engine: AVAudioEngine?
        private var engineObserver: (any NSObjectProtocol)?
        private var sessionObserver: (any NSObjectProtocol)?
        private var receive: (@MainActor (Microphone.Event) -> Void)?
        /// The session as it was before listening, put back after (`restoreSession`).
        private var previous: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?

        /// Starts listening; false when the phone gives no input, with nothing left running.
        func start(_ receive: @escaping @MainActor (Microphone.Event) -> Void) -> Bool {
            stop()
            let session = AVAudioSession.sharedInstance()
            previous = (session.category, session.mode, session.categoryOptions)
            self.receive = receive
            guard listen() else {
                stop()
                return false
            }
            sessionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: session, queue: nil
            ) { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
                let began = type == .began
                Task { @MainActor in self?.interrupted(began: began) }
            }
            return true
        }

        func stop() {
            if let sessionObserver { NotificationCenter.default.removeObserver(sessionObserver) }
            sessionObserver = nil
            receive = nil
            closeEngine()
            restoreSession()
        }

        isolated deinit { stop() }

        /// The session set up to hear, and a new engine with its tap. Play and record sends
        /// sound to the receiver unless told otherwise, so the prototype's sounds stay on the
        /// speaker, and other apps' audio keeps playing.
        private func listen() -> Bool {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers])
                try session.setActive(true)
            } catch { return false }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else { return false }
            let analyzer = AudioAnalyzer()
            do {
                try input.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak engine] buffer, _ in
                    let reading = analyzer.analyze(buffer)
                    Task { @MainActor in
                        // A reading from an engine that stopped or was replaced goes nowhere.
                        guard let self, let engine, self.engine === engine else { return }
                        self.receive?(.reading(reading))
                    }
                }
            } catch { return false }
            self.engine = engine
            engineObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self, weak engine] _ in
                Task { @MainActor in
                    guard let self, let engine, self.engine === engine else { return }
                    self.restart()
                }
            }
            do { try engine.start() } catch {
                closeEngine()
                return false
            }
            return true
        }

        /// The route or format changed (headphones in or out): silent until a new engine
        /// hears; none at all ends the input.
        private func restart() {
            receive?(.interrupted)
            closeEngine()
            if !listen() { fail() }
        }

        /// A call or another app took the input: silent until it is handed back, then heard again.
        private func interrupted(began: Bool) {
            guard receive != nil else { return }
            if began {
                receive?(.interrupted)
                closeEngine()
            } else if engine == nil, !listen() {
                fail()
            }
        }

        private func fail() {
            let receive = self.receive
            stop()
            receive?(.failed)
        }

        private func closeEngine() {
            if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
            engineObserver = nil
            engine?.inputNode.removeTap(onBus: 0)
            engine?.stop()
            engine = nil
        }

        /// Only what listening changed: a session something else set up meanwhile (speech
        /// asks for playback) is left as it is, and the session stays active, so a Sound
        /// Player or a voice still playing goes on.
        private func restoreSession() {
            guard let previous else { return }
            self.previous = nil
            let session = AVAudioSession.sharedInstance()
            guard session.category == .playAndRecord, previous.category != .playAndRecord else { return }
            try? session.setCategory(previous.category, mode: previous.mode, options: previous.options)
        }
    }
}
#endif
