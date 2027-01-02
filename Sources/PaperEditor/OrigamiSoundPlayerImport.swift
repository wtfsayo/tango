import Foundation
import PaperEngine
import PaperModel

/// Origami's Sound Player (builtin 7102), its Raw Data variant, and Sound Player Settings
/// (origami.SoundPlayerSettings) as Tango's `OrigamiSoundPlayback` patches.
nonisolated extension OrigamiGraph {
    static let soundPlayerBuiltin: UInt64 = 7102
    static let soundPlayerSettingsPrototype = "origami.SoundPlayerSettings"

    func handlesSoundPlayers(_ source: SourcePatch) -> Bool {
        source.builtin == Self.soundPlayerBuiltin || source.prototype == "builtin.soundPlayer"
            || source.prototype == Self.soundPlayerSettingsPrototype
    }

    /// The Raw Data variant, which plays a stream: its Raw Data input (tag 7) or a RAW_DATA
    /// variant port (SoundPlayerPatch.h).
    private func isStreamingSoundPlayer(_ source: SourcePatch) -> Bool {
        source.inputs.contains { $0.tag == 7 || $0.type == 28 }
    }

    mutating func prepareSoundPlayers() throws {
        for id in patchOrder {
            guard let source = patches[id], handlesSoundPlayers(source) else { continue }
            let name = source.name.isEmpty ? (source.prototype == Self.soundPlayerSettingsPrototype ? "Sound Player Settings" : "Sound Player") : source.name
            var node: PatchNode
            var mapped: [UInt64: String] = [:]
            if source.prototype == Self.soundPlayerSettingsPrototype {
                node = PatchNode(kind: OrigamiSoundPlayback.settingsKind, position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
                // Volume 3, Rate 1, Pitch 2, Pan 4; the settings object is output 100 (components.json).
                for port in source.inputs {
                    let input: String
                    switch (port.tag, port.name) {
                    case (3, _), (0, "Volume"): input = "volume"
                    case (1, _), (0, "Rate"): input = "rate"
                    case (2, _), (0, "Pitch"): input = "pitch"
                    case (4, _), (0, "Pan"): input = "pan"
                    default: continue
                    }
                    mapped[port.id] = input
                    if let value = (values[port.id] ?? port.defaultValue)?.coerced(to: .number) { node.inputs[input] = value }
                }
                for port in source.outputs where port.tag == 100 || source.outputs.count == 1 {
                    mapped[port.id] = "settings"
                }
            } else if isStreamingSoundPlayer(source) {
                node = PatchNode(kind: OrigamiSoundPlayback.rawDataKind, position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
                // SoundPlayerPatch::Ports for RAW_DATA: Raw Data 7, Format 6, Play 2, Settings 5;
                // Metering 20 is its only output.
                for port in source.inputs {
                    let input: String
                    switch (port.tag, port.name) {
                    case (7, _), (0, "Raw Data"): input = "rawData"
                    case (6, _), (0, "Format"): input = "format"
                    case (2, _), (0, "Play"): input = "play"
                    case (5, _), (0, "Settings"): input = "settings"
                    default: continue
                    }
                    mapped[port.id] = input
                    switch input {
                    case "rawData":
                        // Stored bytes become the Base64 text Raw Data is on a Tango cable.
                        if let stored = valueTables[port.id] ?? port.defaultTable, try buffer.scalar(stored, 0, 1) == 28,
                           let data = try buffer.table(stored, 19), let bytes = try buffer.table(data, 0),
                           try buffer.uint(bytes, 4) > UInt64(OrigamiBase64Type.byteLimit) {
                            warnings.append("“\(name)” holds raw data over 4 MiB. Its Raw Data was left empty.")
                            continue
                        }
                        if case let .text(text)? = try scalarLiteral(port, builtin: Self.soundPlayerBuiltin)?.coerced(to: .text),
                           !text.isEmpty {
                            node.inputs["rawData"] = .text(text)
                        }
                    case "format", "settings":
                        if let literal = try jsonLiteral(port) { node.inputs[input] = literal }
                    default:
                        if let value = (values[port.id] ?? port.defaultValue)?.coerced(to: .bool) { node.inputs[input] = value }
                    }
                }
                for port in source.outputs where port.tag == 20 || (port.tag == 0 && port.name == "Metering") {
                    mapped[port.id] = "metering"
                }
            } else {
                node = PatchNode(kind: OrigamiSoundPlayback.kind, position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
                // SoundPlayerPatch::Ports: Sound 1, Play 2, Reset 3, Looped 4, Settings 5;
                // Metering 20, Current Time 21, Duration 22.
                for port in source.inputs {
                    let input: String
                    switch (port.tag, port.name) {
                    case (1, _), (0, "Sound"): input = "sound"
                    case (2, _), (0, "Play"): input = "play"
                    case (3, _), (0, "Reset"): input = "reset"
                    case (4, _), (0, "Loop"): input = "loop"
                    case (5, _), (0, "Settings"): input = "settings"
                    default: continue
                    }
                    mapped[port.id] = input
                    let stored = values[port.id] ?? port.defaultValue
                    switch input {
                    case "sound":
                        // A sound is the file the import named for its resource; an empty slot is none.
                        let sound: String
                        if case let .text(file)? = stored { sound = file } else { sound = "" }
                        node.inputs["sound"] = .text(sound)
                        if !sound.isEmpty, assets[sound] == nil, !connections.contains(where: { $0.2 == id && $0.3 == port.id }) {
                            warnings.append("“\(name)” plays “\(sound)”, which the file does not carry. It plays nothing.")
                        }
                    case "settings":
                        if let literal = try jsonLiteral(port) { node.inputs["settings"] = literal }
                    case "reset":
                        // A pulse is never stored as firing.
                        break
                    default:
                        if let value = stored?.coerced(to: .bool) { node.inputs[input] = value }
                    }
                }
                for port in source.outputs {
                    switch (port.tag, port.name) {
                    case (21, _), (0, "Current Time"): mapped[port.id] = "currentTime"
                    case (22, _), (0, "Duration"): mapped[port.id] = "duration"
                    // Names the row's player for Audio Metering, which measures its real output.
                    case (20, _), (0, "Metering"): mapped[port.id] = "metering"
                    default: continue
                    }
                }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
