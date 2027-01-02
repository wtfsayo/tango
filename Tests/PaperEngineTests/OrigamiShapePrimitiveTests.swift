import CoreGraphics
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// Rounded Rectangle (builtin 6000) and Circle (6002) as Origami's ShapeRoundRect and
/// ShapeCircle build them with PathBuilder (Engine/builtins/shape_patches.cpp,
/// foundation/path_builder.cpp).
@Suite struct OrigamiShapePrimitiveTests {
    private let c = 0.552284749

    private func move(_ x: Double, _ y: Double) -> Value { .object(["op": .text("move"), "position": .point(Point2(x: x, y: y))]) }
    private func line(_ x: Double, _ y: Double) -> Value { .object(["op": .text("line"), "position": .point(Point2(x: x, y: y))]) }
    private func curve(_ first: (Double, Double), _ second: (Double, Double), _ end: (Double, Double)) -> Value {
        .object(["op": .text("curve"), "first": .point(Point2(x: first.0, y: first.1)),
                 "second": .point(Point2(x: second.0, y: second.1)), "position": .point(Point2(x: end.0, y: end.1))])
    }
    private let close: Value = .object(["op": .text("close")])

    private func position(_ command: Value?) -> Point2? {
        guard case let .object(fields)? = command else { return nil }
        return fields["position"]?.pointValue
    }

    /// Core Graphics finds a curve's extremes numerically, so its bounds are compared loosely.
    private func bounds(_ path: Value, equal rect: CGRect) -> Bool {
        let box = origamiShapePath(path).boundingBoxOfPath
        return [box.minX - rect.minX, box.minY - rect.minY, box.maxX - rect.maxX, box.maxY - rect.maxY].allSatisfy { abs($0) < 1e-9 }
    }

    /// Each row of the patch's shape after one frame.
    private func shapes(_ kind: String, _ inputs: [String: Value] = [:]) -> [Value] {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let node = b.add(kind, at: .zero, inputs: inputs)
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 1 / 60)
        return runtime.outputValues(PortRef(node: node, port: "shape"))
    }

    // The prototype's defaults: Position (0, 0), Size (100, 100), Radius 10. The path starts
    // after the top-left corner and goes clockwise on screen, each corner one arcTo.
    @Test func roundRectFollowsPathBuilderFromItsTopLeft() {
        #expect(shapes("origamiRoundRect") == [.array([
            move(10, 0), line(90, 0),
            curve((90 + c * 10, 0), (100, (1 - c) * 10), (100, 10)),
            line(100, 90),
            curve((100, 90 + c * 10), (100 - (1 - c) * 10, 100), (90, 100)),
            line(10, 100),
            curve((10 - c * 10, 100), (0, 100 - (1 - c) * 10), (0, 90)),
            line(0, 10),
            curve((0, 10 - c * 10), ((1 - c) * 10, 0), (10, 0)),
            close,
        ])])
    }

    // std::min(std::min(w / 2, h / 2), radius): a radius past half the shorter side makes
    // pill ends, and a negative one is kept, turning the corners inside out.
    @Test func roundRectRadiusIsLimitedOnlyByHalfTheShorterSide() throws {
        func corners(size: Point2, radius: Double) throws -> (Point2, Point2, Value) {
            let path = try #require(shapes("origamiRoundRect", [
                "position": .point(Point2(x: 5, y: 7)), "size": .point(size), "radius": .number(radius),
            ]).first)
            let commands = path.arrayValue
            #expect(commands.count == 10)
            let first = try #require(position(commands.first))
            let second = try #require(position(commands.dropFirst().first))
            return (first, second, path)
        }
        let pill = try corners(size: Point2(x: 60, y: 20), radius: 30)
        #expect(pill.0 == Point2(x: 15, y: 7) && pill.1 == Point2(x: 55, y: 7))
        #expect(bounds(pill.2, equal: CGRect(x: 5, y: 7, width: 60, height: 20)))
        let square = try corners(size: Point2(x: 40, y: 30), radius: 0)
        #expect(square.0 == Point2(x: 5, y: 7) && square.1 == Point2(x: 45, y: 7))
        #expect(bounds(square.2, equal: CGRect(x: 5, y: 7, width: 40, height: 30)))
        let inverted = try corners(size: Point2(x: 40, y: 30), radius: -4)
        #expect(inverted.0 == Point2(x: 1, y: 7) && inverted.1 == Point2(x: 49, y: 7))
    }

    // PathBuilder::circle is ellipse(center, {r, r}): it starts at the right, reaches the
    // bottom first, and closes after four quarters.
    @Test func circleStartsOnItsRightAroundPosition() {
        let shape = shapes("origamiCircle", ["position": .point(Point2(x: 5, y: -3)), "radius": .number(8)])
        #expect(shape == [.array([
            move(13, -3),
            curve((13, -3 + c * 8), (13 - (1 - c) * 8, 5), (5, 5)),
            curve((5 - c * 8, 5), (-3, 5 - (1 - c) * 8), (-3, -3)),
            curve((-3, -3 - c * 8), (-3 + (1 - c) * 8, -11), (5, -11)),
            curve((5 + c * 8, -11), (13, -11 + (1 - c) * 8), (13, -3)),
            close,
        ])])
        #expect(shape.first.map { bounds($0, equal: CGRect(x: -3, y: -11, width: 16, height: 16)) } == true)
        // The prototype's defaults: Position (0, 0), Radius 10.
        #expect(shapes("origamiCircle").first?.arrayValue.first == move(10, 0))
    }

    // ShapeEllipse is PathBuilder.ellipse(center, size * 0.5): Circle's four quarters with
    // their own axes. A negative width mirrors it: it starts on the left and still reaches
    // the bottom first, so it turns the other way on screen.
    @Test func ovalFollowsPathBuilderWithHalfItsSize() throws {
        let shape = shapes("origamiEllipse", ["position": .point(Point2(x: 5, y: -3)), "size": .point(Point2(x: 16, y: 10))])
        #expect(shape == [.array([
            move(13, -3),
            curve((13, -3 + c * 5), (13 - (1 - c) * 8, 2), (5, 2)),
            curve((5 - c * 8, 2), (-3, 2 - (1 - c) * 5), (-3, -3)),
            curve((-3, -3 - c * 5), (-3 + (1 - c) * 8, -8), (5, -8)),
            curve((5 + c * 8, -8), (13, -8 + (1 - c) * 5), (13, -3)),
            close,
        ])])
        #expect(shape.first.map { bounds($0, equal: CGRect(x: -3, y: -8, width: 16, height: 10)) } == true)

        let mirrored = try #require(shapes("origamiEllipse", [
            "position": .point(Point2(x: 5, y: -3)), "size": .point(Point2(x: -16, y: 10)),
        ]).first).arrayValue
        #expect(mirrored.count == 6)
        #expect(mirrored.prefix(3).map { position($0) } == [Point2(x: -3, y: -3), Point2(x: 5, y: 2), Point2(x: 13, y: -3)])
        #expect(bounds(.array(mirrored), equal: CGRect(x: -3, y: -8, width: 16, height: 10)))
        // The prototype's defaults: Position (0, 0), Size (20, 20).
        #expect(shapes("origamiEllipse").first?.arrayValue.first == move(10, 0))
    }

    // ShapeTriangle: moveTo First Point, lineTo Second and Third, then a close.
    @Test func triangleJoinsItsPointsInOrderAndCloses() {
        #expect(shapes("origamiTriangle", ["first": .point(Point2(x: 1, y: 2))]) == [.array([
            move(1, 2), line(0, -100), line(100, 0), close,
        ])])
    }

    // Every input is read per loop index; a shorter loop repeats, as valueAtLoopIndex does.
    @Test func shapesMakeOnePathPerLoopIndex() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let loop = b.add("loop", at: .zero, inputs: ["count": .number(3)])
        let circle = b.add("origamiCircle", at: .zero, inputs: ["position": .point(Point2(x: 1, y: 2))])
        let rect = b.add("origamiRoundRect", at: .zero, inputs: ["radius": .number(50)])
        b.connect(loop, "index", to: circle, "radius")
        b.connect(loop, "index", to: rect, "radius")
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 1 / 60)
        let circles = runtime.outputValues(PortRef(node: circle, port: "shape"))
        #expect(circles.map { $0.arrayValue.first } == [move(1, 2), move(2, 2), move(3, 2)])
        let rects = runtime.outputValues(PortRef(node: rect, port: "shape"))
        #expect(rects.map { $0.arrayValue.first } == [move(0, 0), move(1, 0), move(2, 0)])
    }

    // Union appends the Circle's contour after the Rounded Rectangle's, each with its own move.
    @Test func unionKeepsEachContourInOrder() throws {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let rect = b.add("origamiRoundRect", at: .zero, inputs: ["size": .point(Point2(x: 30, y: 30)), "radius": .number(0)])
        let circle = b.add("origamiCircle", at: .zero, inputs: ["position": .point(Point2(x: 60, y: 15)), "radius": .number(15)])
        let union = b.add("origamiShapeUnion", at: .zero)
        b.connect(rect, "shape", to: union, "a")
        b.connect(circle, "shape", to: union, "b")
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 1 / 60)
        let combined = try #require(runtime.outputValue(PortRef(node: union, port: "shape")))
        #expect(combined.arrayValue.count == 16)
        #expect(position(combined.arrayValue.first) == Point2(x: 0, y: 0))
        #expect(position(combined.arrayValue.dropFirst(10).first) == Point2(x: 75, y: 15))
        #expect(bounds(combined, equal: CGRect(x: 0, y: 0, width: 75, height: 30)))
    }
}
