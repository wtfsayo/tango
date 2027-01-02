import CoreGraphics
import Foundation
import Testing
@testable import PaperModel
@testable import PaperEngine
@testable import PaperEditor

/// A Shape layer's stored Bezier: a ValueF whose pathVal is a PathF of PathElementF
/// (foundation/schemas/path.fbs), each with one of path_instruction.fbs's six instructions.
@MainActor
@Suite struct OrigamiShapePathImportTests {
    private typealias Element = OrigamiFixture.PathElement

    private func point(_ x: Double, _ y: Double) -> Value { .point(Point2(x: x, y: y)) }

    private func outline(_ document: PaperModel.Document) throws -> Layer {
        try #require(document.screen.children.first { $0.name == "Outline" })
    }

    // MoveTo, LineTo, CurveTo, QuadCurveTo, Close and Arc with 1, 1, 3, 2, 0 and 3 points.
    private let everyInstruction: [Element] = [
        Element(0, [Point2(x: 10, y: 20)]),
        Element(1, [Point2(x: 40, y: 20)]),
        Element(2, [Point2(x: 50, y: 20), Point2(x: 50, y: 60), Point2(x: 40, y: 60)]),
        Element(3, [Point2(x: 0, y: 60), Point2(x: 10, y: 60)]),
        Element(4, nil),
        Element(5, [Point2(x: 0, y: 0), Point2(x: 20, y: 20), Point2(x: 0, y: 90)]),
    ]

    @Test func everyInstructionSurvivesReopeningAndDrawsItsGeometry() throws {
        let result = try OrigamiImport.load(OrigamiFixture.storedShapePath(everyInstruction))
        #expect(!result.warnings.contains { $0.contains("unsupported path") }, "\(result.warnings)")
        let expected: Value = .array([
            .object(["op": .text("move"), "position": point(10, 20)]),
            .object(["op": .text("line"), "position": point(40, 20)]),
            .object(["op": .text("curve"), "first": point(50, 20), "second": point(50, 60), "position": point(40, 60)]),
            .object(["op": .text("quad"), "first": point(0, 60), "position": point(10, 60)]),
            .object(["op": .text("close")]),
            .object(["op": .text("arc"), "first": point(0, 0), "second": point(20, 20), "angles": point(0, 90)]),
        ])
        #expect(try outline(result.package.document).value(.shapePath) == expected)

        let reopened = try PaperModel.Document.decode(from: result.package.document.encoded())
        let layer = try outline(reopened)
        #expect(layer.value(.shapePath) == expected)
        #expect(layer.value(.fitShape) == .bool(true))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let live = try #require(runtime.resolved.find(layer.id)?.value(.shapePath))
        #expect(live == expected)

        // The Arc's box (0, 0)–(20, 20) is a radius-10 circle around (10, 10), swept 0° to 90°,
        // joined by a line from where the close left the pen.
        let drawn = CGMutablePath()
        drawn.move(to: CGPoint(x: 10, y: 20))
        drawn.addLine(to: CGPoint(x: 40, y: 20))
        drawn.addCurve(to: CGPoint(x: 40, y: 60), control1: CGPoint(x: 50, y: 20), control2: CGPoint(x: 50, y: 60))
        drawn.addQuadCurve(to: CGPoint(x: 10, y: 60), control: CGPoint(x: 0, y: 60))
        drawn.closeSubpath()
        drawn.addArc(center: CGPoint(x: 10, y: 10), radius: 10, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        #expect(origamiShapePath(live) == drawn)
    }

    @Test func editedPathSurvivesSavingAndReopening() throws {
        let result = try OrigamiImport.load(OrigamiFixture.storedShapePath(everyInstruction))
        let store = DocumentStore(package: result.package)
        let id = try outline(store.document).id
        let edited: Value = .array([
            .object(["op": .text("move"), "position": point(0, 0)]),
            .object(["op": .text("quad"), "first": point(30, 0), "position": point(30, 30)]),
            .object(["op": .text("close")]),
        ])
        store.setProperty(.shapePath, of: id, to: edited)
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(try outline(reopened).value(.shapePath) == edited)
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let live = try #require(runtime.resolved.find(id)?.value(.shapePath))
        #expect(live == edited)
        #expect(origamiShapePath(live).boundingBoxOfPath.maxX == 30)
    }

    // A path with no elements is Origami's empty path: nothing to draw, nothing to report.
    @Test func emptyPathImportsWithoutAWarning() throws {
        let result = try OrigamiImport.load(OrigamiFixture.storedShapePath([]))
        #expect(!result.warnings.contains { $0.contains("unsupported path") }, "\(result.warnings)")
        #expect(try outline(result.package.document).value(.shapePath) == .array([]))
    }

    // An instruction past Arc is not in path_instruction.fbs: the layer imports with no
    // path and says so.
    @Test func unknownInstructionLeavesAnEmptyPathAndAWarning() throws {
        let result = try OrigamiImport.load(OrigamiFixture.storedShapePath([
            Element(0, [Point2(x: 1, y: 2)]), Element(6, [Point2(x: 3, y: 4)]),
        ]))
        #expect(result.warnings.contains("Shape on “Outline” contains an unsupported path value or instruction."))
        #expect(try outline(result.package.document).value(.shapePath) == .array([]))
    }

    // Each instruction must carry exactly its points, and every coordinate must be finite.
    @Test func malformedElementsRejectTheGraph() {
        let malformed: [[Element]] = [
            [Element(2, [Point2(x: 1, y: 1), Point2(x: 2, y: 2)])],
            [Element(0, nil)],
            [Element(4, [Point2(x: 0, y: 0)])],
            [Element(5, [Point2(x: 0, y: 0), Point2(x: 20, y: 20)])],
            [Element(1, [Point2(x: .nan, y: 0)])],
            [Element(3, [Point2(x: 0, y: 0), Point2(x: .infinity, y: 0)])],
        ]
        for elements in malformed {
            #expect(throws: OrigamiImport.Error.invalidGraph) { try OrigamiImport.load(OrigamiFixture.storedShapePath(elements)) }
        }
    }
}

extension OrigamiFixture {
    struct PathElement {
        let instruction: UInt64
        let points: [Point2]?
        init(_ instruction: UInt64, _ points: [Point2]?) {
            self.instruction = instruction
            self.points = points
        }
    }

    /// A sized Shape layer (7001) “Outline” whose Shape input stores `elements` as its path.
    static func storedShapePath(_ elements: [PathElement]) -> Data {
        var b = Builder()
        let root = b.file()
        let graph = b.table(11, [3, 9])
        b.link(b.slot(root, 4), graph)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(graph, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let child = b.table(3, [0])
        b.link(children + 4, child)
        b.number(b.slot(child, 0), 42, 8)
        let patches = b.vector(1)
        b.link(b.slot(graph, 9), patches)
        let patch = b.table(11, [0, 1, 2, 4, 5])
        b.link(patches + 4, patch)
        b.number(b.slot(patch, 0), 42, 8)
        b.number(b.slot(patch, 1), 7001, 2)
        let prototype = b.string("builtin.layer.shape")
        b.link(b.slot(patch, 2), prototype)
        let name = b.string("Outline")
        b.link(b.slot(patch, 4), name)
        let inputs = b.vector(2)
        b.link(b.slot(patch, 5), inputs)

        let shape = b.table(5, [0, 2, 3, 4])
        b.link(inputs + 4, shape)
        b.number(b.slot(shape, 0), 401, 8)
        let label = b.string("Shape")
        b.link(b.slot(shape, 2), label)
        let info = typeInfo(&b, type: 10)
        b.link(b.slot(shape, 3), info)
        // ValueF: type PATH (10), pathVal in slot 9.
        let value = b.table(10, [0, 9])
        b.link(b.slot(shape, 4), value)
        b.number(b.slot(value, 0), 10, 1)
        let path = b.table(2, [0])
        b.link(b.slot(value, 9), path)
        let list = b.vector(elements.count)
        b.link(b.slot(path, 0), list)
        for (index, element) in elements.enumerated() {
            let table = b.table(2, element.points == nil ? [0] : [0, 1])
            b.link(list + 4 + index * 4, table)
            b.number(b.slot(table, 0), element.instruction, 1)
            guard let points = element.points else { continue }
            // A vector of FloatVec2F structs: a count, then each point's two doubles inline.
            let start = b.data.count
            b.data.append(Data(count: 4 + points.count * 16))
            b.number(start, UInt64(points.count), 4)
            for (offset, point) in points.enumerated() {
                b.number(start + 4 + offset * 16, point.x.bitPattern, 8)
                b.number(start + 12 + offset * 16, point.y.bitPattern, 8)
            }
            b.link(b.slot(table, 1), start)
        }

        let size = sizePort(&b, id: 402, name: "Size", widthMode: 0, width: 100, heightMode: 0, height: 100)
        b.link(inputs + 8, size)
        return b.data
    }
}
