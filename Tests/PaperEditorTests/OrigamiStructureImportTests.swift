import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Structure patches import with their UNSTRUCTURED constants, variant types and cables,
/// and keep working once the document is saved, reopened and edited.
@Suite struct OrigamiStructureImportTests {
    /// An `UnstructuredF` constant (schemas/unstructured.fbs). A map entry may lack its key
    /// or value; `raw` writes a type byte Origami does not know.
    indirect enum Constant {
        case undefined, float(Double), int(Int64), id(UInt64), string(String), bool(Bool), raw(UInt64)
        case map([(String?, Constant?)]), array([Constant])
    }

    typealias Builder = OrigamiFixture.Builder

    static func write(_ b: inout Builder, _ constant: Constant) -> Int {
        func scalar(_ type: UInt64, _ slot: Int, _ bits: UInt64, _ width: Int) -> Int {
            let t = b.table(8, [0, slot])
            b.number(b.slot(t, 0), type, 1)
            b.number(b.slot(t, slot), bits, width)
            return t
        }
        switch constant {
        case .undefined: return b.table(8, [])
        case let .raw(type):
            let t = b.table(8, [0])
            b.number(b.slot(t, 0), type, 1)
            return t
        case let .float(value): return scalar(3, 3, value.bitPattern, 8)
        case let .int(value): return scalar(4, 4, UInt64(bitPattern: value), 8)
        case let .id(value): return scalar(5, 4, value, 8)
        case let .bool(value): return scalar(8, 7, value ? 1 : 0, 1)
        case let .string(text):
            let t = b.table(8, [0, 5])
            b.number(b.slot(t, 0), 6, 1)
            let s = b.string(text)
            b.link(b.slot(t, 5), s)
            return t
        case let .map(entries):
            let t = b.table(8, [0, 1])
            b.number(b.slot(t, 0), 1, 1)
            let vector = b.vector(entries.count)
            b.link(b.slot(t, 1), vector)
            for (index, (key, value)) in entries.enumerated() {
                let entry = b.table(2, (key == nil ? [] : [0]) + (value == nil ? [] : [1]))
                b.link(vector + 4 + index * 4, entry)
                if let key {
                    let s = b.string(key)
                    b.link(b.slot(entry, 0), s)
                }
                if let value {
                    let v = write(&b, value)
                    b.link(b.slot(entry, 1), v)
                }
            }
            return t
        case let .array(items):
            let t = b.table(8, [0, 2])
            b.number(b.slot(t, 0), 2, 1)
            let array = b.table(1, [0])
            b.link(b.slot(t, 2), array)
            let vector = b.vector(items.count)
            b.link(b.slot(array, 0), vector)
            for (index, item) in items.enumerated() {
                let v = write(&b, item)
                b.link(vector + 4 + index * 4, v)
            }
            return t
        }
    }

    /// A `ValueF` a port holds.
    enum Literal {
        case json(Constant), text(String), number(Double), integer(Int64), point(Double, Double), dataFile(UInt64), bool(Bool)
        case vector(Double, Double, Double)

        func write(_ b: inout Builder) -> Int {
            switch self {
            case let .json(constant):
                let t = b.table(11, [0, 10])
                b.number(b.slot(t, 0), 13, 1)
                let inner = OrigamiStructureImportTests.write(&b, constant)
                b.link(b.slot(t, 10), inner)
                return t
            case let .text(text):
                let t = b.table(9, [0, 8])
                b.number(b.slot(t, 0), 11, 1)
                let s = b.string(text)
                b.link(b.slot(t, 8), s)
                return t
            case let .number(value): return OrigamiFixture.numberValue(&b, value)
            case let .bool(value):
                let t = b.table(7, [0, 6])
                b.number(b.slot(t, 0), 5, 1)
                b.number(b.slot(t, 6), value ? 1 : 0, 1)
                return t
            case let .dataFile(id):
                let t = b.table(8, [0, 7])
                b.number(b.slot(t, 0), 14, 1)
                b.number(b.slot(t, 7), id, 8)
                return t
            case let .integer(value):
                let t = b.table(8, [0, 7])
                b.number(b.slot(t, 0), 6, 1)
                b.number(b.slot(t, 7), UInt64(bitPattern: value), 8)
                return t
            case let .vector(x, y, z):
                let t = b.table(6, [0, 3])
                b.number(b.slot(t, 0), 2, 1)
                for (index, value) in [x, y, z].enumerated() {
                    b.number(b.slot(t, 3) + 8 * index, value.bitPattern, 8)
                }
                return t
            case let .point(x, y):
                // FloatVec2F is a 16-byte struct in slot 2; slot 3 is left free for it.
                let t = b.table(4, [0, 2])
                b.number(b.slot(t, 0), 1, 1)
                b.number(b.slot(t, 2), x.bitPattern, 8)
                b.number(b.slot(t, 2) + 8, y.bitPattern, 8)
                return t
            }
        }
    }

    @Test func perspectiveCameraPortsStayDistinctFromLayerRotationAfterReopening() throws {
        let bytes = Self.file([
            .init(id: 1, builtin: 7024, name: "Stage", inputs: [
                .init(id: 11, tag: 12100, type: 0, literal: .number(360)),
                .init(id: 12, tag: 12101, type: 2, literal: .vector(3, 4, 5)),
                .init(id: 13, tag: 12102, type: 2, literal: .vector(6, 7, 8)),
            ], outputs: []),
            .init(id: 2, builtin: 4001, name: "Lens", inputs: [.init(id: 21, tag: 1, type: 0, literal: .number(800))],
                  outputs: [.init(id: 22, tag: 2, type: 0)]),
        ], cables: [((2, 22), (1, 11))])
        let imported = try OrigamiImport.load(bytes)
        let store = DocumentStore(package: imported.package)
        let stage = try #require(store.document.screen.children.first)
        #expect(stage.applicable.contains(.cameraRotation) && !stage.applicable.contains(.fill))
        #expect(stage.value(.cameraOrigin) == .array([.number(3), .number(4), .number(5)]))
        #expect(stage.value(.cameraRotation) == .array([.number(6), .number(7), .number(8)]))
        #expect(stage.value(.rotation) == .number(0))
        store.setProperty(.cameraRotation, of: stage.id, to: .array([.number(0), .number(42), .number(0)]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        runtime.tick(dt: 0)
        let resolved = try #require(runtime.resolved.find(stage.id))
        #expect(resolved.value(.perspective) == .number(800))
        #expect(resolved.value(.cameraRotation) == .array([.number(0), .number(42), .number(0)]))
    }

    struct SourcePort {
        var id: UInt64
        var tag: UInt64
        var type: UInt64
        var literal: Literal? = nil
        var subtype: UInt64 = 0
        var enumOptions: [Constant]? = nil
        var minimum: Literal? = nil
        var maximum: Literal? = nil
        var name: String? = nil

        func typeInfo(_ b: inout Builder) -> Int {
            guard minimum != nil || maximum != nil else {
                return OrigamiFixture.typeInfo(&b, type: type, subtype: subtype)
            }
            var fields = [0, 1]
            if minimum != nil { fields.append(2) }
            if maximum != nil { fields.append(3) }
            let info = b.table(4, fields)
            b.number(b.slot(info, 0), type, 1)
            b.number(b.slot(info, 1), subtype, 1)
            for (index, bound) in [(2, minimum), (3, maximum)] {
                guard let value = bound?.write(&b) else { continue }
                b.link(b.slot(info, index), value)
            }
            return info
        }
    }

    struct SourcePatch {
        var id: UInt64
        var builtin: UInt64
        var name: String
        var inputs: [SourcePort]
        var outputs: [SourcePort]
    }

    static func file(_ patches: [SourcePatch], cables: [((UInt64, UInt64), (UInt64, UInt64))]) -> Data {
        var b = Builder()
        let root = b.file()
        let graph = body(&b, patches, cables: cables)
        b.link(b.slot(root, 4), graph)
        return b.data
    }

    static func body(_ b: inout Builder, _ patches: [SourcePatch], cables: [((UInt64, UInt64), (UInt64, UInt64))]) -> Int {
        let graph = b.table(11, [9, 10])
        let list = b.vector(patches.count)
        b.link(b.slot(graph, 9), list)
        for (index, patch) in patches.enumerated() {
            let node = b.table(7, [0, 1, 4, 5, 6])
            b.link(list + 4 + index * 4, node)
            b.number(b.slot(node, 0), patch.id, 8)
            b.number(b.slot(node, 1), patch.builtin, 2)
            let name = b.string(patch.name)
            b.link(b.slot(node, 4), name)
            for (slot, ports) in [(5, patch.inputs), (6, patch.outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(node, slot), vector)
                for (position, port) in ports.enumerated() {
                    var fields = [0, 1, 3]
                    if port.name != nil { fields.append(2) }
                    if port.literal != nil { fields.append(4) }
                    if port.enumOptions != nil { fields.append(5) }
                    let table = b.table(port.enumOptions == nil ? 5 : 6, fields)
                    b.link(vector + 4 + position * 4, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), port.tag, 8)
                    if let name = port.name {
                        let label = b.string(name)
                        b.link(b.slot(table, 2), label)
                    }
                    let info = port.typeInfo(&b)
                    b.link(b.slot(table, 3), info)
                    if let literal = port.literal {
                        let value = literal.write(&b)
                        b.link(b.slot(table, 4), value)
                    }
                    if let options = port.enumOptions {
                        let editor = write(&b, .map([("enumOptions", .array(options))]))
                        b.link(b.slot(table, 5), editor)
                    }
                }
            }
        }
        let wires = b.vector(cables.count)
        b.link(b.slot(graph, 10), wires)
        for (index, cable) in cables.enumerated() {
            OrigamiFixture.cable(&b, vector: wires, index: index, from: cable.0, to: cable.1)
        }
        return graph
    }

    static let user: Constant = .map([
        ("name", .string("Ada")), ("age", .int(36)), ("score", .float(2.5)), ("ok", .bool(true)),
        ("none", .undefined), ("tags", .array([.string("x"), .int(2)])), ("id", .id(7)),
    ])

    static let userValue: Value = .object([
        "name": .text("Ada"), "age": .number(36), "score": .number(2.5), "ok": .bool(true),
        "none": OrigamiJSON.undefined, "tags": .array([.text("x"), .number(2)]), "id": .text("7"),
    ])

    static func profile(user: Constant = OrigamiStructureImportTests.user) -> Data {
        file([
            // A repeated key keeps its first value; entries without a key or a value are skipped.
            SourcePatch(id: 1, builtin: 9003, name: "User", inputs: [
                SourcePort(id: 11, tag: 1, type: 13, literal: .json(.map([
                    ("user", user), ("user", .map([("name", .string("Dup"))])),
                    (nil, .string("skip")), ("noValue", nil), ("weird", .raw(99)),
                ]))),
                SourcePort(id: 12, tag: 2, type: 11, literal: .text("user")),
            ], outputs: [SourcePort(id: 13, tag: 10, type: 13)]),
            SourcePatch(id: 2, builtin: 9003, name: "Name", inputs: [
                SourcePort(id: 21, tag: 1, type: 13), SourcePort(id: 22, tag: 2, type: 11, literal: .text("name")),
            ], outputs: [SourcePort(id: 23, tag: 10, type: 11)]),
            SourcePatch(id: 3, builtin: 9017, name: "Keys", inputs: [SourcePort(id: 31, tag: 1, type: 13)],
                        outputs: [SourcePort(id: 32, tag: 10, type: 13)]),
            SourcePatch(id: 4, builtin: 9011, name: "Set Age", inputs: [
                SourcePort(id: 41, tag: 1, type: 13), SourcePort(id: 42, tag: 2, type: 11, literal: .text("age")),
                SourcePort(id: 43, tag: 3, type: 0, literal: .number(37)),
            ], outputs: [SourcePort(id: 44, tag: 100, type: 13)]),
            SourcePatch(id: 5, builtin: 9021, name: "Join", inputs: [
                SourcePort(id: 51, tag: 0, type: 13), SourcePort(id: 52, tag: 0, type: 13),
                SourcePort(id: 53, tag: 0, type: 13, literal: .json(.map([("extra", .bool(true)), ("age", .int(1))]))),
            ], outputs: [SourcePort(id: 54, tag: 10, type: 13)]),
            SourcePatch(id: 6, builtin: 9002, name: "Second Tag", inputs: [
                SourcePort(id: 61, tag: 1, type: 13), SourcePort(id: 62, tag: 2, type: 6, literal: .integer(1)),
            ], outputs: [SourcePort(id: 63, tag: 10, type: 13)]),
            SourcePatch(id: 7, builtin: 9010, name: "Where", inputs: [
                SourcePort(id: 71, tag: 1, type: 11, literal: .text("where")),
                SourcePort(id: 72, tag: 2, type: 1, literal: .point(3, 4)),
            ], outputs: [SourcePort(id: 74, tag: 100, type: 13)]),
            SourcePatch(id: 8, builtin: 9003, name: "Tags", inputs: [
                SourcePort(id: 81, tag: 1, type: 13), SourcePort(id: 82, tag: 2, type: 11, literal: .text("tags")),
            ], outputs: [SourcePort(id: 83, tag: 10, type: 13)]),
            SourcePatch(id: 9, builtin: 9022, name: "Parse", inputs: [
                SourcePort(id: 91, tag: 1, type: 11, literal: .text(#"{"k": [1, null]}"#)),
            ], outputs: [SourcePort(id: 92, tag: 2, type: 13)]),
            SourcePatch(id: 10, builtin: 9003, name: "Vector", inputs: [
                SourcePort(id: 101, tag: 1, type: 13), SourcePort(id: 102, tag: 2, type: 11),
            ], outputs: [SourcePort(id: 103, tag: 10, type: 2)]),
        ], cables: [
            ((1, 13), (2, 21)), ((1, 13), (3, 31)), ((1, 13), (4, 41)), ((4, 44), (5, 51)),
            ((7, 74), (5, 52)), ((1, 13), (8, 81)), ((8, 83), (6, 61)),
        ])
    }

    private func node(_ document: PaperModel.Document, _ name: String) throws -> PatchNode {
        try #require(document.graph.nodes.first { $0.name == name })
    }

    @Test func loopItemsStayJSONAlongsideSharedTypedReaders() throws {
        let data = Self.file([
            .init(id: 1, builtin: 9003, name: "Rows", inputs: [
                .init(id: 11, tag: 1, type: 13, literal: .json(.map([("rows", .array([
                    .map([("x", .int(3)), ("Y", .string("25%")), ("more", Self.user)]),
                    .array([.bool(true), .int(-2), .array([.string("nested")])]),
                    .string("0"), .bool(false), .int(7),
                ]))]))),
                .init(id: 12, tag: 2, type: 11, literal: .text("rows")),
            ], outputs: [.init(id: 13, tag: 10, type: 13)]),
            .init(id: 2, builtin: 10004, name: "Items", inputs: [.init(id: 21, tag: 1, type: 13)],
                  outputs: [.init(id: 22, tag: 100, type: 13), .init(id: 23, tag: 101, type: 6, subtype: 1)]),
            .init(id: 3, builtin: 4001, name: "Flag", inputs: [.init(id: 31, tag: 1, type: 5)],
                  outputs: [.init(id: 32, tag: 2, type: 5)]),
            .init(id: 4, builtin: 4001, name: "Position", inputs: [.init(id: 41, tag: 1, type: 1)],
                  outputs: [.init(id: 42, tag: 2, type: 1)]),
            .init(id: 5, builtin: 4001, name: "Bounds", inputs: [.init(id: 51, tag: 1, type: 17)],
                  outputs: [.init(id: 52, tag: 2, type: 17)]),
            .init(id: 6, builtin: 4001, name: "Other flag", inputs: [.init(id: 61, tag: 1, type: 5)],
                  outputs: [.init(id: 62, tag: 2, type: 5)]),
            .init(id: 7, builtin: 4001, name: "Original", inputs: [.init(id: 71, tag: 1, type: 13)],
                  outputs: [.init(id: 72, tag: 2, type: 13)]),
        ], cables: [
            ((1, 13), (2, 21)), ((2, 22), (3, 31)), ((2, 22), (4, 41)),
            ((2, 22), (5, 51)), ((2, 22), (6, 61)), ((2, 22), (7, 71)),
        ])
        let result = try OrigamiImport.load(data)
        #expect(!result.warnings.contains { $0.contains("omitted") }, "\(result.warnings)")
        var document = result.package.document
        let rows = try node(document, "Rows")
        let flag = try node(document, "Flag"), other = try node(document, "Other flag")
        let point = try node(document, "Position"), size = try node(document, "Bounds")
        let original = try node(document, "Original")
        #expect(document.graph.nodes.filter { $0.kind == "origamiReadJSON" }.count == 3)
        let runtime = Runtime(document: document)
        func values(_ patch: PatchNode) -> [Value] { runtime.outputValues(.init(node: patch.id, port: "value")) }
        runtime.tick(dt: 0)
        #expect(values(original) == [
            .object(["x": .number(3), "Y": .text("25%"), "more": Self.userValue]),
            .array([.bool(true), .number(-2), .array([.text("nested")])]), .text("0"), .bool(false), .number(7),
        ])
        #expect(values(flag) == [true, true, true, false, true].map(Value.bool))
        #expect(values(other) == values(flag))
        #expect(values(point) == [.point(.init(x: 3, y: 0.25)), .point(.init(x: 1, y: -2)),
                                  .point(.zero), .point(.zero), .point(.init(x: 7, y: 7))])
        #expect(values(size) == [.size(.init(width: 3, height: 0.25)), .size(.init(width: 1, height: -2)),
                                 .size(.zero), .size(.zero), .size(.init(width: 7, height: 7))])

        let edited: [Value] = [.array([]), .object(["Y": .number(9), "keep": Self.userValue]), .number(0)]
        document.graph.update(rows.id) { $0.inputs["object"] = .object(["rows": .array(edited)]) }
        runtime.update(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 1 / 60)
        #expect(values(original) == edited)
        #expect(values(flag) == [.bool(true), .bool(true), .bool(false)])
        #expect(values(other) == values(flag))
        #expect(values(point) == [.point(.zero), .point(.init(x: 0, y: 9)), .point(.zero)])
        #expect(values(size) == [.size(.zero), .size(.init(width: 0, height: 9)), .size(.zero)])

        document.graph.update(rows.id) { $0.inputs["object"] = .object(["rows": .array([])]) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        for patch in [original, flag, other, point, size] { #expect(values(patch).isEmpty) }
    }

    @Test(arguments: [OrigamiImport.SourceProfile.sRGB, .displayP3])
    func vectorAndGradientColorsReadDifferentFieldsOfTheSameJSON(profile: OrigamiImport.SourceProfile) throws {
        let color = Literal.json(.map([
            ("X", .float(0.75)), ("Y", .float(0.125)), ("Z", .float(0.5)), ("W", .float(0.25)),
            ("stops", .array([.map([("color", .string("FFFFFF"))])])),
        ]))
        let data = Self.file([
            .init(id: 1, builtin: 4001, name: "Source", inputs: [.init(id: 11, tag: 1, type: 13, literal: color)],
                  outputs: [.init(id: 12, tag: 2, type: 13)]),
            .init(id: 2, builtin: 9007, name: "Channels", inputs: [
                .init(id: 21, tag: 0, type: 3, literal: color, subtype: 4),
                .init(id: 22, tag: 0, type: 3, subtype: 4),
            ], outputs: [.init(id: 23, tag: 10, type: 13)]),
            .init(id: 3, builtin: 9010, name: "Gradient", inputs: [
                .init(id: 31, tag: 1, type: 11, literal: .text("c")), .init(id: 32, tag: 2, type: 30),
            ], outputs: [.init(id: 33, tag: 100, type: 13)]),
            .init(id: 4, builtin: 9003, name: "Read channels", inputs: [
                .init(id: 41, tag: 1, type: 13), .init(id: 42, tag: 2, type: 11, literal: .text("c")),
            ], outputs: [.init(id: 43, tag: 10, type: 3, subtype: 4)]),
            .init(id: 5, builtin: 9010, name: "Envelope", inputs: [
                .init(id: 51, tag: 1, type: 11, literal: .text("c")), .init(id: 52, tag: 2, type: 13),
            ], outputs: [.init(id: 53, tag: 100, type: 13)]),
        ], cables: [((1, 12), (2, 22)), ((1, 12), (3, 32)), ((1, 12), (5, 52)), ((5, 53), (4, 41))])
        let result = try OrigamiImport.load(data, sourceProfile: profile)
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let channels = try node(document, "Channels"), gradient = try node(document, "Gradient")
        let read = try node(document, "Read channels")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let item = Value.object(["X": .number(0.75), "Y": .number(0.125), "Z": .number(0.5), "W": .number(0.25)])
        let vector = PortRef(node: channels.id, port: "array")
        #expect(runtime.outputValue(vector) == .array([item, item]))
        #expect(runtime.outputValue(.init(node: gradient.id, port: "object")) == .object(["c": OrigamiJSON.stored(.color(.white))]))
        let space: OrigamiColorSpace = profile == .displayP3 ? .displayP3 : .sRGB
        let expected = space.color(fromSource: .init(red: 0.75, green: 0.125, blue: 0.5, alpha: 0.25))
        #expect(runtime.outputValue(.init(node: read.id, port: "value")) == .color(expected))
        document.graph.update(channels.id) { $0.inputs["item0"] = .color(.white) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        let white = Value.object(["X": .number(1), "Y": .number(1), "Z": .number(1), "W": .number(1)])
        #expect(runtime.outputValue(vector) == .array([white, item]))
    }

    @Test func storedJSONAndLiveJSONUseTheSameSizeConversion() throws {
        let pair = Literal.json(.array([.string("75%"), .int(12)]))
        let data = Self.file([
            .init(id: 1, builtin: 4001, name: "Pair", inputs: [.init(id: 11, tag: 1, type: 13, literal: pair)],
                  outputs: [.init(id: 12, tag: 2, type: 13)]),
            .init(id: 2, builtin: 9007, name: "Sizes", inputs: [
                .init(id: 21, tag: 0, type: 1, literal: pair, subtype: 2),
                .init(id: 22, tag: 0, type: 1, subtype: 2),
            ], outputs: [.init(id: 23, tag: 10, type: 13)]),
        ], cables: [((1, 12), (2, 22))])
        let result = try OrigamiImport.load(data)
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let sizes = try node(document, "Sizes")
        #expect(sizes.valueType == .size)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let item = Value.object(["X": .number(0.75), "Y": .number(12)])
        #expect(runtime.outputValue(.init(node: sizes.id, port: "array")) == .array([item, item]))
    }

    @Test func importsConstantsTypesAndCablesThroughSaveAndReopen() throws {
        let result = try OrigamiImport.load(Self.profile())
        #expect(!result.warnings.contains { $0.contains("could not be represented") || $0.contains("not supported") || $0.contains("was omitted") })
        #expect(result.warnings.contains { $0.contains("“Vector” reads its value as a type") })
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())

        let user = try node(document, "User"), name = try node(document, "Name"), keys = try node(document, "Keys")
        let set = try node(document, "Set Age"), join = try node(document, "Join"), tag = try node(document, "Second Tag")
        let parse = try node(document, "Parse")
        #expect(user.kind == "origamiValueForKey" && user.valueType == .json)
        #expect(user.inputs["object"] == .object(["user": Self.userValue, "weird": OrigamiJSON.undefined]))
        #expect(name.valueType == .text && set.valueType == .number && set.inputs["value"] == .number(37))
        #expect(join.kind == "origamiObjectJoin" && join.inputCount == 3)
        #expect(try node(document, "Where").valueType == .point)
        #expect(try node(document, "Vector").valueType == .json)

        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        func value(_ node: PatchNode, _ port: String) -> Value? { runtime.outputValue(PortRef(node: node.id, port: port)) }
        #expect(value(user, "value") == Self.userValue)
        #expect(value(name, "value") == .text("Ada"))
        #expect(value(keys, "keys") == .array(["age", "id", "name", "none", "ok", "score", "tags"].map(Value.text)))
        guard case let .object(read)? = value(user, "value") else { Issue.record("The user is not an object."); return }
        var fields = read
        fields["age"] = .number(37)
        #expect(value(set, "object") == .object(fields))
        fields["age"] = .number(1)
        fields["extra"] = .bool(true)
        fields["where"] = .object(["X": .number(3), "Y": .number(4)])
        #expect(value(join, "object") == .object(fields))
        #expect(value(tag, "value") == .number(2))
        #expect(value(parse, "json") == .object(["k": .array([.number(1), OrigamiJSON.undefined])]))

        // Editing the reopened document follows the cables: a missing key reads as the text null.
        document.graph.update(name.id) { $0.inputs["key"] = .text("nickname") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(value(name, "value") == .text("null"))
        document.graph.update(name.id) { $0.inputs["key"] = .text("score") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(value(name, "value") == .text("2.5"))
    }

    @Test func editablePathsFormattingAndArraySearchSurviveReopen() throws {
        let data = Self.file([
            .init(id: 1, builtin: 9022, name: "Parse", inputs: [
                .init(id: 11, tag: 1, type: 11, literal: .text(#"{"rows":[{"v":"50%"},{"v":2}]}"#)),
            ], outputs: [.init(id: 12, tag: 2, type: 13)]),
            .init(id: 2, builtin: 9012, name: "Read", inputs: [
                .init(id: 21, tag: 2, type: 11, literal: .text("rows.*.v")), .init(id: 22, tag: 1, type: 13),
            ], outputs: [.init(id: 23, tag: 10, type: 13)]),
            .init(id: 3, builtin: 9001, name: "Format", inputs: [.init(id: 31, tag: 1, type: 13)],
                  outputs: [.init(id: 32, tag: 2, type: 11)]),
            .init(id: 4, builtin: 9007, name: "Extra", inputs: [
                .init(id: 41, tag: 0, type: 0, literal: .number(7)), .init(id: 42, tag: 0, type: 0, literal: .number(9)),
            ], outputs: [.init(id: 43, tag: 10, type: 13)]),
            .init(id: 5, builtin: 9018, name: "Join", inputs: [
                .init(id: 51, tag: 0, type: 13), .init(id: 52, tag: 0, type: 13),
            ], outputs: [.init(id: 53, tag: 10, type: 13)]),
            .init(id: 6, builtin: 9013, name: "Search", inputs: [
                .init(id: 61, tag: 1, type: 13), .init(id: 62, tag: 2, type: 0, literal: .number(0.5)),
            ], outputs: [.init(id: 63, tag: 10, type: 5), .init(id: 64, tag: 11, type: 6)]),
            .init(id: 7, builtin: 9015, name: "Reverse", inputs: [.init(id: 71, tag: 1, type: 13)],
                  outputs: [.init(id: 72, tag: 10, type: 13)]),
            .init(id: 8, builtin: 9008, name: "Slice", inputs: [
                .init(id: 81, tag: 1, type: 13), .init(id: 82, tag: 2, type: 6, literal: .integer(1)),
                .init(id: 83, tag: 3, type: 6, literal: .integer(2)),
            ], outputs: [.init(id: 84, tag: 10, type: 13)]),
            .init(id: 9, builtin: 9022, name: "Reparse", inputs: [.init(id: 91, tag: 1, type: 11)],
                  outputs: [.init(id: 92, tag: 2, type: 13)]),
        ], cables: [
            ((1, 12), (2, 22)), ((2, 23), (3, 31)), ((3, 32), (9, 91)), ((9, 92), (5, 51)),
            ((4, 43), (5, 52)), ((5, 53), (6, 61)), ((5, 53), (7, 71)), ((7, 72), (8, 81)),
        ])
        let result = try OrigamiImport.load(data)
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let read = try node(document, "Read"), parse = try node(document, "Parse")
        let format = try node(document, "Format"), search = try node(document, "Search"), slice = try node(document, "Slice")
        let runtime = Runtime(document: document)
        func value(_ node: PatchNode, _ port: String) -> Value? { runtime.outputValue(.init(node: node.id, port: port)) }
        runtime.tick(dt: 1 / 60)
        #expect(value(format, "text") == .text("[\n  \"50%\",\n  2\n]"))
        #expect(value(search, "index") == .number(0))
        #expect(value(search, "contains") == .bool(true))
        #expect(value(slice, "subarray") == .array([.number(7), .number(2)]))

        document.graph.update(read.id) { $0.inputs["path"] = .text("rows.1.v") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(value(format, "text") == .text("2"))
        #expect(value(search, "index") == .number(-1))
        #expect(value(search, "contains") == .bool(false))
        #expect(value(slice, "subarray") == .array([.number(7)]))

        document.graph.update(parse.id) { $0.inputs["text"] = .text("{") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(value(format, "text") == .text("null"))
    }

    @Test func appendAndSortKeepTaggedCablesAndEditableInputsAfterReopen() throws {
        let data = Self.file([
            .init(id: 1, builtin: 9006, name: "Add", inputs: [
                .init(id: 11, tag: 3, type: 5, literal: .bool(true)),
                .init(id: 12, tag: 2, type: 13, literal: .json(.float(2.5))),
                .init(id: 13, tag: 1, type: 13, literal: .json(.array([.int(1), .int(10)]))),
            ], outputs: [.init(id: 14, tag: 10, type: 13)]),
            .init(id: 2, builtin: 9016, name: "Rank", inputs: [
                .init(id: 21, tag: 2, type: 5, literal: .bool(false)), .init(id: 22, tag: 1, type: 13),
            ], outputs: [.init(id: 23, tag: 10, type: 13)]),
            .init(id: 3, builtin: 9002, name: "First", inputs: [.init(id: 31, tag: 1, type: 13)],
                  outputs: [.init(id: 32, tag: 10, type: 13)]),
        ], cables: [((1, 14), (2, 22)), ((2, 23), (3, 31))])
        let result = try OrigamiImport.load(data)
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let add = try node(document, "Add"), rank = try node(document, "Rank"), first = try node(document, "First")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: rank.id, port: "array")) == .array([.number(10), .number(2.5), .number(1)]))
        #expect(runtime.outputValue(.init(node: first.id, port: "value")) == .number(10))
        document.graph.update(rank.id) { $0.inputs["ascending"] = .bool(true) }
        document.graph.update(add.id) { $0.inputs["array"] = .array([.number(-4)]) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: first.id, port: "value")) == .number(-4))
    }

    @Test func legacyContainsRoutesBothResultsByTagAndReadsTypedPath() throws {
        let data = Self.file([
            .init(id: 1, builtin: 9012, name: "Score", inputs: [
                .init(id: 11, tag: 1, type: 13, literal: .json(Self.user)),
                .init(id: 12, tag: 2, type: 11, literal: .text("score")),
            ], outputs: [.init(id: 13, tag: 10, type: 0)]),
            .init(id: 2, builtin: 9014, name: "Contains", inputs: [
                .init(id: 21, tag: 1, type: 13, literal: .json(.array([.int(5), .float(2.5), .float(2.5)]))),
                .init(id: 22, tag: 2, type: 0),
            ], outputs: [.init(id: 23, tag: 10, type: 5), .init(id: 24, tag: 11, type: 6)]),
            .init(id: 3, builtin: 9007, name: "Results", inputs: [
                .init(id: 31, tag: 0, type: 13), .init(id: 32, tag: 0, type: 13),
            ], outputs: [.init(id: 33, tag: 10, type: 13)]),
        ], cables: [((1, 13), (2, 22)), ((2, 24), (3, 31)), ((2, 23), (3, 32))])
        let document = try PaperModel.Document.decode(from: OrigamiImport.load(data).package.document.encoded())
        let results = try node(document, "Results")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: results.id, port: "array")) == .array([.number(1), .bool(true)]))
    }

    /// Nesting deeper than FlatBuffers' verifier allows is a damaged file.
    @Test func rejectsConstantsNestedTooDeep() throws {
        var deep = Constant.int(1)
        for _ in 0..<70 { deep = .array([deep]) }
        #expect(throws: OrigamiImport.Error.invalidGraph) { try OrigamiImport.load(Self.profile(user: deep)) }
        var shallow = Constant.int(1)
        for _ in 0..<60 { shallow = .array([shallow]) }
        #expect(throws: Never.self) { try OrigamiImport.load(Self.profile(user: shallow)) }
    }
}
