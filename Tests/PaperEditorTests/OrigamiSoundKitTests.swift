import Foundation
import PaperEngine
import PaperHost
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiSoundKitTests {
    private let sounds: Value = .array([.text("a.m4a"), .text("b.m4a"), .text("")])

    private func kit(_ sound: Double = 1) -> PatchNode {
        PatchNode(kind: OrigamiSoundKit.kind, inputs: ["sound": .number(sound), "sounds": sounds])
    }

    @Test func eachPulsePlaysFromTheStartAndTheSoundPausesFourSecondsAfterTheLast() throws {
        let button = PatchNode(kind: PatchKind.button)
        let kit = kit()
        var doc = PaperModel.Document(graph: Graph(nodes: [button, kit]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: kit.id, port: "play"))
        let reopened = try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper())
        let runtime = Runtime(document: reopened.document)
        let player = OrigamiSoundPlayer(node: kit.id, row: 0)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiSound(player, .play(name: "b.m4a", volume: 0.05))])
        runtime.tick(dt: 1)
        runtime.tick(dt: 1)
        #expect(runtime.takeEffects().isEmpty)
        // A pulse while Play still holds resets the player: the sound starts over.
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiSound(player, .play(name: "b.m4a", volume: 0.05))])
        // The Delay holds Play for 4 seconds from the frame the pulse ended, at 3.
        for _ in 0..<4 {
            runtime.tick(dt: 1)
            #expect(runtime.takeEffects().isEmpty)
        }
        runtime.tick(dt: 1)
        #expect(runtime.takeEffects() == [.origamiSound(player, .pause)])
        runtime.tick(dt: 1)
        #expect(runtime.takeEffects().isEmpty)
    }

    @Test func volumeAndSelectionEditsReachTheSoundThatHolds() {
        let button = PatchNode(kind: PatchKind.button)
        let kit = kit()
        var doc = PaperModel.Document(graph: Graph(nodes: [button, kit]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: kit.id, port: "play"))
        let runtime = Runtime(document: doc)
        let player = OrigamiSoundPlayer(node: kit.id, row: 0)
        runtime.tick(dt: 0)
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiSound(player, .play(name: "b.m4a", volume: 0.05))])
        func edit(_ change: (inout PatchNode) -> Void) -> [DeviceEffect] {
            doc.graph.update(kit.id, change)
            runtime.update(document: doc)
            runtime.tick(dt: 0.5)
            return runtime.takeEffects()
        }
        // Volume is held to 0–1 on its way into the component.
        var effects = edit { $0.inputs["volume"] = .number(2) }
        #expect(effects == [.origamiSound(player, .volume(1))])
        effects = edit { $0.inputs["volume"] = .number(0.25) }
        #expect(effects == [.origamiSound(player, .volume(0.25))])
        // Another sound is another player, which starts with Play already high.
        effects = edit { $0.inputs["sound"] = .number(0) }
        #expect(effects == [.origamiSound(player, .stop), .origamiSound(player, .play(name: "a.m4a", volume: 0.25))])
        // Past the last sound the Option Picker holds the last input, an empty sound.
        effects = edit { $0.inputs["sound"] = .number(7) }
        #expect(effects == [.origamiSound(player, .stop)])
        effects = edit { $0.inputs["sound"] = .number(-3) }
        #expect(effects == [.origamiSound(player, .play(name: "a.m4a", volume: 0.25))])
        // 4 seconds after the pulse ended (at 0.5) Play falls, and a later volume is not sent.
        effects = edit { $0.inputs["volume"] = .number(0.5) }
        #expect(effects == [.origamiSound(player, .volume(0.5))])
        runtime.tick(dt: 1.5)
        #expect(runtime.takeEffects() == [.origamiSound(player, .pause)])
        effects = edit { $0.inputs["volume"] = .number(0.75) }
        #expect(effects.isEmpty)
    }

    @Test func eachLoopRowPlaysOnItsOwnAndStopsWhenItLeaves() {
        let button = PatchNode(kind: PatchKind.button)
        let loop = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(1)],
                             valueType: .number, inputCount: 2)
        let kit = kit()
        var doc = PaperModel.Document(graph: Graph(nodes: [button, loop, kit]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: kit.id, port: "play"))
        doc.graph.connect(from: .init(node: loop.id, port: "loop"), to: .init(node: kit.id, port: "sound"))
        let runtime = Runtime(document: doc)
        let first = OrigamiSoundPlayer(node: kit.id, row: 0), second = OrigamiSoundPlayer(node: kit.id, row: 1)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [
            .origamiSound(first, .play(name: "a.m4a", volume: 0.05)), .origamiSound(second, .play(name: "b.m4a", volume: 0.05)),
        ])
        doc.graph.disconnect(input: .init(node: kit.id, port: "sound"))
        doc.graph.update(kit.id) { $0.inputs["sound"] = .number(0) }
        runtime.update(document: doc)
        runtime.tick(dt: 0.5)
        #expect(runtime.takeEffects() == [.origamiSound(second, .stop)])
    }

    @Test func restartingOrDeletingTheKitStopsItsSounds() {
        let button = PatchNode(kind: PatchKind.button)
        let kit = kit()
        var doc = PaperModel.Document(graph: Graph(nodes: [button, kit]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: kit.id, port: "play"))
        let runtime = Runtime(document: doc)
        let player = OrigamiSoundPlayer(node: kit.id, row: 0)
        runtime.tick(dt: 0)
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiSound(player, .play(name: "b.m4a", volume: 0.05))])
        runtime.restart()
        #expect(runtime.takeEffects() == [.origamiSound(player, .stop)])
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiSound(player, .play(name: "b.m4a", volume: 0.05))])
        doc.graph.remove(kit.id)
        runtime.update(document: doc)
        #expect(runtime.takeEffects() == [.origamiSound(player, .stop)])
    }

    @Test func anOffScreenHostSendsNoSound() {
        let button = PatchNode(kind: PatchKind.button)
        let kit = kit()
        var doc = PaperModel.Document(graph: Graph(nodes: [button, kit]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: kit.id, port: "play"))
        let host = PrototypeHost(package: DocumentPackage(document: doc), sendsRequests: false)
        var received: [DeviceEffect] = []
        host.onEffect = { received.append($0) }
        host.tick(of: 0)
        #expect(received.isEmpty)
        host.isOnScreen = false
        host.runtime.press(control: button.id)
        host.tick(of: 0)
        host.isOnScreen = true
        host.tick(of: 0)
        #expect(received.isEmpty)
        host.runtime.press(control: button.id)
        host.tick(of: 0)
        #expect(received == [.origamiSound(OrigamiSoundPlayer(node: kit.id, row: 0), .play(name: "b.m4a", volume: 0.05))])
    }

    @Test func libraryKitsTrackChangedBytesAndRenameOnlyTheirAssetReferences() throws {
        let sound = kit()
        let label = PatchNode(kind: "value", inputs: ["value": .text("b.m4a")], valueType: .text)
        let native = PatchNode(kind: "playSound", inputs: ["sound": .text("a.m4a")])
        var item = ComponentDefinition(name: "Controls", root: Layer(kind: .view), graph: Graph(nodes: [sound, label, native]))
        let ports = LibraryAssetPorts([item])
        var assets = ["a.m4a": Data([1]), "b.m4a": Data([2]), "unused.m4a": Data([3])]
        #expect(item.files(among: assets, ports: ports) == ["a.m4a", "b.m4a"])
        let before = try item.fingerprint(assets: assets, ports: ports)
        assets["b.m4a"] = Data([4])
        let after = try item.fingerprint(assets: assets, ports: ports)
        #expect(before != after)
        item.renameAssets(["a.m4a": "a 2.m4a", "b.m4a": "b 2.m4a"], ports: ports)
        #expect(item.graph.node(sound.id)?.inputs["sounds"] == .array([.text("a 2.m4a"), .text("b 2.m4a"), .text("")]))
        #expect(item.graph.node(native.id)?.inputs["sound"] == .text("a 2.m4a"))
        #expect(item.graph.node(label.id)?.inputs["value"] == .text("b.m4a"))
    }

    @Test func copiedKitsBringTheirSoundsUnderTheNamesTheyArePastedAs() {
        let kit = kit()
        let renamed = DocumentFragment.renamingAssets(in: kit, ["b.m4a": "b 2.m4a"])
        #expect(renamed.inputs["sounds"] == .array([.text("a.m4a"), .text("b 2.m4a"), .text("")]))
    }
}

/// The Sound Kit as Origami ships it. Point TANGO_ORIGAMI_SYSTEM_PATCHES at Origami's
/// Apps/Diamond/Patches directory.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiSoundKitStockTests {
    @Test func stockKitPlaysTheDocumentsOwnSoundsAfterEditingAndSaving() throws {
        let (graph, document) = try OrigamiFixture.stock("origami.SoundKit")
        #expect(!graph.warnings.contains { $0.contains("omitted") || $0.contains("not supported") })
        let sourceID = try #require(graph.patches.first { $0.value.prototype == "origami.SoundKit" }?.key)
        let source = try #require(graph.patches[sourceID])
        var doc = document
        let kit = try #require(doc.graph.nodes.first { $0.kind == OrigamiSoundKit.kind })
        #expect(source.inputs.compactMap { graph.ports[sourceID]?[$0.id] } == ["sound", "play", "volume"])
        #expect(kit.inputs["volume"] == .number(0.05))
        // The Option Picker's 41 sound inputs: the 39 menu entries, in menu order, then two empty ones.
        let sounds = try #require(kit.inputs["sounds"]?.arrayValue).map(\.textValue)
        #expect(sounds.count == 41)
        #expect(sounds[0] == "812535726706811836.m4a") // Button 1
        #expect(sounds[7] == "13569038638005413364.m4a") // Collapse
        #expect(sounds[15] == "4345448572083893483.m4a") // Success 1
        #expect(sounds[38] == "14575664720991115980.m4a") // Notification 9, stored as Notification 10.m4a
        #expect(sounds[39...].allSatisfy { $0.isEmpty })
        #expect(Set(sounds[..<39]).count == 39)
        #expect(sounds[..<39].allSatisfy { graph.assets[$0] != nil })

        let button = doc.graph.add(PatchNode(kind: PatchKind.button))
        doc.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: kit.id, port: "play"))
        doc.graph.update(kit.id) {
            $0.inputs["sound"] = .number(15)
            $0.inputs["volume"] = .number(0.5)
        }
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: doc, assets: graph.assets).fileWrapper())
        let success = sounds[15]
        #expect(package.assets[success] == graph.assets[success])
        let runtime = Runtime(document: package.document)
        let player = OrigamiSoundPlayer(node: kit.id, row: 0)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        runtime.press(control: button)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiSound(player, .play(name: success, volume: 0.5))])
        for _ in 0..<4 {
            runtime.tick(dt: 1)
            #expect(runtime.takeEffects().isEmpty)
        }
        runtime.tick(dt: 1)
        #expect(runtime.takeEffects() == [.origamiSound(player, .pause)])
    }

    @Test func anEditedKitIsLeftOutWithAWarning() throws {
        let folder = try #require(OrigamiFixture.stockFolders()["origami.SoundKit"])
        var data = try Data(contentsOf: folder.appendingPathComponent("graph"))
        let stock = Data("origami.SoundPlayerSettings".utf8), edited = Data("origami.SoundPlayerSettingz".utf8)
        var replaced = 0
        while let range = data.range(of: stock) {
            data.replaceSubrange(range, with: edited)
            replaced += 1
        }
        #expect(replaced > 0)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".diamond")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copy) }
        try data.write(to: copy.appendingPathComponent("graph"))
        let (graph, document) = try OrigamiFixture.stock(in: copy)
        #expect(graph.warnings.contains("“Sound Kit” was omitted because its component was edited. Tango plays only the stock Sound Kit."))
        #expect(!document.graph.nodes.contains { $0.kind == OrigamiSoundKit.kind })
    }
}
