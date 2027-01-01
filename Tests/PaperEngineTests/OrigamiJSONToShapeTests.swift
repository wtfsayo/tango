import CoreGraphics
import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// JSON to Shape (Origami builtin 9019): `PathBuilder::build(Unstructured)` with every point
/// multiplied by Coordinate Space, and the builder's error as text.
@Suite struct OrigamiJSONToShapeTests {
    /// Runs one JSON to Shape after a save and reopen, and returns its Shape and Error.
    private func build(_ json: Value, space: Point2 = Point2(x: 1, y: 1)) throws -> (shape: Value, error: Value) {
        let node = PatchNode(kind: "origamiJSONToShape", inputs: ["json": json, "coordinateSpace": .point(space)])
        let document = try Document.decode(from: Document(graph: Graph(nodes: [node])).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        return (try #require(runtime.outputValue(PortRef(node: node.id, port: "shape"))),
                try #require(runtime.outputValue(PortRef(node: node.id, port: "error"))))
    }

    private func path(_ steps: [Value]) -> Value { .object(["path": .array(steps)]) }
    private func step(_ type: String, _ fields: [String: Value] = [:]) -> Value {
        .object(fields.merging(["type": .text(type)]) { _, type in type })
    }
    private func pair(_ x: Double, _ y: Double) -> Value { .array([.number(x), .number(y)]) }
    private func move(_ x: Double, _ y: Double) -> Value { .object(["op": .text("move"), "position": .point(Point2(x: x, y: y))]) }
    private func line(_ x: Double, _ y: Double) -> Value { .object(["op": .text("line"), "position": .point(Point2(x: x, y: y))]) }
    private let close: Value = .object(["op": .text("close")])

    @Test func triangleIsScaledByTheCoordinateSpaceAndDraws() throws {
        let triangle = path([
            step("moveTo", ["point": pair(0, 0)]), step("lineTo", ["point": pair(1, 0)]),
            step("lineTo", ["point": pair(0.5, 1)]), step("closePath"),
        ])
        let built = try build(triangle, space: Point2(x: 200, y: 100))
        #expect(built.shape == .array([move(0, 0), line(200, 0), line(100, 100), close]))
        #expect(built.error == .text(""))
        #expect(origamiShapePath(built.shape).boundingBoxOfPath == CGRect(x: 0, y: 0, width: 200, height: 100))
        // Default (1, 1) uses the points as written; a negative side mirrors, zero squashes.
        #expect(try build(triangle).shape == .array([move(0, 0), line(1, 0), line(0.5, 1), close]))
        #expect(try build(triangle, space: Point2(x: -10, y: 0)).shape
            == .array([move(0, 0), line(-10, 0), line(-5, 0), close]))
    }

    @Test func pointsReadAsFloatVec2() throws {
        let points: [(Value, Double, Double)] = [
            // X and Y without case, the capital first; a missing axis is 0.
            (.object(["x": .number(9), "X": .text("50%"), "y": .bool(true)]), 0.5, 1),
            (.object(["Y": .number(4)]), 0, 4),
            (.array([.number(2)]), 2, 0), (.array([]), 0, 0),
            (.number(3), 3, 3), (.bool(true), 1, 1), (.text("25%"), 0.25, 0.25), (.text("word"), 1, 1),
            // JSON null (UNDEFINED) is the origin.
            (OrigamiJSON.undefined, 0, 0),
        ]
        for (point, x, y) in points {
            let built = try build(path([step("lineTo", ["point": point])]), space: Point2(x: 10, y: -2))
            #expect(built.shape == .array([line(x * 10, y * -2)]), "\(point)")
            #expect(built.error == .text(""))
        }
    }

    @Test func curveToTakesCurveFromThenCurveToAsHandles() throws {
        let built = try build(path([
            step("lineTo", ["point": pair(1, 1)]),
            step("curveTo", ["point": pair(4, 0), "curveFrom": pair(2, 3), "curveTo": .object(["x": .number(3), "y": .number(3)]),
                             "ignored": .text("extra")]),
        ]), space: Point2(x: 2, y: 10))
        // The order is never checked: a path may start with a line.
        #expect(built.shape == .array([
            line(2, 10),
            .object(["op": .text("curve"), "first": .point(Point2(x: 4, y: 30)), "second": .point(Point2(x: 6, y: 30)),
                     "position": .point(Point2(x: 8, y: 0))]),
        ]))
        #expect(built.error == .text(""))
    }

    @Test func rootErrorsEmptyTheShape() throws {
        let cases: [(Value, String)] = [
            (OrigamiJSON.undefined, "missing path key"), (.array([]), "missing path key"), (.number(1), "missing path key"),
            (.text(#"{"path":[]}"#), "missing path key"), (.object([:]), "missing path key"),
            (.object(["Path": .array([])]), "missing path key"),
            (.object(["path": .object([:])]), "missing instructions array"),
            (.object(["path": .text("moveTo")]), "missing instructions array"),
            (.object(["path": OrigamiJSON.undefined]), "missing instructions array"),
            (path([]), ""),
        ]
        for (json, error) in cases {
            let built = try build(json)
            #expect(built.shape == .array([]), "\(json)")
            #expect(built.error == .text(error), "\(json)")
        }
    }

    @Test func theFirstFailingStepDiscardsEverythingBuilt() throws {
        let start = step("moveTo", ["point": pair(1, 1)])
        let cases: [(Value, String)] = [
            (.object(["point": pair(0, 0)]), "type"),
            (.object(["Type": .text("moveTo"), "point": pair(0, 0)]), "type"),
            (step("moveTo"), "point"),
            (step("lineTo", ["Point": pair(0, 0)]), "point"),
            // The last missing key names the error, in the order point, curveFrom, curveTo.
            (step("curveTo"), "curveTo"),
            (step("curveTo", ["curveTo": pair(0, 0)]), "curveFrom"),
            (step("curveTo", ["curveFrom": pair(0, 0)]), "curveTo"),
            (step("curveTo", ["curveFrom": pair(0, 0), "curveTo": pair(0, 0)]), "point"),
            // Only closePath closes; other builder instructions and wrong case are names.
            (step("close"), "close"), (step("quadCurveTo", ["point": pair(0, 0)]), "quadCurveTo"),
            (step("arc"), "arc"), (step("MoveTo", ["point": pair(0, 0)]), "MoveTo"),
            // A type that is not text is its string cast: numbers formatted, JSON compact.
            (.object(["type": .number(2.5)]), "2.5"), (.object(["type": .array([.bool(true)])]), "[true]"),
            (.object(["type": OrigamiJSON.undefined]), ""),
            // A step that is not an object fails without naming anything.
            (.number(7), ""), (.array([]), ""), (.text("closePath"), ""),
        ]
        for (failing, error) in cases {
            let built = try build(path([start, failing, step("closePath")]))
            #expect(built.shape == .array([]), "\(failing)")
            #expect(built.error == .text(error), "\(failing)")
        }
    }
}
