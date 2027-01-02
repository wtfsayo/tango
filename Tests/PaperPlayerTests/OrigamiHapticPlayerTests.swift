import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperPlayer

@Suite struct OrigamiHapticPlayerTests {
    @Test func phoneIgnoresTrackpadPatternsAndKeepsNativeFeedbackSeparate() throws {
        var native: [String] = []
        let device = PlayerDevice(report: { _, _ in }, appearance: { ("Phone", false, 3) },
                                  haptic: { native.append($0) }, sound: { _, _ in Issue.record("Unexpected sound") })
        var received: [OrigamiHaptic] = []
        var file: Data?
        var stopped = false
        device.playOrigamiHaptic = { received.append($0); file = $1 }
        device.stopOrigamiHaptics = { stopped = true }
        device.perform(.haptic(style: "Alignment"))
        for type in [OrigamiHaptic.vibrate, .selection, .impactLight, .impactMedium, .impactHeavy,
                     .success, .warning, .error, .alignment, .levelChange, .custom] {
            device.perform(.origamiHaptic(type))
        }
        #expect(native == ["Alignment"])
        #expect(received == [.vibrate, .selection, .impactLight, .impactMedium, .impactHeavy, .success, .warning, .error])
        #expect(file == nil)
        let pattern = try #require(Value.parseJSON(#"{"Version":1,"Pattern":[{"Event":{"Time":0.123456,"EventType":"HapticTransient"}}]}"#))
        device.perform(.origamiHaptic(.custom, pattern: pattern))
        #expect(received.last == .custom)
        let data = try #require(file)
        #expect(Value.parseJSON(data) == pattern)
        device.stop()
        #expect(stopped)
    }

    @Test func patternCannotRequestAudioOrFiles() throws {
        let device = PlayerDevice(report: { _, _ in }, appearance: { ("Phone", false, 3) },
                                  haptic: { _ in Issue.record("Unexpected feedback") }, sound: { _, _ in Issue.record("Unexpected sound") })
        device.playOrigamiHaptic = { _, _ in Issue.record("Unsafe pattern reached playback") }
        device.perform(.origamiHaptic(.custom, pattern: .object(["Pattern": .array([])])))
        for event in [#"{"EventType":"AudioCustom","EventWaveformPath":"file:///sample"}"#,
                      #"{"EventType":"AudioContinuous"}"#, #"{"EventType":"HapticContinuous","EventWaveformPath":"sample"}"#] {
            let pattern = try #require(Value.parseJSON("{\"Version\":1,\"Pattern\":[{\"Event\":\(event)}]}"))
            #expect(PlayerDevice.hapticPattern(pattern) == nil)
            device.perform(.origamiHaptic(.custom, pattern: pattern))
        }
        #expect(PlayerDevice.hapticPattern(.text("file:///pattern.ahap")) == nil)
    }
}
