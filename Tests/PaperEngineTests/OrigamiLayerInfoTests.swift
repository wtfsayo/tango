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
    }
}
