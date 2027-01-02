import AppKit
import Foundation
import PaperEngine
import PaperHost
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiHapticImportTests {
    @Test func playIsAnEventAndPlayedFrameIsOneBasedAfterReopening() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 4001, name: "Trigger",
                  inputs: [.init(id: 11, tag: 1, type: 5, subtype: 1)], outputs: [.init(id: 12, tag: 2, type: 5, subtype: 1)]),
            .init(id: 2, builtin: 7108, name: "Feedback", inputs: [
                .init(id: 21, tag: 3, type: 13, literal: .json(.map([("Version", .int(1)), ("Pattern", .array([
                    .map([("Event", .map([("EventType", .string("HapticTransient")), ("Time", .float(0))]))]),
                ]))]))),
                .init(id: 22, tag: 1, type: 6, literal: .integer(10), subtype: 2),
                .init(id: 23, tag: 2, type: 5, subtype: 1),
            ], outputs: [.init(id: 24, tag: 1001, type: 6, literal: .integer(-1))]),
            .init(id: 3, builtin: 4001, name: "Frame", inputs: [.init(id: 31, tag: 1, type: 6)],
                  outputs: [.init(id: 32, tag: 2, type: 6)]),
        ], cables: [((1, 12), (2, 23)), ((2, 24), (3, 31))])
        let imported = try OrigamiImport.load(data)
        #expect(!imported.warnings.contains { $0.contains("omitted") || $0.contains("not supported") })
        var doc = imported.package.document
        let input = try #require(doc.graph.nodes.first { $0.name == "Trigger" })
        let feedback = try #require(doc.graph.nodes.first { $0.kind == "origamiHapticPlayer" })
        let frame = try #require(doc.graph.nodes.first { $0.name == "Frame" })
        let button = doc.graph.add(PatchNode(kind: PatchKind.button))
        doc.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: input.id, port: "value"))
        let reopened = try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper())
        let runtime = Runtime(document: reopened.document)
        let counter = PortRef(node: frame.id, port: "value")
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        #expect(runtime.outputValue(counter) == .number(0))
        let pattern: Value = .object(["Version": .number(1), "Pattern": .array([
            .object(["Event": .object(["EventType": .text("HapticTransient"), "Time": .number(0)])]),
        ])])
        for tick in [2, 3] {
            runtime.press(control: button)
            runtime.tick(dt: 0)
            #expect(runtime.outputValue(counter) == .number(Double(tick)))
            #expect(runtime.takeEffects() == [.origamiHaptic(.custom, pattern: pattern)])
        }
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(counter) == .number(0))
        #expect(runtime.takeEffects().isEmpty)
        doc.graph.update(feedback.id) { $0.inputs["type"] = .number(4) }
        runtime.update(document: doc)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        runtime.press(control: button)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiHaptic(.impactHeavy)])
    }

    @Test func outOfRangeTrackpadChoicesDoNotTriggerFeedback() {
        var graph = Graph()
        let mac = graph.add(PatchNode(kind: "origamiHapticmacOS", inputs: ["type": .number(1e30)]))
        let button = graph.add(PatchNode(kind: PatchKind.button))
        graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: mac, port: "play"))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.press(control: button)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
    }

    @Test func agentEditsCustomPatternsAndTrackpadTypeAcrossReopening() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 7108, name: "Feedback", inputs: [
                .init(id: 11, tag: 1, type: 6, subtype: 2),
                .init(id: 12, tag: 2, type: 5, subtype: 1),
                .init(id: 13, tag: 3, type: 13),
            ], outputs: [.init(id: 14, tag: 1001, type: 6)]),
        ], cables: [])
        var doc = try OrigamiImport.load(data).package.document
        let player = try #require(doc.graph.nodes.first { $0.kind == "origamiHapticPlayer" })
        let phone = doc.graph.add(PatchNode(kind: "origamiHapticiOS"))
        let mac = doc.graph.add(PatchNode(kind: "origamiHapticmacOS"))
        let event: [String: Any] = ["Time": 0.125, "EventType": "HapticTransient"]
        let pattern: [String: Any] = ["Version": 1, "Pattern": [["Event": event]]]
        let expected: Value = .object(["Version": .number(1), "Pattern": .array([
            .object(["Event": .object(["Time": .number(0.125), "EventType": .text("HapticTransient")])]),
        ])])
        let edits: [(NodeID, [String: Any], Double, DeviceEffect)] = [
            (phone, ["type": "Custom Pattern", "file": pattern], 7, .origamiHaptic(.custom, pattern: expected)),
            (player.id, ["type": "Custom Pattern (iOS)", "ahap": pattern], 10, .origamiHaptic(.custom, pattern: expected)),
            (mac, ["type": "Level Change"], 1, .origamiHaptic(.levelChange)),
        ]
        let buttons = edits.map { id, _, _, _ in
            let button = doc.graph.add(PatchNode(kind: PatchKind.button))
            doc.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: id, port: "play"))
            return button
        }
        let store = DocumentStore(package: .init(document: doc))
        let operations: [[String: Any]] = edits.map { id, inputs, _, _ in
            ["op": "set_inputs", "patch": id.uuidString, "inputs": inputs]
        }
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
        #expect(!result.isError, "\(result.text)")
        let reopened = try DocumentPackage(fileWrapper: DocumentPackage(document: store.document).fileWrapper())
        let runtime = Runtime(document: reopened.document)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        for (button, (id, _, index, effect)) in zip(buttons, edits) {
            #expect(reopened.document.graph.node(id)?.inputs["type"] == .number(index))
            runtime.press(control: button)
            runtime.tick(dt: 0)
            #expect(runtime.takeEffects() == [effect])
        }
    }

    @Test func aPulseReadsTheCurrentTypeInEachLoopRow() {
        let button = PatchNode(kind: PatchKind.button)
        let loop = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(1), "value1": .number(6)],
                             valueType: .number, inputCount: 2)
        let haptic = PatchNode(kind: "origamiHapticiOS")
        var doc = PaperModel.Document(graph: Graph(nodes: [button, loop, haptic]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: haptic.id, port: "play"))
        doc.graph.connect(from: .init(node: loop.id, port: "loop"), to: .init(node: haptic.id, port: "type"))
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiHaptic(.impactLight), .origamiHaptic(.error)])
        doc.graph.update(loop.id) { $0.inputs["value1"] = .number(0) }
        runtime.update(document: doc)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)
        runtime.press(control: button.id)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.origamiHaptic(.impactLight), .origamiHaptic(.selection)])
    }

    @Test func headlessEventsAreDrainedRatherThanPlayedWhenAHostAttaches() {
        let button = PatchNode(kind: PatchKind.button)
        let vibrate = PatchNode(kind: "origamiVibrate")
        var doc = PaperModel.Document(graph: Graph(nodes: [button, vibrate]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: vibrate.id, port: "play"))
        let start = doc.graph.add(PatchNode(kind: "startPulse"))
        let opening = doc.graph.add(PatchNode(kind: "origamiHapticiOS"))
        doc.graph.connect(from: .init(node: start, port: "pulse"), to: .init(node: opening, port: "play"))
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
        #expect(received == [.origamiHaptic(.vibrate)])
    }

    @Test func trackpadUsesStockFallbacksAndIgnoresPhoneOnlyPatterns() {
        let services = DeviceServices(runtime: Runtime(document: PaperModel.Document()))
        var heard: [NSHapticFeedbackManager.FeedbackPattern] = []
        services.performTrackpadFeedback = { heard.append($0) }
        for type in [OrigamiHaptic.vibrate, .selection, .impactLight, .impactMedium, .impactHeavy,
                     .success, .warning, .error, .alignment, .levelChange, .custom] {
            services.perform(.origamiHaptic(type))
        }
        #expect(heard == [.alignment, .levelChange, .levelChange, .levelChange,
                          .alignment, .alignment, .alignment, .alignment, .levelChange])
    }
}

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiHapticStockTests {
    @Test func stockInterfacesSurviveEditingAndSaving() throws {
        let fixtures: [(String, String, [OrigamiHaptic])] = [
            ("origami.HapticiOS", "origamiHapticiOS", [OrigamiHaptic.selection, .impactLight, .impactMedium, .impactHeavy,
                                                      .success, .warning, .error, .custom]),
            ("origami.HapticmacOS", "origamiHapticmacOS", [.alignment, .levelChange]),
            ("origami.Vibrate", "origamiVibrate", [.vibrate]),
        ]
        for (prototype, kind, types) in fixtures {
            let (graph, document) = try OrigamiFixture.stock(prototype)
            #expect(!graph.warnings.contains { $0.contains("omitted") || $0.contains("not supported") })
            var doc = document
            let haptic = try #require(doc.graph.nodes.first { $0.kind == kind })
            let sourceID = try #require(graph.patches.first { $0.value.prototype == prototype }?.key)
            let source = try #require(graph.patches[sourceID])
            let mapped = source.inputs.compactMap { graph.ports[sourceID]?[$0.id] }
            let native = PatchRegistry.standard.ports(for: haptic)
            #expect(mapped == native.inputs.map(\.id))
            #expect(native.inputs.map(\.type) == source.inputs.map { $0.type == 13 ? .json : $0.signalType ?? .text })
            let button = doc.graph.add(PatchNode(kind: PatchKind.button))
            doc.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: haptic.id, port: "play"))
            for (index, type) in types.enumerated() {
                if index != 0 { doc.graph.update(haptic.id) { $0.inputs["type"] = .number(Double(index)) } }
                let file: Value = .object(["Version": .number(1)])
                if type == .custom { doc.graph.update(haptic.id) { $0.inputs["file"] = file } }
                let reopened = try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper())
                let runtime = Runtime(document: reopened.document)
                runtime.tick(dt: 0)
                #expect(runtime.takeEffects().isEmpty)
                runtime.press(control: button)
                runtime.tick(dt: 0)
                #expect(runtime.takeEffects() == [.origamiHaptic(type, pattern: type == .custom ? file : nil)])
            }
        }
    }
}
