import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

/// Rounded Rectangle (builtin 6000) and Circle (6002) imported as editable patches.
@MainActor
@Suite struct OrigamiShapePrimitiveImportTests {
    private func position(_ command: Value?) -> Point2? {
        guard case let .object(fields)? = command else { return nil }
        return fields["position"]?.pointValue
    }

    private func node(_ kind: String, in document: PaperModel.Document) throws -> PatchNode {
        try #require(document.graph.nodes.first { $0.kind == kind })
    }

    @Test func roundRectAndCircleImportWithTheirValuesAndCables() throws {
        let result = try OrigamiImport.load(OrigamiFixture.shapePrimitives())
        #expect(!result.warnings.contains { $0.contains("omitted") }, "\(result.warnings)")
        let document = result.package.document
        // Stored Radius, Position, Size: the ports still land by their tags.
        let rect = try node("origamiRoundRect", in: document)
        #expect(rect.inputs["position"] == .point(Point2(x: 4, y: 6)))
        #expect(rect.inputs["radius"] == .number(8))
        let circle = try node("origamiCircle", in: document)
        #expect(circle.inputs["position"] == .point(Point2(x: 10, y: 10)))
        let badge = try #require(document.screen.children.first { $0.name == "Badge" })
        #expect(badge.value(.lineCap) == .number(0))
        #expect(badge.value(.lineJoin) == .number(0))

        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        // Size (60, 40) comes through the Value patch's cable; the radius stays 8.
        let shape = try #require(runtime.outputValue(PortRef(node: rect.id, port: "shape")))
        #expect(shape.arrayValue.count == 10)
        #expect(position(shape.arrayValue.first) == Point2(x: 12, y: 6))
        #expect(position(shape.arrayValue.dropFirst().first) == Point2(x: 56, y: 6))
        #expect(runtime.resolved.find(badge.id)?.value(.shapePath) == shape)
        // The Loop's indexes 0, 1, 2 are the Circle's radii: one path each.
        let circles = runtime.outputValues(PortRef(node: circle.id, port: "shape"))
        #expect(circles.map { position($0.arrayValue.first) } == [Point2(x: 10, y: 10), Point2(x: 11, y: 10), Point2(x: 12, y: 10)])
    }

    @Test func outlineCablesAndLiteralsStayEditableAfterReopening() throws {
        let result = try OrigamiImport.load(OrigamiFixture.outlineControls())
        #expect(!result.warnings.contains { $0.contains("omitted") || $0.contains("was not imported") }, "\(result.warnings)")
        let reopened = try PaperModel.Document.decode(from: result.package.document.encoded())
        let store = DocumentStore(package: DocumentPackage(document: reopened))
        let path = try #require(reopened.screen.children.first { $0.name == "Path" })
        let card = try #require(reopened.screen.children.first { $0.name == "Card" })
        let cap = try #require(reopened.graph.nodes.first { $0.name == "Ends" })
        let smoothing = try #require(reopened.graph.nodes.first { $0.name == "Corners" })
        let join = try #require(reopened.graph.nodes.first { $0.name == "Joints" })
        #expect(path.value(.lineCap) == .number(0))
        #expect(path.value(.lineJoin) == .number(2))
        #expect(card.value(.smoothing).boolValue)
        let before = Runtime(document: reopened)
        before.tick(dt: 0)
        #expect(before.resolved.find(path.id)?.value(.lineCap) == .number(1))
        #expect(before.resolved.find(path.id)?.value(.lineJoin) == .number(0))
        #expect(before.resolved.find(card.id)?.continuousCorners == true)

        store.setLiteral(.number(2), node: cap.id, port: "value")
        store.setLiteral(.number(1), node: join.id, port: "value")
        store.setLiteral(.bool(false), node: smoothing.id, port: "value")
        let after = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        after.tick(dt: 0)
        #expect(after.resolved.find(path.id)?.value(.lineCap) == .number(2))
        #expect(after.resolved.find(path.id)?.value(.lineJoin) == .number(1))
        #expect(after.resolved.find(card.id)?.continuousCorners == false)
    }

    @Test func editedShapeInputsSurviveSavingAndReopening() throws {
        let result = try OrigamiImport.load(OrigamiFixture.shapePrimitives())
        let store = DocumentStore(package: result.package)
        let rect = try node("origamiRoundRect", in: store.document)
        let circle = try node("origamiCircle", in: store.document)
        let size = try #require(store.document.graph.nodes.first { $0.name == "Card Size" })
        store.setLiteral(.point(Point2(x: 80, y: 30)), node: size.id, port: "value")
        store.setLiteral(.number(30), node: rect.id, port: "radius")
        store.setLiteral(.point(Point2(x: -5, y: 2)), node: circle.id, port: "position")

        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.graph.connections == store.document.graph.connections)
        #expect(reopened.graph.node(rect.id)?.inputs["radius"] == .number(30))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 1 / 60)
        // A radius of 30 on a 30-point-tall rectangle is held to 15.
        let shape = try #require(runtime.outputValue(PortRef(node: rect.id, port: "shape")))
        #expect(position(shape.arrayValue.first) == Point2(x: 19, y: 6))
        #expect(position(shape.arrayValue.dropFirst().first) == Point2(x: 69, y: 6))
        let circles = runtime.outputValues(PortRef(node: circle.id, port: "shape"))
        #expect(circles.map { position($0.arrayValue.first) } == [Point2(x: -5, y: 2), Point2(x: -4, y: 2), Point2(x: -3, y: 2)])
    }
}

extension OrigamiFixture {
    private typealias Part = (inout Builder) -> Int

    /// A Value (4001) “Card Size” of (60, 40) cabled into a Rounded Rectangle's Size, its
    /// ports stored Radius, Position, Size; the Rounded Rectangle cabled into a sized Shape
    /// layer “Badge”; and a Loop (10000) of 3 whose Index is a Circle's Radius.
    static func shapePrimitives() -> Data {
        var b = Builder()
        let root = b.file()
        let graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(graph, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let child = b.table(3, [0])
        b.link(children + 4, child)
        b.number(b.slot(child, 0), 42, 8)
        let patches = b.vector(5)
        b.link(b.slot(graph, 9), patches)

        shapePatch(&b, patches, 0, id: 1, builtin: 6000, prototype: "builtin.shape.roundRect", name: "Rounded Rectangle", inputs: [
            shapePort(13, "Radius", tag: 3, type: 0, value: { numberValue(&$0, 8) }),
            shapePort(11, "Position", tag: 1, type: 1, value: pointValue(4, 6)),
            shapePort(12, "Size", tag: 2, type: 1, value: pointValue(100, 100)),
        ], outputs: [shapePort(14, "Shape", tag: 100, type: 10)])
        shapePatch(&b, patches, 1, id: 2, builtin: 4001, prototype: "builtin.value", name: "Card Size", inputs: [
            shapePort(21, "Value", tag: 0, type: 1, value: pointValue(60, 40)),
        ], outputs: [shapePort(22, "Value", tag: 0, type: 1)])
        shapePatch(&b, patches, 2, id: 3, builtin: 6002, prototype: "builtin.shape.circle", name: "Circle", inputs: [
            shapePort(31, "Position", tag: 1, type: 1, value: pointValue(10, 10)),
            shapePort(32, "Radius", tag: 2, type: 0, value: { numberValue(&$0, 10) }),
        ], outputs: [shapePort(33, "Shape", tag: 100, type: 10)])
        shapePatch(&b, patches, 3, id: 4, builtin: 10000, prototype: "builtin.loop", name: "Loop", inputs: [
            shapePort(41, "Count", tag: 0, type: 6, value: { numberValue(&$0, 3) }),
        ], outputs: [shapePort(42, "Index", tag: 0, type: 6)])
        shapePatch(&b, patches, 4, id: 42, builtin: 7001, prototype: "builtin.layer.shape", name: "Badge", inputs: [
            shapePort(401, "Shape", tag: 0, type: 10),
            { sizePort(&$0, id: 402, name: "Size", widthMode: 0, width: 100, heightMode: 0, height: 100) },
        ], outputs: [])

        let cables = b.vector(3)
        b.link(b.slot(graph, 10), cables)
        cable(&b, vector: cables, index: 0, from: (2, 22), to: (1, 12))
        cable(&b, vector: cables, index: 1, from: (1, 14), to: (42, 401))
        cable(&b, vector: cables, index: 2, from: (4, 42), to: (3, 32))
        return b.data
    }

    static func outlineControls() -> Data {
        var b = Builder()
        let root = b.file()
        let graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(graph, 3), hierarchy)
        let children = b.vector(2)
        b.link(b.slot(hierarchy, 1), children)
        for index in 0..<2 {
            let child = b.table(3, [0])
            b.link(children + 4 + index * 4, child)
            b.number(b.slot(child, 0), UInt64(index + 1), 8)
        }
        let patches = b.vector(5)
        b.link(b.slot(graph, 9), patches)
        shapePatch(&b, patches, 0, id: 1, builtin: 7001, prototype: "builtin.layer.shape", name: "Path", inputs: [
            shapePort(11, "Join", tag: 34, type: 6, value: { numberValue(&$0, 2) }),
            shapePort(12, "Ends", tag: 27, type: 6),
            shapePort(13, "Shape", tag: 0, type: 10),
        ], outputs: [])
        let enabled: Part = { b in
            let value = b.table(7, [0, 6])
            b.number(b.slot(value, 0), 5, 1)
            b.number(b.slot(value, 6), 1, 1)
            return value
        }
        shapePatch(&b, patches, 1, id: 2, builtin: 7000, prototype: "builtin.layer.layer", name: "Card", inputs: [
            shapePort(21, "Corners", tag: 40, type: 5, value: enabled),
        ], outputs: [])
        shapePatch(&b, patches, 2, id: 3, builtin: 4001, prototype: "builtin.layer.binding", name: "Ends", inputs: [
            shapePort(31, "Stroke Line Cap", tag: 1, type: 6, value: { numberValue(&$0, 1) }),
        ], outputs: [shapePort(32, "Value", tag: 0, type: 6)])
        shapePatch(&b, patches, 3, id: 4, builtin: 4001, prototype: "builtin.layer.binding", name: "Corners", inputs: [
            shapePort(41, "Smoothing", tag: 1, type: 5, value: enabled),
        ], outputs: [shapePort(42, "Value", tag: 0, type: 5)])
        shapePatch(&b, patches, 4, id: 5, builtin: 4001, prototype: "builtin.layer.binding", name: "Joints", inputs: [
            shapePort(51, "Stroke Line Join", tag: 1, type: 6, value: { numberValue(&$0, 0) }),
        ], outputs: [shapePort(52, "Value", tag: 0, type: 6)])
        let cables = b.vector(3)
        b.link(b.slot(graph, 10), cables)
        cable(&b, vector: cables, index: 0, from: (3, 32), to: (1, 12))
        cable(&b, vector: cables, index: 1, from: (4, 42), to: (2, 21))
        cable(&b, vector: cables, index: 2, from: (5, 52), to: (1, 11))
        return b.data
    }

    private static func pointValue(_ x: Double, _ y: Double) -> Part {
        { b in
            let value = b.table(4, [0, 2])
            b.number(b.slot(value, 0), 1, 1)
            b.number(b.slot(value, 2), x.bitPattern, 8)
            b.number(b.slot(value, 2) + 8, y.bitPattern, 8)
            return value
        }
    }

    private static func shapePort(_ id: UInt64, _ name: String, tag: UInt64, type: UInt64, value: Part? = nil) -> Part {
        { b in
            let port = b.table(5, value == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
            b.number(b.slot(port, 0), id, 8)
            b.number(b.slot(port, 1), tag, 8)
            let label = b.string(name)
            b.link(b.slot(port, 2), label)
            let info = typeInfo(&b, type: type)
            b.link(b.slot(port, 3), info)
            if let value {
                let literal = value(&b)
                b.link(b.slot(port, 4), literal)
            }
            return port
        }
    }

    private static func shapePatch(
        _ b: inout Builder, _ patches: Int, _ index: Int, id: UInt64, builtin: UInt64, prototype: String, name: String,
        inputs: [Part], outputs: [Part]
    ) {
        let patch = b.table(11, [0, 1, 2, 4, 5, 6])
        b.link(patches + 4 + index * 4, patch)
        b.number(b.slot(patch, 0), id, 8)
        b.number(b.slot(patch, 1), builtin, 2)
        let kind = b.string(prototype)
        b.link(b.slot(patch, 2), kind)
        let label = b.string(name)
        b.link(b.slot(patch, 4), label)
        for (slot, parts) in [(5, inputs), (6, outputs)] {
            let vector = b.vector(parts.count)
            b.link(b.slot(patch, slot), vector)
            for (position, part) in parts.enumerated() {
                let port = part(&b)
                b.link(vector + 4 + position * 4, port)
            }
        }
    }
}
