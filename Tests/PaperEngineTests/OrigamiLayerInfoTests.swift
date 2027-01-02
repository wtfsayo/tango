import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// An imported Origami Layer Info reports Scale as X, Y, Z from the previous layout, and
/// Origami's default (1, -10000, -10000: Y and Z follow X) when there is nothing drawn to read.
@Suite struct OrigamiLayerInfoTests {
    typealias Builder = SampleDocuments.Builder

    let fallback: Value = .array([.number(1), .number(-10000), .number(-10000)])

    func scale(_ s: Double) -> Value { .array([.number(s), .number(s), .number(s)]) }

    func box(_ name: String, _ extra: [LayerProperty: Value] = [:]) -> Layer {
        var properties: [LayerProperty: Value] = [.size: .size(Size2(width: 100, height: 30))]
        properties.merge(extra) { _, new in new }
        return Layer(name: name, kind: .view, properties: properties)
    }

    func info(_ b: inout Builder, reading layer: LayerID) -> NodeID {
        let info = b.add("origamiLayerInfo", at: .zero)
        b.document.graph.update(info) { $0.layerID = layer }
        return info
    }

    @Test func scaleIsTheDefaultOnTheFirstFrameThenTheDrawnScale() {
        let card = box("Card", [.scale: .number(1.25)])
        var b = Builder(screen: Layer(kind: .screen, children: [card]))
        let info = info(&b, reading: card.id)
        let runtime = Runtime(document: b.document)
        let port = PortRef(node: info, port: "scale")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(port) == [fallback])
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: info, port: "enabled")) == .bool(true))
        #expect(runtime.outputValues(port) == [scale(1.25)])
        runtime.advance(seconds: 0.1)
        #expect(!runtime.needsAnotherFrame)
    }

    /// Y reports Scale Y once it is set, and follows X again when an imported auto Y arrives.
    @Test func scaleReportsEachDrawnAxis() {
        var card = box("Card", [.scale: .number(2), .scaleY: .number(0.5)])
        card.origamiTransform = true
        var b = Builder(screen: Layer(kind: .screen, children: [card]))
        let info = info(&b, reading: card.id)
        let runtime = Runtime(document: b.document)
        let port = PortRef(node: info, port: "scale")
        runtime.tick(dt: 1 / 60)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(port) == [.array([.number(2), .number(0.5), .number(2)])])
        let source = b.add("value", at: .zero, type: .number, inputs: ["value": .number(-10000)])
        let scaleY = b.property(.scaleY, of: card.id, at: .zero)
        b.connect(source, "value", to: scaleY, "value")
        let cabled = Runtime(document: b.document)
        cabled.tick(dt: 1 / 60)
        cabled.tick(dt: 1 / 60)
        #expect(cabled.outputValues(port) == [scale(2)])
    }

    @Test func parentSkipsOnlyInternalWrappersAndStopsAtTheNearestView() throws {
        let card = box("Card")
        var container = box("Sublayer Placeholder")
        container.children = [card]
        var group = box("Mask")
        group.maskGroup = true
        group.children = [box("Stencil"), container]
        var content = box("Content")
        content.screenContent = true
        content.children = [group]
        var page = box("Page")
        page.children = [content]
        var b = Builder(screen: Layer(kind: .screen, children: [page]))
        let pageInfo = info(&b, reading: page.id)
        let containerInfo = info(&b, reading: container.id)
        let cardInfo = info(&b, reading: card.id)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: b.document.encoded()))
        func parent(_ info: NodeID) -> Value? {
            runtime.outputValue(PortRef(node: info, port: "parent"))
        }
        runtime.tick(dt: 1 / 60)
        #expect(parent(containerInfo) == .text(""))
        runtime.tick(dt: 1 / 60)
        #expect(parent(pageInfo) == .text(""))
        #expect(parent(containerInfo) == .text(page.id.uuidString))
        #expect(parent(cardInfo) == .text(container.id.uuidString))
    }

    @Test func unboundAndMissingTargetsDoNotReadTheScreen() {
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 320, height: 480))])
        var b = Builder(screen: screen)
        let unbound = b.add("origamiLayerInfo", at: .zero)
        let missing = info(&b, reading: UUID())
        let explicit = info(&b, reading: screen.id)
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 1 / 60)
        runtime.tick(dt: 1 / 60)
        for node in [unbound, missing] {
            #expect(runtime.outputValue(.init(node: node, port: "enabled")) == .bool(false))
            #expect(runtime.outputValue(.init(node: node, port: "position")) == .point(.zero))
            #expect(runtime.outputValue(.init(node: node, port: "size")) == .size(.zero))
            #expect(runtime.outputValue(.init(node: node, port: "scale")) == fallback)
            #expect(runtime.outputValue(.init(node: node, port: "anchor")) == .point(.zero))
            #expect(runtime.outputValue(.init(node: node, port: "parent")) == .text(""))
        }
        #expect(runtime.outputValue(.init(node: explicit, port: "enabled")) == .bool(true))
        #expect(runtime.outputValue(.init(node: explicit, port: "size")) == screen.value(.size))
        #expect(runtime.outputValue(.init(node: explicit, port: "parent")) == .text(""))
    }
    @Test func aViewThatIsNotThereReportsTheDefaultScale() {
        let card = box("Card", [.scale: .number(2), .visible: .bool(false)])
        var b = Builder(screen: Layer(kind: .screen, children: [card]))
        let info = info(&b, reading: card.id)
        let runtime = Runtime(document: b.document)
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValues(PortRef(node: info, port: "enabled")) == [.bool(false)])
        #expect(runtime.outputValues(PortRef(node: info, port: "scale")) == [fallback])
    }

    @Test func anAnimatedScaleIsReportedAFrameBehind() {
        let card = box("Card")
        var b = Builder(screen: Layer(kind: .screen, children: [card]))
        let view = b.view(card.id)
        let spring = b.add("spring", at: .zero, inputs: ["target": .number(1)])
        b.connect(spring, "value", to: view, LayerProperty.scale.rawValue)
        let info = info(&b, reading: card.id)
        let runtime = Runtime(document: b.document)
        runtime.advance(seconds: 2)
        #expect(!runtime.needsAnotherFrame)

        var grown = b.document
        grown.graph.update(spring) { $0.inputs["target"] = .number(2) }
        runtime.update(document: grown)
        var drawn: [Double] = []
        var reported: [Value] = []
        for _ in 0..<6 {
            runtime.tick(dt: 1 / 60)
            drawn.append(runtime.resolved.find(card.id)?.scale ?? 0)
            reported.append(runtime.outputValue(PortRef(node: info, port: "scale")) ?? .array([]))
        }
        #expect(drawn.last! > 1 && drawn.last! < 2)
        #expect(Array(reported.dropFirst()) == drawn.dropLast().map(scale))
        runtime.advance(seconds: 5)
        #expect(runtime.outputValue(PortRef(node: info, port: "scale")) == scale(runtime.resolved.find(card.id)?.scale ?? 0))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func aRepeatedViewGivesOneScalePerCopyAndTheDefaultForAHiddenCopy() {
        var stack = Layer.new(.stack, name: "Column")
        stack.set(.size, .size(Size2(width: 100, height: 400)))
        let row = box("Row")
        stack.children = [row]
        var b = Builder(screen: Layer(kind: .screen, children: [stack]))
        let view = b.view(row.id)
        let loop = b.add("loop", at: .zero, inputs: ["count": .number(3)])
        // Copy k is drawn at scale 1 + k / 2, and copy 1 is hidden.
        let half = b.add("multiply", at: .zero, inputs: ["b": .number(0.5)])
        let grown = b.add("add", at: .zero, inputs: ["a": .number(1)])
        b.connect(loop, "index", to: half, "a")
        b.connect(half, "result", to: grown, "b")
        b.connect(grown, "result", to: view, LayerProperty.scale.rawValue)
        let shown = b.add("notEqual", at: .zero, inputs: ["b": .number(1)])
        b.connect(loop, "index", to: shown, "a")
        b.connect(shown, "result", to: view, LayerProperty.visible.rawValue)
        let info = info(&b, reading: row.id)
        let runtime = Runtime(document: b.document)
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValues(PortRef(node: info, port: "enabled")) == [.bool(true), .bool(false), .bool(true)])
        #expect(runtime.outputValues(PortRef(node: info, port: "scale")) == [scale(1), fallback, scale(2)])
        let parent = Value.text(stack.id.uuidString)
        #expect(runtime.outputValues(PortRef(node: info, port: "parent")) == [parent, .text(""), parent])
    }
}
