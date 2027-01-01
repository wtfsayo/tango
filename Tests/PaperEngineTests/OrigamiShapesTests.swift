import CoreGraphics
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

@Suite struct OrigamiShapesTests {
    /// The drawing's path after one frame per `(sample, position)`.
    private func drawn(_ frames: [(Bool, Point2)]) -> [Value] {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let drawing = b.add("origamiDrawing", at: .zero)
        let runtime = Runtime(document: b.document)
        var document = b.document
        for (sample, position) in frames {
            document.graph.update(drawing) { $0.inputs["sample"] = .bool(sample); $0.inputs["position"] = .point(position) }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
        }
        return runtime.outputValues(PortRef(node: drawing, port: "shape"))
    }

    private func curve(_ first: Point2, _ second: Point2, _ position: Point2) -> Value {
        .object(["op": .text("curve"), "first": .point(first), "second": .point(second), "position": .point(position)])
    }

    // Origami's Drawing offers a curve on the frame after its moveTo even when the touch
    // stays put, and appends once more as the stroke ends: a tap shows a dot while held.
    @Test func heldTapDrawsADotBeforeItIsReleased() {
        let point = Point2(x: 3, y: -4)
        let move: Value = .object(["op": .text("move"), "position": .point(point)])
        #expect(drawn([(false, .zero), (true, point)]) == [.array([move])])
        #expect(drawn([(false, .zero), (true, point), (true, point)]) == [.array([move, curve(point, point, point)])])
        #expect(drawn([(false, .zero), (true, point), (true, point), (false, .zero)]) == [.array([
            move, curve(point, point, point), curve(point, point, point),
        ])])
    }

    // Each curve ends at the point before the newest, its handles set by the two points on
    // either side and the curvature 0.1618; ending the stroke catches up to the last point.
    @Test func strokeTrailsTheTouchWithSmoothedCurves() {
        let k = 0.1618
        #expect(drawn([
            (false, .zero), (true, Point2(x: 10, y: 0)), (true, Point2(x: 20, y: 0)),
            (true, Point2(x: 40, y: 0)), (false, .zero),
        ]) == [.array([
            .object(["op": .text("move"), "position": .point(Point2(x: 10, y: 0))]),
            curve(Point2(x: 10, y: 0), Point2(x: 10, y: 0), Point2(x: 10, y: 0)),
            curve(Point2(x: 10 + 10 * k, y: 0), Point2(x: 20 - 30 * k, y: 0), Point2(x: 20, y: 0)),
            curve(Point2(x: 20 + 30 * k, y: 0), Point2(x: 40 - 20 * k, y: 0), Point2(x: 40, y: 0)),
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
        let shape = PortRef(node: drawing, port: "shape")
        runtime.tick(dt: 1 / 60)
        var document = b.document
        document.graph.update(drawing) { $0.inputs["sample"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(shape) != [.array([])])
        document.graph.update(pulse) { $0.inputs["on"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(shape) == [.array([])])
    }

    @Test func importedArcsFollowOrigamisCircle() {
        func arc(_ first: Point2, _ second: Point2, start: Double, sweep: Double) -> CGPath {
            origamiShapePath(.array([.object([
                "op": .text("arc"), "first": .point(first), "second": .point(second), "angles": .point(Point2(x: start, y: sweep)),
            ])]))
        }
        let wrapped = CGMutablePath()
        wrapped.addArc(center: CGPoint(x: 20, y: 10), radius: 20, startAngle: 30 / 180 * .pi, endAngle: 40 / 180 * .pi, clockwise: true)
        #expect(arc(.zero, Point2(x: 40, y: 20), start: 30, sweep: 350) == wrapped)
        let reversed = CGMutablePath()
        reversed.addArc(center: CGPoint(x: 15, y: 5), radius: 5, startAngle: 90 / 180 * .pi, endAngle: 45 / 180 * .pi, clockwise: false)
        #expect(arc(Point2(x: 10, y: 0), Point2(x: 20, y: 10), start: 90, sweep: -45) == reversed)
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
