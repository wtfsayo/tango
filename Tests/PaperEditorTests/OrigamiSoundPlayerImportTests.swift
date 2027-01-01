import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

/// Origami's Sound Player (SOUND variant) and Sound Player Settings import as patches that
/// run after saving, reopening and editing; the Raw Data variant and Metering do not.
@MainActor
@Suite struct OrigamiSoundPlayerImportTests {
    typealias Port = OrigamiStructureImportTests.SourcePort

    struct Patch {
        var id: UInt64
        var builtin: UInt64
        var prototype = ""
        var name: String
        var inputs: [Port]
        var outputs: [Port]
    }

    /// `OrigamiStructureImportTests.file` with each patch's prototype written too.
    static func file(_ patches: [Patch], cables: [((UInt64, UInt64), (UInt64, UInt64))]) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let list = b.vector(patches.count)
        b.link(b.slot(graph, 9), list)
        for (index, patch) in patches.enumerated() {
            let node = b.table(7, [0, 1, 2, 4, 5, 6])
            b.link(list + 4 + index * 4, node)
            b.number(b.slot(node, 0), patch.id, 8)
            b.number(b.slot(node, 1), patch.builtin, 2)
            let prototype = b.string(patch.prototype)
            b.link(b.slot(node, 2), prototype)
            let name = b.string(patch.name)
            b.link(b.slot(node, 4), name)
            for (slot, ports) in [(5, patch.inputs), (6, patch.outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(node, slot), vector)
                for (position, port) in ports.enumerated() {
                    let table = b.table(5, [0, 1, 3] + (port.literal == nil ? [] : [4]))
                    b.link(vector + 4 + position * 4, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), port.tag, 8)
                    let info = OrigamiFixture.typeInfo(&b, type: port.type, subtype: port.subtype)
                    b.link(b.slot(table, 3), info)
                    if let literal = port.literal {
                        let value = literal.write(&b)
                        b.link(b.slot(table, 4), value)
                    }
                }
            }
        }
        let wires = b.vector(cables.count)
        b.link(b.slot(graph, 10), wires)
        for (index, cable) in cables.enumerated() {
            OrigamiFixture.cable(&b, vector: wires, index: index, from: cable.0, to: cable.1)
        }
        return b.data
    }

    @Test func soundPlayerAndSettingsRunAfterReopeningAndEditing() throws {
        let data = Self.file([
            Patch(id: 1, builtin: 4001, name: "Name", inputs: [Port(id: 11, tag: 1, type: 11, literal: .text("tone.wav"))],
                  outputs: [Port(id: 12, tag: 2, type: 11)]),
            // Volume 3, Rate 1, Pitch 2, Pan 4 in Origami's order; the object is output 100.
            Patch(id: 2, builtin: 0, prototype: "origami.SoundPlayerSettings", name: "", inputs: [
                Port(id: 21, tag: 3, type: 0, literal: .number(2), subtype: 6),
                Port(id: 22, tag: 1, type: 0),
                Port(id: 23, tag: 2, type: 0, literal: .number(-100), subtype: 9),
                Port(id: 24, tag: 4, type: 0, literal: .number(-0.25), subtype: 10),
            ], outputs: [Port(id: 25, tag: 100, type: 13)]),
            Patch(id: 3, builtin: 7102, name: "Music", inputs: [
                Port(id: 31, tag: 1, type: 9),
                Port(id: 32, tag: 2, type: 5, literal: .bool(true)),
                Port(id: 33, tag: 3, type: 5, subtype: 1),
                Port(id: 34, tag: 4, type: 5, literal: .bool(true)),
                Port(id: 35, tag: 5, type: 13),
            ], outputs: [
                Port(id: 36, tag: 21, type: 0, subtype: 7), Port(id: 37, tag: 22, type: 0, subtype: 7),
                Port(id: 38, tag: 20, type: 24, subtype: 1),
            ]),
            Patch(id: 4, builtin: 4001, name: "Time", inputs: [Port(id: 41, tag: 1, type: 0)], outputs: [Port(id: 42, tag: 2, type: 0)]),
            Patch(id: 5, builtin: 4001, name: "Meter", inputs: [Port(id: 51, tag: 1, type: 0)], outputs: [Port(id: 52, tag: 2, type: 0)]),
            Patch(id: 6, builtin: 7102, name: "Stream", inputs: [Port(id: 61, tag: 7, type: 28), Port(id: 62, tag: 2, type: 5)],
                  outputs: [Port(id: 63, tag: 20, type: 24, subtype: 1)]),
        ], cables: [((1, 12), (3, 31)), ((2, 25), (3, 35)), ((3, 36), (4, 41)), ((3, 38), (5, 51))])
        let imported = try OrigamiImport.load(data)
        #expect(imported.warnings.contains("“Stream” plays a live audio stream (Raw Data), which Tango does not play. It was omitted."))
        #expect(imported.warnings.contains("“Music” Metering was not connected: Tango does not measure a Sound Player's levels."))
        #expect(!imported.warnings.contains { $0.contains("from patch 3 to 5") || $0.contains("“Music”") && $0.contains("not supported") })
        var doc = imported.package.document
        let players = doc.graph.nodes.filter { $0.kind == OrigamiSoundPlayback.kind }
        let music = try #require(players.first)
        #expect(players.count == 1 && music.name == "Music")
        #expect(music.inputs["play"] == .bool(true) && music.inputs["loop"] == .bool(true))
        #expect(doc.graph.nodes.contains { $0.kind == OrigamiSoundPlayback.settingsKind })
        let name = try #require(doc.graph.nodes.first { $0.name == "Name" })
        let time = try #require(doc.graph.nodes.first { $0.name == "Time" })

        doc = try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper()).document
        let runtime = Runtime(document: doc)
        let player = OrigamiSoundPlayer(node: music.id, row: 0)
        runtime.tick(dt: 0)
        // Volume 2 is held to 1 and Rate keeps its default of 1.
        #expect(runtime.soundPlayback == [SoundPlayback(player: player, sound: "tone.wav", play: true, loop: true,
                                                        volume: 1, rate: 1, pitch: -100, pan: -0.25)])
        runtime.setSoundStatus([player: SoundStatus(currentTime: 1.25, duration: 3, playing: true)])
        runtime.tick(dt: 1.0 / 60)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(PortRef(node: time.id, port: "value")) == .number(1.25))

        // Editing the cabled name changes the sound the player is asked for.
        doc.graph.update(name.id) { $0.inputs["value"] = .text("other.wav") }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback.map(\.sound) == ["other.wav"])
    }
}
