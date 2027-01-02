import Foundation
import Testing
@testable import PaperModel
@testable import PaperEngine

/// An imported Interaction's or Layer Info's Layer input, cabled: each frame it names the
/// view the patch observes or reads by its ID, as Origami's Layer port does when a wireless
/// Receiver or another Layer Info's Parent feeds it.
@Suite struct OrigamiLayerTargetTests {
    let frame = 1.0 / 60.0

    func out(_ runtime: Runtime, _ node: NodeID, _ port: String) -> Value {
        runtime.outputValue(PortRef(node: node, port: port)) ?? .number(.nan)
    }

    static func box(_ name: String, x: Double = 0, y: Double = 0, width: Double = 200, height: Double = 200) -> Layer {
        Layer(name: name, kind: .view, properties: [
            .position: .point(Point2(x: x, y: y)), .size: .size(Size2(width: width, height: height)),
        ])
    }

    static func importedInteraction(on layer: LayerID? = nil) -> PatchNode {
        var node = PatchNode(kind: PatchKind.interaction, position: .zero, layerID: layer)
        node.origamiInteraction = true
        node.observesDescendantTouches = true
        return node
    }

    /// Whether the Interaction is down while a finger presses at `point`.
    func press(_ runtime: Runtime, _ interaction: NodeID, at point: Point2) -> [Value] {
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        let down = runtime.outputValues(PortRef(node: interaction, port: "down"))
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
        return down
    }

    @Test func aCableOverridesTheAttachedViewAndFollowsWhatItNames() throws {
        let card = Self.box("Card"), other = Self.box("Other", y: 400)
        let interaction = Self.importedInteraction(on: card.id)
        let value = PatchNode(kind: "value", position: .zero, inputs: ["value": .text(other.id.uuidString)], valueType: .text)
        var document = Document(screen: Layer(kind: .screen, children: [card, other]), graph: Graph(nodes: [value, interaction]))
        document.graph.connect(from: PortRef(node: value.id, port: "value"), to: PortRef(node: interaction.id, port: "layer"))
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        #expect(reopened.graph.connection(into: PortRef(node: interaction.id, port: "layer"))?.from
            == PortRef(node: value.id, port: "value"))
        #expect(reopened.graph.node(interaction.id)?.layerID == card.id)

        let runtime = Runtime(document: reopened)
        runtime.tick(dt: frame)
        #expect(runtime.cabledLayers(of: interaction.id) == [other.id])
        #expect(press(runtime, interaction.id, at: Point2(x: 100, y: 500)) == [.bool(true)])
        #expect(press(runtime, interaction.id, at: Point2(x: 100, y: 100)) == [.bool(false)])

        // Naming the card moves it there once it has run, and Other is let go.
        var renamed = reopened
        renamed.graph.update(value.id) { $0.inputs["value"] = .text(card.id.uuidString) }
        runtime.update(document: renamed)
        runtime.tick(dt: frame)
        #expect(press(runtime, interaction.id, at: Point2(x: 100, y: 100)) == [.bool(true)])
        #expect(press(runtime, interaction.id, at: Point2(x: 100, y: 500)) == [.bool(false)])

        // Without the cable, the view it is attached to is observed again.
        var unwired = renamed
        unwired.graph.disconnect(input: PortRef(node: interaction.id, port: "layer"))
        unwired.graph.update(value.id) { $0.inputs["value"] = .text(other.id.uuidString) }
        runtime.update(document: unwired)
        runtime.tick(dt: frame)
        #expect(runtime.cabledLayers(of: interaction.id) == nil)
        #expect(press(runtime, interaction.id, at: Point2(x: 100, y: 100)) == [.bool(true)])
        #expect(press(runtime, interaction.id, at: Point2(x: 100, y: 500)) == [.bool(false)])
    }

    @Test func selectingALayerRepairsUnboundReadersAndOverridesAttachments() throws {
        let card = Self.box("Card"), other = Self.box("Other", y: 400, width: 120)
        for attachment in [nil, card.id] as [LayerID?] {
            let interaction = Self.importedInteraction(on: attachment)
            let info = PatchNode(kind: "origamiLayerInfo", layerID: attachment)
            let screen = Layer(kind: .screen, children: [card, other])
            var document = Document(screen: screen, graph: Graph(nodes: [interaction, info]))
            let runtime = Runtime(document: document)
            #expect(runtime.settle(within: 1))
            #expect(out(runtime, info.id, "enabled") == .bool(attachment != nil))
            for layer in [other, screen, card] {
                for id in [interaction.id, info.id] {
                    document.graph.update(id) { $0.inputs["layer"] = .text(layer.id == screen.id ? "" : layer.id.uuidString) }
                }
                runtime.update(document: try Document.decode(from: document.encoded()))
                #expect(runtime.settle(within: 1))
                #expect(out(runtime, info.id, "size") == layer.value(.size))
                #expect(press(runtime, interaction.id, at: Point2(x: 60, y: 450)) == [.bool(layer.id != card.id)])
                #expect(press(runtime, interaction.id, at: Point2(x: 60, y: 100)) == [.bool(layer.id != other.id)])
            }
        }
    }

    @Test func aCabledTargetGivesOneRowPerCopyOfTheViewItNames() {
        let row = Self.box("Row", width: 75, height: 100)
        let positions = PatchNode(kind: "loopBuilder", position: .zero,
                                  inputs: ["value0": .number(0), "value1": .number(100), "value2": .number(200)],
                                  valueType: .number, inputCount: 3)
        let name = PatchNode(kind: "value", position: .zero, inputs: ["value": .text(row.id.uuidString)], valueType: .text)
        let interaction = Self.importedInteraction()
        let info = PatchNode(kind: "origamiLayerInfo", position: .zero)
        var document = Document(screen: Layer(kind: .screen, children: [row]), graph: Graph(nodes: [positions, name, interaction, info]))
        let view = document.graph.viewNode(layer: row.id)!.id
        document.graph.connect(from: PortRef(node: positions.id, port: "loop"), to: PortRef(node: view, port: "x"))
        document.graph.connect(from: PortRef(node: name.id, port: "value"), to: PortRef(node: interaction.id, port: "layer"))
        document.graph.connect(from: PortRef(node: name.id, port: "value"), to: PortRef(node: info.id, port: "layer"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.cabledLayers(of: interaction.id) == [row.id, row.id, row.id])
        #expect(runtime.outputValues(PortRef(node: info.id, port: "enabled")) == Array(repeating: .bool(true), count: 3))
        #expect(runtime.outputValues(PortRef(node: info.id, port: "size"))
            == Array(repeating: .size(Size2(width: 75, height: 100)), count: 3))
        #expect(press(runtime, interaction.id, at: Point2(x: 240, y: 50)) == [.bool(false), .bool(false), .bool(true)])
        runtime.send(.touchDown(Point2(x: 130, y: 50)))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(Point2(x: 130, y: 50)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValues(PortRef(node: interaction.id, port: "tap")) == [.pulse(false), .pulse(true), .pulse(false)])
    }

    @Test(arguments: ["missing", UUID().uuidString])
    func aNameThatMatchesNoViewObservesNothing(name: String) throws {
        let card = Self.box("Card")
        let value = PatchNode(kind: "value", position: .zero, inputs: ["value": .text(name)], valueType: .text)
        let interaction = Self.importedInteraction()
        let info = PatchNode(kind: "origamiLayerInfo", position: .zero)
        var document = Document(screen: Layer(kind: .screen, children: [card]), graph: Graph(nodes: [value, interaction, info]))
        document.graph.connect(from: PortRef(node: value.id, port: "value"), to: PortRef(node: interaction.id, port: "layer"))
        document.graph.connect(from: PortRef(node: value.id, port: "value"), to: PortRef(node: info.id, port: "layer"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.cabledLayers(of: interaction.id) == [nil])
        #expect(runtime.cabledLayers(of: info.id) == [nil])
        #expect(press(runtime, interaction.id, at: Point2(x: 100, y: 100)) == [.bool(false)])
        #expect(press(runtime, interaction.id, at: Point2(x: 300, y: 600)) == [.bool(false)])
        #expect(out(runtime, info.id, "enabled") == .bool(false))
        #expect(out(runtime, info.id, "size") == .size(.zero))
        #expect(out(runtime, info.id, "parent") == .text(""))
        runtime.advance(seconds: 0.1)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func aParentCabledIntoLayerInfoIsReadFromTheLastLayout() throws {
        var container = Self.box("Container", x: 20, y: 40, width: 200, height: 100)
        let child = Self.box("Child", width: 50, height: 50)
        container.children = [child]
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 320, height: 480))], children: [container])
        let own = PatchNode(kind: "origamiLayerInfo", position: .zero, layerID: child.id)
        let parent = PatchNode(kind: "origamiLayerInfo", position: .zero)
        let root = PatchNode(kind: "origamiLayerInfo", position: .zero)
        var document = Document(screen: screen, graph: Graph(nodes: [root, parent, own]))
        document.graph.connect(from: PortRef(node: own.id, port: "parent"), to: PortRef(node: parent.id, port: "layer"))
        document.graph.connect(from: PortRef(node: parent.id, port: "parent"), to: PortRef(node: root.id, port: "layer"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: frame)
        // Layers are a frame behind: nothing is known on the first frame.
        #expect(out(runtime, parent.id, "enabled") == .bool(false))
        #expect(out(runtime, own.id, "parent") == .text(""))
        runtime.tick(dt: frame)
        #expect(out(runtime, own.id, "parent") == .text(container.id.uuidString))
        #expect(out(runtime, parent.id, "enabled") == .bool(true))
        #expect(out(runtime, parent.id, "size") == .size(Size2(width: 200, height: 100)))
        #expect(out(runtime, parent.id, "position") == .point(Point2(x: 20, y: 40)))
        // A top-level view's parent is the empty path: the screen.
        #expect(out(runtime, parent.id, "parent") == .text(""))
        #expect(out(runtime, root.id, "size") == .size(Size2(width: 320, height: 480)))

        // A layout change reaches the reader on the next frame, then the prototype rests.
        var moved = document
        moved.screen.update(container.id) { $0.set(.size, .size(Size2(width: 120, height: 60))) }
        runtime.update(document: moved)
        runtime.tick(dt: frame)
        #expect(out(runtime, parent.id, "size") == .size(Size2(width: 200, height: 100)))
        runtime.tick(dt: frame)
        #expect(out(runtime, parent.id, "size") == .size(Size2(width: 120, height: 60)))
        runtime.advance(seconds: 0.1)
        #expect(!runtime.needsAnotherFrame)
    }
}
