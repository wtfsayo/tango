import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Sound Player and Sound Player Settings as Origami's SoundPlayerPatch.cpp runs them: every
/// row hands its settings to the host each frame, and Current Time and Duration are read back.
@Suite struct OrigamiSoundPlaybackTests {
    private func reopened(_ doc: PaperModel.Document) throws -> PaperModel.Document {
        try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper()).document
    }

    @Test func eachLoopRowAsksWithItsSettingsAndReadsBackItsOwnPlayerAfterReopening() throws {
        let button = PatchNode(kind: PatchKind.button)
        let sounds = PatchNode(kind: "loopBuilder", inputs: ["value0": .text("a.wav"), "value1": .text("b.wav")],
                               valueType: .text, inputCount: 2)
        // Held to its bounds on the way in: Volume 2 is 1, Pitch 3000 is 2400.
        let settings = PatchNode(kind: OrigamiSoundPlayback.settingsKind,
                                 inputs: ["volume": .number(2), "rate": .number(0.5), "pitch": .number(3000), "pan": .number(-0.5)])
        let player = PatchNode(kind: OrigamiSoundPlayback.kind, inputs: ["play": .bool(true), "loop": .bool(true)])
        var doc = PaperModel.Document(graph: Graph(nodes: [button, sounds, settings, player]))
        doc.graph.connect(from: .init(node: sounds.id, port: "loop"), to: .init(node: player.id, port: "sound"))
        doc.graph.connect(from: .init(node: settings.id, port: "settings"), to: .init(node: player.id, port: "settings"))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: player.id, port: "reset"))
        doc = try reopened(doc)
        let runtime = Runtime(document: doc)
        let first = OrigamiSoundPlayer(node: player.id, row: 0), second = OrigamiSoundPlayer(node: player.id, row: 1)
        func asked(_ player: OrigamiSoundPlayer, _ sound: String, reset: Bool = false) -> SoundPlayback {
            SoundPlayback(player: player, sound: sound, play: true, reset: reset, loop: true,
                          volume: 1, rate: 0.5, pitch: 2400, pan: -0.5)
        }
        runtime.tick(dt: 0)
        #expect(runtime.soundPlayback == [asked(first, "a.wav"), asked(second, "b.wav")])
        let currentTime = PortRef(node: player.id, port: "currentTime"), duration = PortRef(node: player.id, port: "duration")
        #expect(runtime.outputValues(currentTime) == [.number(0), .number(0)])

        // Reset is one frame: the frame its pulse arrives.
        runtime.press(control: button.id)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback == [asked(first, "a.wav", reset: true), asked(second, "b.wav", reset: true)])
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback.allSatisfy { !$0.reset })

        // Each row reads its own player's report, one frame later; a row with none reads 0.
        runtime.setSoundStatus([first: SoundStatus(currentTime: 0.5, duration: 2, playing: true)])
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValues(currentTime) == [.number(0.5), .number(0)])
        #expect(runtime.outputValues(duration) == [.number(2), .number(0)])
        // A playing player keeps frames coming; one that stopped lets them rest.
        #expect(runtime.needsAnotherFrame)
        runtime.setSoundStatus([first: SoundStatus(currentTime: 0, duration: 2, playing: false)])
        runtime.tick(dt: 1.0 / 60)
        #expect(!runtime.needsAnotherFrame)

        // A row that leaves the loop asks for nothing, so its player goes.
        doc.graph.disconnect(input: .init(node: player.id, port: "sound"))
        doc.graph.update(player.id) { $0.inputs["sound"] = .text("b.wav") }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback.map(\.player) == [first])
        #expect(runtime.soundPlayback.first?.sound == "b.wav")

        // Starting over forgets every report; deleting the patch asks for nothing.
        runtime.restart()
        #expect(runtime.soundPlayback.isEmpty)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(currentTime) == .number(0))
        doc.graph.remove(player.id)
        runtime.update(document: doc)
        runtime.tick(dt: 0)
        #expect(runtime.soundPlayback.isEmpty)
    }

    @Test func rawDataRowsQueueTheJoinedBytesOnlyOnFramesTheyChangeAfterReopening() throws {
        let chunks = PatchNode(kind: "loopBuilder", inputs: ["value0": .text(Data([1, 0, 2, 0]).base64EncodedString()),
                                                           "value1": .text(Data([3, 0]).base64EncodedString())],
                               valueType: .text, inputCount: 2)
        let plays = PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(true), "value1": .bool(false)],
                              valueType: .bool, inputCount: 2)
        let format = Value.object(["sampleType": .text("Int16"), "channels": .number(1), "sampleRate": .number(16000)])
        let player = PatchNode(kind: OrigamiSoundPlayback.rawDataKind, inputs: [
            "format": format, "settings": .object(["Pan": .number(-0.5), "Volume": .number(0.25), "Rate": .number(2)]),
        ])
        var doc = PaperModel.Document(graph: Graph(nodes: [chunks, plays, player]))
        doc.graph.connect(from: .init(node: chunks.id, port: "loop"), to: .init(node: player.id, port: "rawData"))
        doc.graph.connect(from: .init(node: plays.id, port: "loop"), to: .init(node: player.id, port: "play"))
        doc = try reopened(doc)
        let runtime = Runtime(document: doc)
        let first = OrigamiSoundPlayer(node: player.id, row: 0), second = OrigamiSoundPlayer(node: player.id, row: 1)
        let int16 = SoundStreamFormat(sampleType: "Int16", channels: 1, sampleRate: 16000)
        func asked(_ data: [UInt8], pan: Double = -0.5) -> [SoundPlayback] {
            let stream = SoundStream(format: int16, data: Data(data))
            return [SoundPlayback(player: first, sound: "", play: true, volume: 0.25, rate: 2, pan: pan, stream: stream),
                    SoundPlayback(player: second, sound: "", play: false, volume: 0.25, rate: 2, pan: pan, stream: stream)]
        }

        // Each Play row is a player of its own, handed the whole Raw Data loop joined in order.
        runtime.tick(dt: 0)
        #expect(runtime.soundPlayback == asked([1, 0, 2, 0, 3, 0]))
        #expect(runtime.outputValues(PortRef(node: player.id, port: "metering"))
            == [.text(OrigamiSoundMetering.reference(first)), .text(OrigamiSoundMetering.reference(second))])
        // Unchanged Raw Data is not queued again, and the patch asks for no frames of its own.
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback == asked([]))
        #expect(!runtime.needsAnotherFrame)

        // Text that is not Base64 adds nothing; the rest of the loop still plays.
        doc.graph.update(chunks.id) { $0.inputs["value1"] = .text("not base64!") }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback == asked([1, 0, 2, 0]))

        // Editing another input queues nothing new.
        doc.graph.update(player.id) { $0.inputs["settings"] = .object(["Pan": .number(1), "Volume": .number(0.25), "Rate": .number(2)]) }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback == asked([], pan: 1))

        // With no row playing, a change is not read; turning Play on later does not bring it back.
        doc.graph.update(plays.id) { $0.inputs["value0"] = .bool(false) }
        doc.graph.update(chunks.id) { $0.inputs["value1"] = .text(Data([9, 9]).base64EncodedString()) }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback.allSatisfy { $0.stream?.data.isEmpty == true && !$0.play })
        doc.graph.update(plays.id) { $0.inputs["value0"] = .bool(true) }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundPlayback == asked([], pan: 1))

        // Starting over reads the Raw Data afresh; deleting the patch asks for nothing.
        runtime.restart()
        runtime.tick(dt: 0)
        #expect(runtime.soundPlayback == asked([1, 0, 2, 0, 9, 9], pan: 1))
        doc.graph.remove(player.id)
        runtime.update(document: doc)
        runtime.tick(dt: 0)
        #expect(runtime.soundPlayback.isEmpty)
    }

    @Test func rawDataFormatAndBytesAreReadAsOrigamiReadsThem() {
        let node = UUID()
        func stream(_ raw: [Value], format: Value, plays: [Value] = [.bool(true)], fresh: Bool = true) -> SoundStream? {
            OrigamiSoundPlayback.evaluateStream([raw, [format], plays, [OrigamiJSON.undefined]], node: node, fresh: fresh)
                .playback.first?.stream
        }
        let bytes = Data([7, 7]).base64EncodedString()
        // `asInteger` truncates a number and reads text through `stringToInteger`; `asString`
        // writes anything else as JSON.
        #expect(stream([.text(bytes)], format: .object(["channels": .number(2.9), "sampleRate": .text("44100"), "sampleType": .number(3)]))
            == SoundStream(format: SoundStreamFormat(sampleType: "3", channels: 2, sampleRate: 44100), data: Data([7, 7])))
        #expect(stream([.text(bytes)], format: .object(["channels": .text("1.999999")]))?.format.channels == 2)
        #expect(stream([.text(bytes)], format: .object(["channels": .bool(true)]))?.format.channels == 1)
        // A Format that is not an object is the empty format.
        #expect(stream([.text(bytes)], format: .array([.number(1)]))?.format == SoundStreamFormat())
        // Not a frame it changed: no bytes.
        #expect(stream([.text(bytes)], format: .text(""), fresh: false)?.data.isEmpty == true)
        // A loop that joins to more than 4 MiB hands on nothing rather than a cut-off stream.
        let half = Data(count: OrigamiBase64Type.byteLimit / 2 + 1).base64EncodedString()
        #expect(stream([.text(half), .text(half)], format: .text(""))?.data.isEmpty == true)
        #expect(stream([.text(half)], format: .text(""))?.data.count == OrigamiBase64Type.byteLimit / 2 + 1)
        // Play and Settings set the rows; an empty Play loop has none.
        let none = OrigamiSoundPlayback.evaluateStream([[.text(bytes)], [.text("")], [], [.text("")]], node: node, fresh: true)
        #expect(none.playback.isEmpty && none.rows.isEmpty)
        let three = OrigamiSoundPlayback.evaluateStream([[.text(bytes)], [.text("")], [.bool(true)],
                                                         [.text(""), .text(""), .text("")]], node: node, fresh: true)
        #expect(three.playback.map(\.player.row) == [0, 1, 2])
        #expect(three.playback.allSatisfy { $0.stream?.data == Data([7, 7]) && $0.play })
    }

    @Test func settingsAreReadAsOrigamiReadsJSON() {
        let node = UUID()
        func settings(_ value: Value) -> SoundPlayback? {
            OrigamiSoundPlayback.evaluate([[.text("a.wav")], [.bool(false)], [.pulse(false)], [.bool(false)], [value]],
                                          node: node, status: [:]).playback.first
        }
        // Missing keys keep their defaults; text is parsed and booleans are 0 or 1 (`asFloat`).
        let read = settings(.object(["Volume": .text("0.25"), "Pan": .bool(true), "volume": .number(9)]))
        #expect(read?.volume == 0.25)
        #expect(read?.pan == 1)
        #expect(read?.rate == 1)
        #expect(read?.pitch == 1)
        // The Sound Player itself enforces no range.
        #expect(settings(.object(["Rate": .number(64)]))?.rate == 64)
        // Not an object: every default.
        for value in [OrigamiJSON.undefined, .array([.number(2)]), .number(3)] {
            #expect(settings(value) == SoundPlayback(player: OrigamiSoundPlayer(node: node, row: 0), sound: "a.wav"))
        }
        // A Sound that is not a name is the empty sound; an empty loop is no player at all.
        let empty = OrigamiSoundPlayback.evaluate([[.number(4)], [.bool(true)], [.pulse(false)], [.bool(false)], [.text("")]],
                                                  node: node, status: [:])
        #expect(empty.playback.first?.sound == "")
        let none = OrigamiSoundPlayback.evaluate([[], [.bool(true)], [.pulse(false)], [.bool(false)], [.text("")]],
                                                 node: node, status: [:])
        #expect(none.playback.isEmpty && none.rows.isEmpty)
    }
}
