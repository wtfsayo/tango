import Foundation
import PaperEngine
import PaperModel
#if canImport(UIKit)
import AudioToolbox
import CoreHaptics
import UIKit
#endif

extension PlayerDevice {
    /// Only embedded haptic events may reach Core Haptics. In particular, never hand
    /// a document’s audio waveform path or an audio event to the platform parser.
    static func hapticPattern(_ value: Value) -> Data? {
        guard case let .object(root) = value, case let .array(items)? = root["Pattern"], !items.isEmpty else { return nil }
        for item in items {
            guard case let .object(entry) = item, entry.count == 1 else { return nil }
            if case let .object(event)? = entry["Event"] {
                guard event["EventType"] == .text("HapticTransient") || event["EventType"] == .text("HapticContinuous"),
                      event["EventWaveformPath"] == nil else { return nil }
            } else if entry["Parameter"] == nil && entry["ParameterCurve"] == nil {
                return nil
            }
        }
        func json(_ value: Value) -> Any {
            switch value {
            case let .object(fields): fields.mapValues { json($0) }
            case let .array(values): values.map { json($0) }
            case let .number(number): number
            case let .text(text): text
            case let .bool(flag): flag
            default: NSNull()
            }
        }
        var pattern: [String: Any] = ["Pattern": items.map { json($0) }]
        if let version = root["Version"] { pattern["Version"] = json(version) }
        guard JSONSerialization.isValidJSONObject(pattern) else { return nil }
        return try? JSONSerialization.data(withJSONObject: pattern)
    }

    #if canImport(UIKit)
    final class PhoneHaptics {
        private var engine: CHHapticEngine?
        private lazy var selection = UISelectionFeedbackGenerator()
        private lazy var light = UIImpactFeedbackGenerator(style: .light)
        private lazy var medium = UIImpactFeedbackGenerator(style: .medium)
        private lazy var heavy = UIImpactFeedbackGenerator(style: .heavy)
        private lazy var notification = UINotificationFeedbackGenerator()

        func play(_ type: OrigamiHaptic, data: Data?) {
            switch type {
            case .vibrate:
                guard UIDevice.current.userInterfaceIdiom == .phone else { return }
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            case .selection: selection.selectionChanged()
            case .impactLight: light.impactOccurred()
            case .impactMedium: medium.impactOccurred()
            case .impactHeavy: heavy.impactOccurred()
            case .success: notification.notificationOccurred(.success)
            case .warning: notification.notificationOccurred(.warning)
            case .error: notification.notificationOccurred(.error)
            case .alignment, .levelChange: break
            case .custom:
                guard let data, CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
                do {
                    if engine == nil {
                        let player = try CHHapticEngine()
                        player.playsHapticsOnly = true
                        player.isAutoShutdownEnabled = true
                        engine = player
                    }
                    try engine?.playPattern(from: data)
                } catch {
                    NSLog("Could not play haptic pattern: %@", error.localizedDescription)
                    stop()
                }
            }
        }

        func stop() {
            engine?.stop(completionHandler: nil)
            engine = nil
        }
    }
    #endif
}
