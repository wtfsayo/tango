import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

@Suite struct OrigamiShapesTests {
    @Test func drawingRecordsSeparateStrokesAndCountsCommands() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let drawing = b.add("origamiDrawing", at: .zero, inputs: ["sample": .bool(true), "position": .point(Point2(x: 1, y: 2))])
        let count = b.add("origamiArrayCount", at: .zero)
        b.connect(drawing, "shape", to: count, "array")
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 1 / 60)
        var document = b.document
        document.graph.update(drawing) { $0.inputs["position"] = .point(Point2(x: 4, y: 6)) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        document.graph.update(drawing) { $0.inputs["sample"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        document.graph.update(drawing) { $0.inputs["sample"] = .bool(true); $0.inputs["position"] = .point(Point2(x: 8, y: 9)) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(PortRef(node: count, port: "count")) == [.number(3)])
        #expect(runtime.outputValues(PortRef(node: drawing, port: "shape")) == [.array([
            .object(["op": .text("move"), "position": .point(Point2(x: 1, y: 2))]),
            .object(["op": .text("line"), "position": .point(Point2(x: 4, y: 6))]),
            .object(["op": .text("move"), "position": .point(Point2(x: 8, y: 9))]),
        ])])
    }

    @Test func resetClearsDrawing() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let drawing = b.add("origamiDrawing", at: .zero, inputs: ["sample": .bool(true)])
        let pulse = b.add("shapeTestPulse", at: .zero)
        b.connect(pulse, "pulse", to: drawing, "reset")
        let source = PatchDefinition(kind: "shapeTestPulse", name: "Test Pulse", category: .input,
                                     summary: "Emits a pulse while on.",
                                     inputs: [PortSpec("on", "On", .bool)], outputs: [PortSpec("pulse", "Pulse", .pulse)]) { ctx in
            ctx.outputs[0] = .pulse(ctx.bool(0))
        }
        let runtime = Runtime(document: b.document, registry: PatchRegistry(StandardPatches.all + [source]))
        runtime.tick(dt: 1 / 60)
        var document = b.document
        document.graph.update(drawing) { $0.inputs["sample"] = .bool(false) }
        document.graph.update(pulse) { $0.inputs["on"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(PortRef(node: drawing, port: "shape")) == [.array([])])
    }

    @Test func unionPreservesBothShapes() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let ellipse = b.add("origamiEllipse", at: .zero)
        let triangle = b.add("origamiTriangle", at: .zero)
        let union = b.add("origamiShapeUnion", at: .zero)
        b.connect(ellipse, "shape", to: union, "a")
        b.connect(triangle, "shape", to: union, "b")
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 1 / 60)
        let shapes = runtime.outputValues(PortRef(node: union, port: "shape"))
        #expect(shapes == [.array([
            .object(["op": .text("ellipse"), "position": .point(.zero), "size": .point(Point2(x: 20, y: 20))]),
            .object(["op": .text("triangle"), "first": .point(.zero), "second": .point(Point2(x: 0, y: -100)), "third": .point(Point2(x: 100, y: 0))]),
        ])])
    }
}
