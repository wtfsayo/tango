import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

/// JSON to Shape (builtin 9019, builtin.structure.shape) imports as an editable patch: its
/// ports land by tag, its JSON and Coordinate Space constants stay editable, Shape draws in a
/// Shape layer, Error reaches text inputs, and loops of JSON give one path per item.
@MainActor
@Suite struct OrigamiJSONToShapeImportTests {
    typealias Builder = OrigamiFixture.Builder
    typealias Constant = OrigamiStructureImportTests.Constant
    typealias Literal = OrigamiStructureImportTests.Literal

    struct Port {
        var id: UInt64
        var name: String
        var tag: UInt64
        var type: UInt64
        var literal: Literal? = nil
    }

    static func step(_ type: String, _ points: [(String, Constant)] = []) -> Constant {
        var entries: [(String?, Constant?)] = [("type", .string(type))]
        for (key, point) in points { entries.append((key, point)) }
        return .map(entries)
    }

    /// The triangle from Origami's documentation, its points written three ways.
    static let triangle: Constant = .map([("path", .array([
        step("moveTo", [("point", .array([.int(0), .int(0)]))]),
        step("lineTo", [("point", .map([("x", .float(1)), ("y", .int(0))]))]),
        step("lineTo", [("point", .array([.float(0.5), .int(1)]))]),
        step("closePath"),
    ]))])

    static let triangleValue: Value = .object(["path": .array([
        .object(["type": .text("moveTo"), "point": .array([.number(0), .number(0)])]),
        .object(["type": .text("lineTo"), "point": .object(["x": .number(1), "y": .number(0)])]),
        .object(["type": .text("lineTo"), "point": .array([.number(0.5), .number(1)])]),
        .object(["type": .text("closePath")]),
    ])])

    /// “Outline” (its Coordinate Space stored before JSON) cabled into the sized Shape layer
    /// “Outline Layer” and, by Error, into the text Value “Message”; Text to JSON “Parse”
    /// looped by Loop Over Array “Items” into “Looped”, whose Coordinate Space is a JSON
    /// constant; and three JSON to Shape patches holding damaged or unusual constants.
    static func file() -> Data {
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

        let loop = #"[{"path":[{"type":"moveTo","point":[0,0]},{"type":"lineTo","point":1}]},{"path":[{"type":"close"}]},{"path":[]},{"path":[{"type":"lineTo"}]}]"#
        let patches: [(id: UInt64, builtin: UInt64, prototype: String, name: String, inputs: [Port], outputs: [Port])] = [
            (1, 9019, "builtin.structure.shape", "Outline", [
                Port(id: 12, name: "Coordinate Space", tag: 3, type: 1, literal: .point(200, 100)),
                Port(id: 11, name: "JSON", tag: 1, type: 13, literal: .json(triangle)),
            ], [Port(id: 13, name: "Shape", tag: 2, type: 10), Port(id: 14, name: "Error", tag: 4, type: 11)]),
            (3, 4001, "builtin.value", "Message", [Port(id: 31, name: "Value", tag: 0, type: 11)],
             [Port(id: 32, name: "Value", tag: 0, type: 11)]),
            (5, 9022, "builtin.structure.text2json", "Parse", [Port(id: 51, name: "Text", tag: 1, type: 11, literal: .text(loop))],
             [Port(id: 52, name: "JSON", tag: 2, type: 13)]),
            (6, 10004, "builtin.loop.fromArray", "Items", [Port(id: 61, name: "Array", tag: 1, type: 13)],
             [Port(id: 62, name: "Items", tag: 100, type: 13), Port(id: 63, name: "Index", tag: 101, type: 6)]),
            (7, 9019, "builtin.structure.shape", "Looped", [
                Port(id: 71, name: "JSON", tag: 1, type: 13),
                Port(id: 72, name: "Coordinate Space", tag: 3, type: 1, literal: .json(.array([.int(3), .string("50%")]))),
            ], [Port(id: 73, name: "Shape", tag: 2, type: 10), Port(id: 74, name: "Error", tag: 4, type: 11)]),
            // A repeated key keeps its first value; Coordinate Space is left at its default.
            (8, 9019, "builtin.structure.shape", "Repeated", [
                Port(id: 81, name: "JSON", tag: 1, type: 13, literal: .json(.map([
                    ("path", .array([step("lineTo", [("point", .int(2))])])), ("path", .string("x")),
                ]))),
            ], [Port(id: 83, name: "Shape", tag: 2, type: 10), Port(id: 84, name: "Error", tag: 4, type: 11)]),
            // A path entry without its value is skipped, so the key is missing.
            (9, 9019, "builtin.structure.shape", "Valueless", [
                Port(id: 91, name: "JSON", tag: 1, type: 13, literal: .json(.map([("path", nil)]))),
            ], [Port(id: 93, name: "Shape", tag: 2, type: 10), Port(id: 94, name: "Error", tag: 4, type: 11)]),
            // JSON text is not parsed: it is a string, not an object.
            (10, 9019, "builtin.structure.shape", "Unparsed", [
                Port(id: 101, name: "JSON", tag: 1, type: 13, literal: .json(.string(#"{"path":[]}"#))),
            ], [Port(id: 103, name: "Shape", tag: 2, type: 10), Port(id: 104, name: "Error", tag: 4, type: 11)]),
            (42, 7001, "builtin.layer.shape", "Outline Layer", [Port(id: 401, name: "Shape", tag: 0, type: 10)], []),
        ]
        let list = b.vector(patches.count)
        b.link(b.slot(graph, 9), list)
        for (index, patch) in patches.enumerated() {
            let node = b.table(11, [0, 1, 2, 4, 5, 6])
            b.link(list + 4 + index * 4, node)
            b.number(b.slot(node, 0), patch.id, 8)
            b.number(b.slot(node, 1), patch.builtin, 2)
            let prototype = b.string(patch.prototype)
            b.link(b.slot(node, 2), prototype)
            let name = b.string(patch.name)
            b.link(b.slot(node, 4), name)
            for (slot, ports) in [(5, patch.inputs), (6, patch.outputs)] {
                let sized = patch.builtin == 7001 && slot == 5
                let vector = b.vector(ports.count + (sized ? 1 : 0))
                b.link(b.slot(node, slot), vector)
                for (position, port) in ports.enumerated() {
                    let table = b.table(5, [0, 1, 2, 3] + (port.literal == nil ? [] : [4]))
                    b.link(vector + 4 + position * 4, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), port.tag, 8)
                    let label = b.string(port.name)
                    b.link(b.slot(table, 2), label)
                    let info = OrigamiFixture.typeInfo(&b, type: port.type)
                    b.link(b.slot(table, 3), info)
                    if let literal = port.literal {
                        let value = literal.write(&b)
                        b.link(b.slot(table, 4), value)
                    }
                }
                if sized {
                    let size = OrigamiFixture.sizePort(&b, id: 402, name: "Size", widthMode: 0, width: 100, heightMode: 0, height: 100)
                    b.link(vector + 4 + ports.count * 4, size)
                }
            }
        }
        let cables: [((UInt64, UInt64), (UInt64, UInt64))] = [
            ((1, 13), (42, 401)), ((1, 14), (3, 31)), ((5, 52), (6, 61)), ((6, 62), (7, 71)),
        ]
        let wires = b.vector(cables.count)
        b.link(b.slot(graph, 10), wires)
        for (index, cable) in cables.enumerated() {
            OrigamiFixture.cable(&b, vector: wires, index: index, from: cable.0, to: cable.1)
        }
        return b.data
    }

    private func node(_ document: PaperModel.Document, _ name: String) throws -> PatchNode {
        try #require(document.graph.nodes.first { $0.name == name })
    }

    private func move(_ x: Double, _ y: Double) -> Value { .object(["op": .text("move"), "position": .point(Point2(x: x, y: y))]) }
    private func line(_ x: Double, _ y: Double) -> Value { .object(["op": .text("line"), "position": .point(Point2(x: x, y: y))]) }
    private let close: Value = .object(["op": .text("close")])

    @Test func importsTaggedPortsConstantsAndCablesIntoAShapeLayer() throws {
        let result = try OrigamiImport.load(Self.file())
        #expect(!result.warnings.contains { $0.contains("omitted") || $0.contains("not supported") || $0.contains("was not imported") },
                "\(result.warnings)")
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let outline = try node(document, "Outline")
        #expect(outline.kind == "origamiJSONToShape")
        #expect(outline.inputs["json"] == Self.triangleValue)
        #expect(outline.inputs["coordinateSpace"] == .point(Point2(x: 200, y: 100)))
        #expect(try node(document, "Looped").inputs["coordinateSpace"] == .point(Point2(x: 3, y: 0.5)))
        #expect(try node(document, "Repeated").inputs["coordinateSpace"] == nil)
        let layer = try #require(document.screen.children.first { $0.name == "Outline Layer" })

        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        func value(_ name: String, _ port: String) throws -> Value? {
            runtime.outputValue(PortRef(node: try node(document, name).id, port: port))
        }
        let triangle: Value = .array([move(0, 0), line(200, 0), line(100, 100), close])
        #expect(try value("Outline", "shape") == triangle)
        #expect(try value("Outline", "error") == .text(""))
        #expect(runtime.resolved.find(layer.id)?.value(.shapePath) == triangle)
        #expect(try value("Message", "value") == .text(""))
        #expect(try value("Repeated", "shape") == .array([line(2, 2)]))
        #expect(try value("Repeated", "error") == .text(""))
        for name in ["Valueless", "Unparsed"] {
            #expect(try value(name, "shape") == .array([]), "\(name)")
            #expect(try value(name, "error") == .text("missing path key"), "\(name)")
        }
    }

    @Test func loopedJSONGivesOneShapeAndErrorPerItem() throws {
        let document = try OrigamiImport.load(Self.file()).package.document
        let looped = try node(document, "Looped")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(PortRef(node: looped.id, port: "shape"))
            == [.array([move(0, 0), line(3, 0.5)]), .array([]), .array([]), .array([])])
        #expect(runtime.outputValues(PortRef(node: looped.id, port: "error")) == ["", "close", "", "point"].map(Value.text))
    }

    @Test func editedJSONAndCoordinateSpaceSurviveSavingAndReopening() throws {
        let imported = try OrigamiImport.load(Self.file()).package.document
        let store = DocumentStore(package: DocumentPackage(document: try PaperModel.Document.decode(from: imported.encoded())))
        let outline = try node(store.document, "Outline"), message = try node(store.document, "Message")
        let layer = try #require(store.document.screen.children.first { $0.name == "Outline Layer" })
        let arc: Value = .object(["path": .array([
            .object(["type": .text("moveTo"), "point": .number(1)]), .object(["type": .text("arc")]),
        ])])
        store.setLiteral(arc, node: outline.id, port: "json")

        var reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.graph.connections == store.document.graph.connections)
        #expect(reopened.graph.node(outline.id)?.inputs["json"] == arc)
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: outline.id, port: "shape")) == .array([]))
        #expect(runtime.outputValue(PortRef(node: message.id, port: "value")) == .text("arc"))
        #expect(runtime.resolved.find(layer.id)?.value(.shapePath) == .array([]))

        reopened.graph.update(outline.id) {
            $0.inputs["json"] = Self.triangleValue
            $0.inputs["coordinateSpace"] = .point(Point2(x: -10, y: 4))
        }
        runtime.update(document: try PaperModel.Document.decode(from: reopened.encoded()))
        runtime.tick(dt: 1 / 60)
        let mirrored: Value = .array([move(0, 0), line(-10, 0), line(-5, 4), close])
        #expect(runtime.outputValue(PortRef(node: outline.id, port: "shape")) == mirrored)
        #expect(runtime.outputValue(PortRef(node: message.id, port: "value")) == .text(""))
        #expect(runtime.resolved.find(layer.id)?.value(.shapePath) == mirrored)
    }
}
