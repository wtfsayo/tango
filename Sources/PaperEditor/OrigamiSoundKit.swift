import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph {
    /// Where a body input's value comes from, past the relays (group inputs, Splitters,
    /// wireless Broadcasters and Receivers) that carry it unchanged.
    private enum SoundKitSource {
        /// A published input of the body, by tag.
        case published(UInt64)
        /// Another patch's output.
        case output(UInt64)
        /// The value stored on the last port reached, which has no cable in.
        case stored(SourcePort)
    }

    /// Reads each Sound Kit's body for the document sounds its Option Picker offers, in
    /// order. Only the stock graph runs natively (OrigamiSoundKit in the engine); a body
    /// that differs, or is not in the file, leaves the instance out with a warning.
    mutating func resolveSoundKits(_ definitions: ComponentDefinitions) throws {
        for id in patchOrder {
            guard let instance = patches[id], Self.componentKinds[instance.prototype] == OrigamiSoundKit.kind else { continue }
            let name = instance.name.isEmpty ? "Sound Kit" : instance.name
            guard let key = instance.reference, let definition = definitions[key] else {
                warnings.append("“\(name)” was omitted because its component definition is not in the file.")
                continue
            }
            if let sounds = try stockSounds(definition) {
                soundKits[id] = .array(sounds.map(Value.text))
            } else {
                warnings.append("“\(name)” was omitted because its component was edited. Tango plays only the stock Sound Kit.")
            }
        }
    }

    /// The stock body: Sound picks one of the Option Picker's sounds for the Sound Player;
    /// Play resets it and, through a 4 second Decreasing Delay, plays it; Volume reaches
    /// it through Sound Player Settings with Rate 1, Pitch 1 and Pan 0; Loop is off.
    private mutating func stockSounds(_ definition: Int) throws -> [String]? {
        guard let root = try buffer.table(definition, 0) else { return nil }
        let owner = try buffer.scalar(root, 0, 8)
        var tags: [UInt64: UInt64] = [:]
        for port in try buffer.vector(root, 5) { tags[try buffer.scalar(port, 0, 8)] = try buffer.scalar(port, 1, 8) }
        var body = OrigamiGraph(data: buffer.data, assets: assets, sourceProfile: sourceProfile)
        body.resourceNames = resourceNames
        body.dataFiles = dataFiles
        // A body that cannot be read is not the stock one, as for any other logic body.
        do {
            try body.readValues(buffer.table(definition, 1))
            try body.collect(root, depth: 0, isRoot: true)
        } catch {
            return nil
        }
        warnings += body.warnings
        var into: [UInt64: (patch: UInt64, port: UInt64)] = [:]
        for (from, output, _, port) in body.connections { into[port] = (from, output) }

        func source(_ start: SourcePort) -> SoundKitSource? {
            var port = start
            for _ in 0..<32 {
                guard let cable = into[port.id] else { return .stored(port) }
                let from = cable.patch
                if from == owner { return tags[cable.port].map(SoundKitSource.published) }
                guard let relay = body.patches[from] else { return nil }
                guard relay.builtin == 4001, relay.reference == nil, relay.inputs.count == 1, relay.outputs.count == 1,
                      let carried = relay.inputs.first else { return .output(from) }
                port = carried
            }
            return nil
        }
        func input(_ patch: SourcePatch, _ tag: UInt64) -> SoundKitSource? {
            patch.inputs.first { $0.tag == tag }.flatMap(source)
        }
        func value(_ port: SourcePort) -> Value? { body.values[port.id] ?? port.defaultValue }
        func number(_ patch: SourcePatch, _ tag: UInt64) -> Double? {
            guard case let .stored(port)? = input(patch, tag) else { return nil }
            return value(port)?.numberValue ?? 0
        }

        let players = body.patches.values.filter { $0.builtin == 7102 }
        guard players.count == 1, let player = players.first,
              case let .output(pickerID)? = input(player, 1), let picker = body.patches[pickerID],
              picker.builtin == 4000, let option = picker.inputs.first,
              case .published(101)? = source(option),
              case let .output(delayID)? = input(player, 2), let delay = body.patches[delayID], delay.builtin == 4009,
              case .published(102)? = input(delay, 1),
              number(delay, 2) == OrigamiSoundKit.hold, number(delay, 3) == OrigamiSoundKit.delayStyle,
              case .published(102)? = input(player, 3),
              case let .stored(loop)? = input(player, 4), value(loop)?.boolValue != true,
              case let .output(settingsID)? = input(player, 5), let settings = body.patches[settingsID],
              settings.prototype == "origami.SoundPlayerSettings",
              case .published(103)? = input(settings, 3),
              number(settings, 1) == 1, number(settings, 2) == 1, number(settings, 4) == 0
        else { return nil }
        var sounds: [String] = []
        for port in picker.inputs.dropFirst() {
            guard case let .stored(held)? = source(port) else { return nil }
            if case let .text(asset)? = value(held) { sounds.append(asset) } else { sounds.append("") }
        }
        return sounds
    }
}
