import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's timing patches become the patches that run Origami's own timing, with the
/// settings each was saved with (ports and builtins as in the Welcome window's examples).
@Suite struct OrigamiAnimationImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    private func imported(_ patches: [UInt64: OrigamiGraph.SourcePatch], values: [UInt64: Value] = [:]) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = patches
        graph.patchOrder = patches.keys.sorted()
        graph.values = values
        try graph.createNodes()
        return graph
    }

    @Test func restartKeepsItsPulseCableAfterReopeningAndIgnoresStartup() throws {
        let graph = try imported([
            1: .init(builtin: 11002, prototype: "builtin.restart.prototype", name: "Restart Prototype",
                     inputs: [Port(id: 11, name: "Restart", type: 5, subtype: 1, tag: 1)], outputs: []),
        ])
        let restart = try #require(graph.nodes[1])
        let port = try #require(graph.ports[1]?[11])
        var editable = Graph(nodes: [restart])
        let button = editable.add(PatchNode(kind: PatchKind.button))
        editable.connect(from: .init(node: button, port: "pressed"), to: .init(node: restart.id, port: port))
        let document = PaperModel.Document(graph: editable)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.press(control: button)
        runtime.tick(dt: 0)
        runtime.tick(dt: 1)
        #expect(runtime.frameCount == 2)
        runtime.press(control: button)
        runtime.tick(dt: 1)
        #expect(runtime.time == 2)
        runtime.tick(dt: 0)
        #expect(runtime.time == 0 && runtime.frameCount == 1)
    }

    @Test func transitionsKeepPrecisionAndGenericPortsAfterReopening() throws {
        let graph = try imported([
            1: .init(builtin: 1007, prototype: "builtin.transition", name: "Transition",
                     inputs: [Port(id: 11, name: "Progress", type: 0), Port(id: 12, name: "Start", type: 0),
                              Port(id: 13, name: "End", type: 0)], outputs: [Port(id: 14, name: "", type: 0)]),
            2: .init(builtin: 1007, prototype: "builtin.transition", name: "Transition",
                     inputs: [Port(id: 21, name: "Progress", type: 0), Port(id: 22, name: "Start", type: 1),
                              Port(id: 23, name: "End", type: 1)], outputs: [Port(id: 24, name: "", type: 1)]),
        ], values: [11: .number(0.5377777699555564), 12: .number(90), 13: .number(180),
                    21: .number(1.25), 22: .point(.init(x: 4, y: 12)), 23: .point(.init(x: 8, y: 4))])
        let scalar = try #require(graph.nodes[1])
        let point = try #require(graph.nodes[2])
        #expect(scalar.valueType == .number && point.valueType == .point)
        #expect(graph.ports[1]?[14] == "value" && graph.ports[2]?[24] == "value")
        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen), graph: Graph(nodes: [scalar, point]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: scalar.id, port: "value")) == [.number(138.39999929600006)])
        #expect(runtime.outputValues(.init(node: point.id, port: "value")) == [.point(.init(x: 9, y: 2))])
    }

    @Test func delayOneAndWaitKeepTheirPortsAndTypeDefaultsAfterReopening() throws {
        func delay(_ id: UInt64, _ type: UInt64, _ subtype: UInt64 = 0) -> OrigamiGraph.SourcePatch {
            .init(builtin: 4002, prototype: "builtin.delay1", name: "Delay 1",
                  inputs: [Port(id: id, name: "", type: type, subtype: subtype, tag: 1)],
                  outputs: [Port(id: id + 1, name: "", type: type, subtype: subtype, tag: 2)])
        }
        let vector = Value.array([.number(2), .number(3), .number(4)])
        let graph = try imported([
            1: delay(11, 5, 1),
            2: .init(builtin: 4022, prototype: "builtin.waitTimer", name: "Wait",
                     inputs: [Port(id: 21, name: "Start", type: 5, subtype: 1, tag: 2),
                              Port(id: 22, name: "Duration", type: 0, subtype: 7, tag: 1)],
                     outputs: [Port(id: 23, name: "", type: 5, tag: 101)]),
            3: delay(31, 1, 1), 4: delay(41, 2), 5: delay(51, 3, 4), 6: delay(61, 30),
        ], values: [22: .number(0.25), 31: .point(.init(x: 4, y: 7)), 41: vector,
                    51: .color(.black), 61: .color(.clear)])
        let pulse = try #require(graph.nodes[1])
        let wait = try #require(graph.nodes[2])
        #expect(pulse.kind == "origamiDelayOne" && pulse.valueType == .pulse)
        #expect(graph.ports[1]?[11] == "value" && graph.ports[1]?[12] == "value")
        #expect(wait.kind == "origamiWait" && wait.inputs["duration"] == .number(0.25))
        #expect(graph.ports[2] == [21: "start", 22: "duration", 23: "fired"])
        var editable = Graph(nodes: graph.patchOrder.compactMap { graph.nodes[$0] })
        let start = editable.add(PatchNode(kind: "startPulse"))
        editable.connect(from: .init(node: start, port: "pulse"), to: .init(node: pulse.id, port: "value"))
        editable.connect(from: .init(node: pulse.id, port: "value"), to: .init(node: wait.id, port: "start"))
        let document = PaperModel.Document(graph: editable)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func output(_ id: UInt64) -> Value? {
            graph.nodes[id].flatMap { runtime.outputValue(.init(node: $0.id, port: "value")) }
        }
        let fired = PortRef(node: wait.id, port: "fired")
        runtime.tick(dt: 0)
        #expect(output(3) == .point(.zero))
        #expect(output(4) == .array([.number(0), .number(0), .number(0)]))
        #expect(output(5) == .color(.clear))
        #expect(output(6) == .color(.black))
        runtime.tick(dt: 1)
        #expect(output(3) == .point(.init(x: 4, y: 7)))
        #expect(output(4) == vector)
        #expect(output(5) == .color(.black))
        #expect(output(6) == .color(.clear))
        #expect(runtime.outputValue(fired) == .bool(false))
        runtime.tick(dt: 0.25)
        #expect(runtime.outputValue(fired) == .bool(true))
    }

    @Test func timingPatchesKeepTheirSettings() throws {
        let graph = try imported([
            1: .init(builtin: 4004, prototype: "builtin.bouncy", name: "Pop Animation",
                     inputs: [Port(id: 11, name: "Number", defaultValue: .point(.zero), type: 1),
                              Port(id: 12, name: "Bounciness", defaultValue: .number(5), type: 0),
                              Port(id: 13, name: "Speed", defaultValue: .number(10), type: 0)],
                     outputs: [Port(id: 14, name: "Progress", type: 1)]),
            2: .init(builtin: 4014, prototype: "builtin.classicAnimation", name: "Classic Animation",
                     inputs: [Port(id: 21, name: "Number", defaultValue: .number(0), type: 0),
                              Port(id: 22, name: "Duration", defaultValue: .number(0.4), type: 0),
                              Port(id: 23, name: "Curve", defaultValue: .number(0), type: 6)],
                     outputs: [Port(id: 24, name: "", type: 0)]),
            3: .init(builtin: 4015, prototype: "builtin.repeatingMotion", name: "Repeating Animation",
                     inputs: [Port(id: 31, name: "Enable", defaultValue: .bool(true), type: 5),
                              Port(id: 32, name: "Duration", defaultValue: .number(1), type: 0),
                              Port(id: 33, name: "Curve", defaultValue: .number(3), type: 6),
                              Port(id: 34, name: "Mirrored", defaultValue: .bool(true), type: 5),
                              Port(id: 35, name: "Reset", defaultValue: .bool(false), type: 5, subtype: 1)],
                     outputs: [Port(id: 36, name: "Progress", type: 0)]),
            4: .init(builtin: 4009, prototype: "builtin.delay", name: "Delay",
                     inputs: [Port(id: 41, name: "Value", defaultValue: .bool(false), type: 5),
                              Port(id: 42, name: "Duration", defaultValue: .number(1), type: 0),
                              Port(id: 43, name: "Style", defaultValue: .number(0), type: 6)],
                     outputs: [Port(id: 44, name: "Value", type: 5)]),
            5: .init(builtin: 4013, prototype: "builtin.smoothValue", name: "Smooth Value",
                     inputs: [Port(id: 51, name: "Value", defaultValue: .number(0), type: 0),
                              Port(id: 52, name: "Hysterisis", defaultValue: .number(0.4), type: 0),
                              Port(id: 53, name: "Reset", defaultValue: .bool(false), type: 5)],
                     outputs: [Port(id: 54, name: "", type: 0)]),
        ], values: [12: .number(11), 13: .number(22), 22: .number(0.125), 23: .number(11), 32: .number(2), 33: .number(0),
                    34: .bool(false), 42: .number(0.2), 43: .number(2), 52: .number(0.8)])

        let pop = try #require(graph.nodes[1])
        #expect(pop.kind == "origamiPopAnimation" && pop.valueType == .point)
        #expect(pop.inputs["bounciness"] == .number(11) && pop.inputs["speed"] == .number(22))
        #expect(graph.ports[1]?[11] == "value" && graph.ports[1]?[14] == "value")

        let classic = try #require(graph.nodes[2])
        #expect(classic.kind == "origamiClassicAnimation" && classic.valueType == .number)
        #expect(classic.inputs["duration"] == .number(0.125) && classic.inputs["curve"] == .number(11))
        #expect(graph.ports[2]?[24] == "value")

        let repeating = try #require(graph.nodes[3])
        #expect(repeating.kind == "origamiRepeatingAnimation")
        #expect(repeating.inputs["duration"] == .number(2) && repeating.inputs["curve"] == .number(0))
        #expect(repeating.inputs["mirrored"] == .bool(false) && graph.ports[3]?[35] == "reset")

        let delay = try #require(graph.nodes[4])
        #expect(delay.kind == "origamiDelay" && delay.valueType == .bool)
        #expect(delay.inputs["duration"] == .number(0.2) && delay.inputs["style"] == .number(2))

        let smooth = try #require(graph.nodes[5])
        #expect(smooth.kind == "origamiSmoothValue" && smooth.inputs["rising"] == .number(0.8))
        #expect(graph.ports[5]?[54] == "value" && graph.ports[5]?[53] == "reset")

        #expect(!graph.warnings.contains { $0.contains("timing") || $0.contains("not supported") })
    }

    @Test func springPatchesAndConvertersMapToOrigamisSprings() throws {
        let graph = try imported([
            1: .init(builtin: 4027, prototype: "builtin.springAnimation", name: "Spring Animation",
                     inputs: [Port(id: 11, name: "Number", type: 0), Port(id: 12, name: "Mass", type: 0),
                              Port(id: 13, name: "Tension", type: 0), Port(id: 14, name: "Friction", type: 0),
                              Port(id: 15, name: "Gesture Active", type: 5), Port(id: 16, name: "Gesture Velocity", type: 0)],
                     outputs: [Port(id: 17, name: "", type: 0)]),
            2: .init(builtin: 4063, prototype: "builtin.fluidSpringAnimation", name: "Fluid Spring Animation",
                     inputs: [Port(id: 21, name: "Value", defaultValue: .point(.zero), type: 1), Port(id: 22, name: "Response", type: 0),
                              Port(id: 23, name: "Damping", type: 0)],
                     outputs: [Port(id: 24, name: "", type: 1), Port(id: 25, name: "Settled", type: 5)]),
            3: .init(builtin: 4028, prototype: "builtin.springConverter", name: "Spring Converter",
                     inputs: [Port(id: 31, name: "Response", type: 0)],
                     outputs: [Port(id: 32, name: "Bouciness", type: 0)]),
            4: .init(builtin: 4064, prototype: "builtin.fluidSpringConverter", name: "Fluid Spring Converter",
                     inputs: [Port(id: 41, name: "Bounce", type: 0)], outputs: [Port(id: 42, name: "Damping", type: 0)]),
        ], values: [13: .number(300), 14: .number(20), 22: .number(0.3)])

        #expect(graph.nodes[1]?.kind == "origamiSpringAnimation")
        #expect(graph.nodes[1]?.inputs["tension"] == .number(300) && graph.nodes[1]?.inputs["friction"] == .number(20))
        #expect(graph.ports[1]?[15] == "gestureActive" && graph.ports[1]?[17] == "value")
        #expect(graph.nodes[2]?.kind == "origamiFluidSpring" && graph.nodes[2]?.valueType == .point)
        #expect(graph.nodes[2]?.inputs["response"] == .number(0.3) && graph.ports[2]?[24] == "value" && graph.ports[2]?[25] == "settled")
        #expect(graph.nodes[3]?.kind == "origamiSpringConverter" && graph.ports[3]?[32] == "bounciness")
        #expect(graph.nodes[4]?.kind == "origamiFluidSpringConverter" && graph.ports[4]?[41] == "bounce")
    }

    @Test func popSwitchKeepsItsBouncinessAndSpeed() throws {
        let graph = try imported([
            1: .init(builtin: 0, prototype: "origami.PopSwitch", name: "Pop Switch",
                     inputs: [Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5),
                              Port(id: 12, name: "Start Value", defaultValue: .number(0), type: 0),
                              Port(id: 13, name: "End Value", defaultValue: .number(-150), type: 0),
                              Port(id: 14, name: "Bounciness", defaultValue: .number(5), type: 0),
                              Port(id: 15, name: "Speed", defaultValue: .number(10), type: 0)],
                     outputs: [Port(id: 16, name: "Value", type: 0)]),
        ], values: [12: .number(100), 13: .number(-100), 14: .number(1), 15: .number(9)])
        let node = try #require(graph.nodes[1])
        #expect(node.kind == "origamiPopSwitch")
        // Bounciness and Speed are native, editable inputs of the imported Pop Switch.
        #expect(node.inputs["start"] == .number(100) && node.inputs["end"] == .number(-100))
        #expect(node.inputs["bounciness"] == .number(1) && node.inputs["speed"] == .number(9))
        #expect(node.inputs["enabled"] == .bool(true))
        #expect(graph.ports[1]?[16] == "value")
        #expect(!graph.warnings.contains { $0.contains("bounciness") || $0.contains("speed") || $0.contains("spring timing") })
    }
}
