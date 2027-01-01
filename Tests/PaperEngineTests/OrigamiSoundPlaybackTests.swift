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
