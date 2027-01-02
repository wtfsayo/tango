import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

/// Origami's Sound Player (SOUND and Raw Data variants), Sound Player Settings and Audio Metering
/// import as patches that run after saving, reopening and editing.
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
            // AudioMeteringPatch::Ports, tags only: Input 1, FrequencyRangeCount 2, OutputFormat 3
            // (1 Decibels); PeakPower 10, AveragePower 11, FFTIndex 20, FFT 21.
            Patch(id: 5, builtin: 7111, prototype: "builtin.audioMetering", name: "", inputs: [
                Port(id: 51, tag: 1, type: 24, subtype: 1),
                Port(id: 52, tag: 2, type: 6, literal: .integer(5)),
                Port(id: 53, tag: 3, type: 6, literal: .integer(1), subtype: 2),
            ], outputs: [
                Port(id: 54, tag: 11, type: 0), Port(id: 55, tag: 10, type: 0),
                Port(id: 56, tag: 20, type: 6, subtype: 1), Port(id: 57, tag: 21, type: 0),
            ]),
            // SoundPlayerPatch.h's RAW_DATA variant: Raw Data 7, Format 6, Play 2, Settings 5; Metering 20.
            Patch(id: 6, builtin: 7102, name: "Stream", inputs: [
                Port(id: 61, tag: 7, type: 28),
                Port(id: 64, tag: 6, type: 13, literal: .json(.map([("sampleType", .string("Int16")), ("channels", .int(1)),
                                                                     ("sampleRate", .float(16000))]))),
                Port(id: 62, tag: 2, type: 5, literal: .bool(true)),
                Port(id: 65, tag: 5, type: 13, literal: .json(.map([("Pan", .float(0.5))]))),
            ], outputs: [Port(id: 63, tag: 20, type: 24, subtype: 1)]),
            Patch(id: 7, builtin: 4001, name: "Level", inputs: [Port(id: 71, tag: 1, type: 0)], outputs: [Port(id: 72, tag: 2, type: 0)]),
            Patch(id: 8, builtin: 4001, name: "Bars", inputs: [Port(id: 81, tag: 1, type: 0)], outputs: [Port(id: 82, tag: 2, type: 0)]),
            Patch(id: 9, builtin: 4001, name: "Bytes", inputs: [Port(id: 91, tag: 1, type: 11, literal: .text(Data([1, 0, 2, 0]).base64EncodedString()))],
                  outputs: [Port(id: 92, tag: 2, type: 11)]),
        ], cables: [((1, 12), (3, 31)), ((2, 25), (3, 35)), ((3, 36), (4, 41)), ((3, 38), (5, 51)),
                    ((5, 54), (7, 71)), ((5, 57), (8, 81)), ((9, 92), (6, 61))])
        let imported = try OrigamiImport.load(data)
        #expect(!imported.warnings.contains { $0.contains("Metering") || $0.contains("from patch 3 to 5") || $0.contains("from patch 5 to")
            || $0.contains("“Music”") && $0.contains("not supported") || $0.contains("Stream") || $0.contains("patch 9") })
        var doc = imported.package.document
        let players = doc.graph.nodes.filter { $0.kind == OrigamiSoundPlayback.kind }
        let music = try #require(players.first)
        #expect(players.count == 1 && music.name == "Music")
        #expect(music.inputs["play"] == .bool(true) && music.inputs["loop"] == .bool(true))
        let stream = try #require(doc.graph.nodes.first { $0.kind == OrigamiSoundPlayback.rawDataKind })
        #expect(stream.name == "Stream" && stream.inputs["play"] == .bool(true))
        #expect(stream.inputs["format"] == .object(["sampleType": .text("Int16"), "channels": .number(1), "sampleRate": .number(16000)]))
        #expect(doc.graph.connections.contains { $0.to == PortRef(node: stream.id, port: "rawData") })
        #expect(doc.graph.nodes.contains { $0.kind == OrigamiSoundPlayback.settingsKind })
        let name = try #require(doc.graph.nodes.first { $0.name == "Name" })
        let time = try #require(doc.graph.nodes.first { $0.name == "Time" })
        let meter = try #require(doc.graph.nodes.first { $0.kind == OrigamiAudioMetering.kind })
        let level = try #require(doc.graph.nodes.first { $0.name == "Level" })
        let bars = try #require(doc.graph.nodes.first { $0.name == "Bars" })
        // The Metering cable is kept, and the empty path Origami stores on the input is not.
        #expect(doc.graph.connections.contains {
            $0.from == PortRef(node: music.id, port: "metering") && $0.to == PortRef(node: meter.id, port: "metering")
        })
        #expect(meter.inputs["metering"] == nil)
        #expect(meter.inputs["resolution"] == .number(5) && meter.inputs["format"] == .number(1))

        doc = try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper()).document
        let runtime = Runtime(document: doc)
        let player = OrigamiSoundPlayer(node: music.id, row: 0)
        runtime.tick(dt: 0)
        // Volume 2 is held to 1 and Rate keeps its default of 1.
        #expect(runtime.soundPlayback.filter { $0.stream == nil } == [SoundPlayback(player: player, sound: "tone.wav", play: true, loop: true,
                                                                                 volume: 1, rate: 1, pitch: -100, pan: -0.25)])
        // The stream row is handed the bytes its cable brings, in its Format, once.
        let int16 = SoundStreamFormat(sampleType: "Int16", channels: 1, sampleRate: 16000)
        let streamRow = OrigamiSoundPlayer(node: stream.id, row: 0)
        #expect(runtime.soundPlayback.first { $0.stream != nil } == SoundPlayback(
            player: streamRow, sound: "", play: true, pan: 0.5, stream: SoundStream(format: int16, data: Data([1, 0, 2, 0]))))
        // The player's row is what Audio Metering asks the host to measure.
        #expect(runtime.soundMeteringRequests == [player])
        // What a host measured of it: a spectrum ramp, 512 bins from −100 dB up by 0.1 dB.
        let ramp: [Float] = (0..<512).map { -100 + Float($0) / 10 }
        let reading = AudioMeteringInfo(peakPowerLevel: -6, averagePowerLevel: -12, fft: ramp)
        runtime.setSoundStatus([player: SoundStatus(currentTime: 1.25, duration: 3, playing: true, metering: reading)])
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback.first { $0.stream != nil }?.stream == SoundStream(format: int16))
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(PortRef(node: time.id, port: "value")) == .number(1.25))
        #expect(runtime.outputValue(PortRef(node: level.id, port: "value")) == .number(-12))
        // Waveform Data, through its loop, is Resolution 5 bands in decibels.
        let bands = runtime.outputValues(PortRef(node: bars.id, port: "value")).map(\.numberValue)
        #expect(bands.count == 5)
        for (band, value) in zip(bands, [-99.8, -95.2, -90.05, -88.5, -86.95]) { #expect(abs(band - value) < 0.01) }

        // Editing Resolution and Format reshapes the bands and reads Percent.
        doc.graph.update(meter.id) {
            $0.inputs["resolution"] = .number(3)
            $0.inputs["format"] = .number(0)
        }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValues(PortRef(node: bars.id, port: "value")).count == 3)
        #expect(abs(runtime.outputValue(PortRef(node: level.id, port: "value"))!.numberValue - pow(10, -12.0 / 20)) < 0.00001)

        // Editing the cabled name changes the sound the player is asked for.
        doc.graph.update(name.id) { $0.inputs["value"] = .text("other.wav") }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback.filter { $0.stream == nil }.map(\.sound) == ["other.wav"])

        // Editing the cabled bytes hands the new ones to the stream row.
        let bytes = try #require(doc.graph.nodes.first { $0.name == "Bytes" })
        doc.graph.update(bytes.id) { $0.inputs["value"] = .text(Data([5, 0]).base64EncodedString()) }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback.first { $0.stream != nil }?.stream?.data == Data([5, 0]))
    }
}
