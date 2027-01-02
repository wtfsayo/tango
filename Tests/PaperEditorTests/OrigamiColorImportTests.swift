import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's color builders and splitters (builtins 8006–8011) import as editable patches
/// with their literals, tags, cables and source color space.
@Suite struct OrigamiColorImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    private func imported(_ patches: [UInt64: OrigamiGraph.SourcePatch], values: [UInt64: Value] = [:],
                          profile: OrigamiImport.SourceProfile = .sRGB) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: Data(), assets: [:], sourceProfile: profile)
        graph.patches = patches
        graph.patchOrder = patches.keys.sorted()
        graph.values = values
        try graph.createNodes()
        try graph.prepareColor()
        return graph
    }

    @Test func portsFollowTheirTagsAndLiteralsStayEditable() throws {
        let graph = try imported([
            // Declared out of order: the tags, not the positions, name the ports.
            1: .init(builtin: 8006, prototype: "builtin.color.rgb", name: "Tint",
                     inputs: [Port(id: 14, name: "Alpha", defaultValue: .number(1), type: 0, subtype: 6, tag: 4),
                              Port(id: 11, name: "Red", defaultValue: .number(0), type: 0, subtype: 6, tag: 1),
                              Port(id: 12, name: "Green", defaultValue: .number(0), type: 0, subtype: 6, tag: 2),
                              Port(id: 13, name: "Blue", defaultValue: .number(0), type: 0, subtype: 6, tag: 3)],
                     outputs: [Port(id: 15, name: "Color", type: 30, tag: 11)]),
            // HSL Color's unnamed output shares tag 1 with Hue.
            2: .init(builtin: 8007, prototype: "builtin.color.hsl", name: "",
                     inputs: [Port(id: 21, name: "Hue", defaultValue: .number(0.5), type: 0, subtype: 6, tag: 1),
                              Port(id: 22, name: "Saturation", defaultValue: .number(1), type: 0, subtype: 6, tag: 2),
                              Port(id: 23, name: "Lightness", defaultValue: .number(0.5), type: 0, subtype: 6, tag: 3),
                              Port(id: 24, name: "Alpha", defaultValue: .number(1), type: 0, subtype: 6, tag: 4)],
                     outputs: [Port(id: 25, name: "", type: 30, tag: 1)]),
            3: .init(builtin: 8010, prototype: "builtin.color.hex", name: "Hex Color",
                     inputs: [Port(id: 31, name: "Hex", defaultValue: .text("#FFFFFF"), type: 11, tag: 1)],
                     outputs: [Port(id: 32, name: "Color", type: 30, tag: 11)]),
            4: .init(builtin: 8008, prototype: "builtin.color.toRgb", name: "Color to RGB",
                     inputs: [Port(id: 41, name: "Color", defaultValue: .color(.black), type: 30, tag: 1)],
                     outputs: (0..<4).map { Port(id: 42 + UInt64($0), name: ["Red", "Green", "Blue", "Alpha"][$0], type: 0, subtype: 6, tag: 11 + UInt64($0)) }),
        ], values: [11: .number(0.25), 14: .number(0.5), 23: .number(0.75), 31: .text(" #FFF"),
                    41: .color(ColorValue(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.4))])
        #expect(!graph.warnings.contains { $0.contains("not supported") })
        let rgb = try #require(graph.nodes[1]), hsl = try #require(graph.nodes[2])
        let hex = try #require(graph.nodes[3]), split = try #require(graph.nodes[4])
        #expect([rgb.kind, hsl.kind, hex.kind, split.kind] == ["origamiRGBColor", "origamiHSLColor", "origamiHexColor", "origamiColorToRGB"])
        #expect(graph.ports[1] == [11: "red", 12: "green", 13: "blue", 14: "alpha", 15: "color"])
        #expect(graph.ports[2] == [21: "hue", 22: "saturation", 23: "lightness", 24: "alpha", 25: "color"])
        #expect(graph.ports[4] == [41: "color", 42: "red", 43: "green", 44: "blue", 45: "alpha"])
        #expect(rgb.name == "Tint" && hsl.name == nil)
        #expect(rgb.inputs["red"] == .number(0.25) && rgb.inputs["alpha"] == .number(0.5))
        // In sRGB the color space is left at its default.
        #expect(rgb.inputs["colorSpace"] == nil)

        // A reopened document evaluates the literals as Origami would: the leading space
        // makes the hex invalid, so it is black.
        let document = PaperModel.Document(graph: Graph(nodes: [rgb, hsl, hex, split]))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: rgb.id, port: "color")) == .color(ColorValue(red: 0.25, green: 0, blue: 0, alpha: 0.5)))
        // Lightness 0.75 as Origami's fused arithmetic rounds it.
        #expect(runtime.outputValue(.init(node: hsl.id, port: "color")) == .color(ColorValue(red: 0.5, green: 0.99999999999999989, blue: 1)))
        #expect(runtime.outputValue(.init(node: hex.id, port: "color")) == .color(.black))
        #expect(["red", "green", "blue", "alpha"].map { runtime.outputValue(.init(node: split.id, port: $0)) }
                == [.number(0.1), .number(0.2), .number(0.3), .number(0.4)])
    }

    @Test func untaggedPortsFollowDeclarationOrder() throws {
        let graph = try imported([
            1: .init(builtin: 0, prototype: "builtin.color.toHsl", name: "",
                     inputs: [Port(id: 11, name: "", type: 30)],
                     outputs: (0..<4).map { Port(id: 12 + UInt64($0), name: "", type: 0) }),
        ])
        #expect(graph.nodes[1]?.kind == "origamiColorToHSL")
        #expect(graph.ports[1] == [11: "color", 12: "hue", 13: "saturation", 14: "lightness", 15: "alpha"])
    }

    @Test func legacyColorsStayNativeAndImportedColorsKeepTheirSource() throws {
        let legacy = Data(#"{"red":0.49999999,"green":0.1,"blue":0.3,"alpha":0.25}"#.utf8)
        let color = try JSONDecoder().decode(ColorValue.self, from: legacy)
        #expect(color == ColorValue(red: 0.49999999, green: 0.1, blue: 0.3, alpha: 0.25))
        let fields = try JSONDecoder().decode([String: Double].self, from: JSONEncoder().encode(color))
        #expect(fields == ["red": color.red, "green": color.green, "blue": color.blue, "alpha": color.alpha])

        let imported = OrigamiImport.SourceProfile.displayP3.sRGBColor(color)
        #expect(OrigamiColorSpace.displayP3.sourceComponents(of: imported) == color)
        #expect(OrigamiColorSpace.sRGB.sourceComponents(of: imported) == imported)
    }

    @Test func displayP3LiteralPreservesDoubleComponentsInThePackageArchive() throws {
        let color = ColorValue(red: 0.49999999, green: 0.1234567890123456, blue: 0.3.nextDown, alpha: 0.6543210987654321)
        let result = try OrigamiImport.load(ColorFixture.graph(color: color), sourceProfile: .displayP3)
        let reopened = try DocumentPackage(archive: result.package.archived())
        let split = try #require(reopened.document.graph.nodes.first { $0.kind == "origamiColorToRGB" })
        let runtime = Runtime(document: reopened.document)
        runtime.tick(dt: 0)
        #expect(["red", "green", "blue", "alpha"].map { runtime.outputValue(.init(node: split.id, port: $0)) }
                == [.number(color.red), .number(color.green), .number(color.blue), .number(color.alpha)])
    }

    /// A whole file in Display P3: cables between the patches, a splitter's literal read as
    /// Origami stores it, and the same results after saving and reopening.
    @Test func displayP3GraphImportsWithLiveCablesAndSurvivesReopening() throws {
        let (package, warnings) = try OrigamiImport.load(ColorFixture.graph(), sourceProfile: .displayP3)
        #expect(!warnings.contains { $0.contains("not supported") || $0.contains("omitted") }, "\(warnings)")
        let nodes = package.document.graph.nodes
        func node(_ kind: String) throws -> PatchNode { try #require(nodes.first { $0.kind == kind }) }
        for kind in ["origamiHexColor", "origamiColorToHSL", "origamiHSLColor", "origamiColorToHex", "origamiColorToRGB", "origamiRGBColor"] {
            #expect(try node(kind).inputs["colorSpace"] == .text("Display P3"), "\(kind)")
        }
        let toHex = try node("origamiColorToHex"), split = try node("origamiColorToRGB"), build = try node("origamiRGBColor")
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(package.document))
        for document in [package.document, reopened] {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            // #3B5998 → hue and saturation → lightness 0.8, as Origami computes it.
            #expect(runtime.outputValue(.init(node: toHex.id, port: "hex")) == .text("#B6C4E2"))
            // P3 red at half alpha, outside sRGB, splits back to exactly what the file holds.
            #expect(["red", "green", "blue", "alpha"].map { runtime.outputValue(.init(node: split.id, port: $0)) }
                    == [.number(1), .number(0), .number(0), .number(0.5)])
            #expect(runtime.outputValue(.init(node: build.id, port: "color"))
                    == .color(OrigamiColorSpace.displayP3.color(fromSource: ColorValue(red: 1, green: 0, blue: 0, alpha: 0.5))))
        }
    }
}

/// A small ORGM graph of the six color patches.
private enum ColorFixture {
    struct Builder {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

        mutating func number(_ offset: Int, _ value: UInt64, _ size: Int) {
            for index in 0..<size { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
        }
        mutating func table(_ fields: Int, _ present: [Int]) -> Int {
            let vtable = data.count
            data.append(Data(count: 4 + fields * 2))
            let object = data.count
            data.append(Data(count: 8 + fields * 8))
            number(vtable, UInt64(4 + fields * 2), 2)
            number(vtable + 2, UInt64(8 + fields * 8), 2)
            number(object, UInt64(object - vtable), 4)
            for index in present { number(vtable + 4 + index * 2, UInt64(8 + index * 8), 2) }
            return object
        }
        func slot(_ object: Int, _ index: Int) -> Int { object + 8 + index * 8 }
        mutating func link(_ location: Int, _ target: Int) { number(location, UInt64(target - location), 4) }
        mutating func vector(_ count: Int) -> Int {
            let start = data.count
            data.append(Data(count: 4 + count * 4))
            number(start, UInt64(count), 4)
            return start
        }
        mutating func string(_ text: String) -> Int {
            let start = data.count, bytes = Array(text.utf8)
            data.append(Data(count: 4))
            number(start, UInt64(bytes.count), 4)
            data.append(contentsOf: bytes)
            data.append(0)
            return start
        }
    }

    enum Literal {
        case number(Double), text(String), color(Double, Double, Double, Double)
    }

    struct PortSpec {
        let id: UInt64, tag: UInt64, name: String, type: UInt64
        var literal: Literal? = nil
    }

    static func graph(color: ColorValue = .init(red: 1, green: 0, blue: 0, alpha: 0.5)) -> Data {
        var b = Builder()
        let root = b.table(5, [1, 4])
        b.number(0, UInt64(root), 4)
        b.number(b.slot(root, 1), 132, 4)
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let numbers = ["Red", "Green", "Blue", "Alpha"]
        let hsl = ["Hue", "Saturation", "Lightness", "Alpha"]
        let patches: [(UInt64, UInt64, String, [PortSpec], [PortSpec])] = [
            (1, 8010, "builtin.color.hex", [PortSpec(id: 11, tag: 1, name: "Hex", type: 11, literal: .text("#3B5998"))],
             [PortSpec(id: 12, tag: 11, name: "Color", type: 30)]),
            (2, 8009, "builtin.color.toHsl", [PortSpec(id: 21, tag: 1, name: "", type: 30, literal: .color(0, 0, 0, 1))],
             (0..<4).map { PortSpec(id: 22 + UInt64($0), tag: 11 + UInt64($0), name: hsl[$0], type: 0) }),
            (3, 8007, "builtin.color.hsl",
             (0..<4).map { PortSpec(id: 31 + UInt64($0), tag: 1 + UInt64($0), name: hsl[$0], type: 0, literal: .number([0.5, 1, 0.8, 1][$0])) },
             [PortSpec(id: 35, tag: 1, name: "", type: 30)]),
            (4, 8011, "builtin.color.toHex", [PortSpec(id: 41, tag: 1, name: "Color", type: 30, literal: .color(0, 0, 0, 1))],
             [PortSpec(id: 42, tag: 11, name: "Hex", type: 11)]),
            (5, 8008, "builtin.color.toRgb",
             [PortSpec(id: 51, tag: 1, name: "Color", type: 30, literal: .color(color.red, color.green, color.blue, color.alpha))],
             (0..<4).map { PortSpec(id: 52 + UInt64($0), tag: 11 + UInt64($0), name: numbers[$0], type: 0) }),
            (6, 8006, "builtin.color.rgb",
             (0..<4).map { PortSpec(id: 61 + UInt64($0), tag: 1 + UInt64($0), name: numbers[$0], type: 0, literal: .number($0 == 3 ? 1 : 0)) },
             [PortSpec(id: 65, tag: 11, name: "Color", type: 30)]),
        ]
        let list = b.vector(patches.count)
        b.link(b.slot(graph, 9), list)
        for (index, (id, builtin, prototype, inputs, outputs)) in patches.enumerated() {
            let patch = b.table(7, [0, 1, 2, 4, 5, 6])
            b.link(list + 4 + index * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            let prototypeName = b.string(prototype)
            b.link(b.slot(patch, 2), prototypeName)
            let name = b.string(prototype)
            b.link(b.slot(patch, 4), name)
            for (side, ports) in [(5, inputs), (6, outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(patch, side), vector)
                for (position, spec) in ports.enumerated() {
                    let port = b.table(5, spec.literal == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
                    b.link(vector + 4 + position * 4, port)
                    b.number(b.slot(port, 0), spec.id, 8)
                    b.number(b.slot(port, 1), spec.tag, 8)
                    let portName = b.string(spec.name)
                    b.link(b.slot(port, 2), portName)
                    let info = b.table(2, [0, 1])
                    b.link(b.slot(port, 3), info)
                    b.number(b.slot(info, 0), spec.type, 1)
                    b.number(b.slot(info, 1), spec.type == 0 ? 6 : 0, 1)
                    switch spec.literal {
                    case let .number(value)?:
                        let table = b.table(2, [0, 1])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 1), value.bitPattern, 8)
                    case let .text(text)?:
                        let table = b.table(9, [0, 8])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 0), 11, 1)
                        let string = b.string(text)
                        b.link(b.slot(table, 8), string)
                    case let .color(r, g, bl, a)?:
                        // A VEC4 spanning slots 4–7 of an eight-slot value table.
                        let table = b.table(8, [0, 4])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 0), 30, 1)
                        for (offset, component) in [r, g, bl, a].enumerated() {
                            b.number(b.slot(table, 4) + offset * 8, component.bitPattern, 8)
                        }
                    case nil: break
                    }
                }
            }
        }
        let cables: [((UInt64, UInt64), (UInt64, UInt64))] = [
            ((1, 12), (2, 21)), ((2, 22), (3, 31)), ((2, 23), (3, 32)), ((3, 35), (4, 41)),
            ((5, 52), (6, 61)), ((5, 55), (6, 64)),
        ]
        let cableList = b.vector(cables.count)
        b.link(b.slot(graph, 10), cableList)
        for (index, (from, to)) in cables.enumerated() {
            let cable = b.table(4, [0, 1, 2, 3])
            b.link(cableList + 4 + index * 4, cable)
            b.number(b.slot(cable, 0), from.0, 8)
            b.number(b.slot(cable, 1), from.1, 8)
            b.number(b.slot(cable, 2), to.0, 8)
            b.number(b.slot(cable, 3), to.1, 8)
        }
        return b.data
    }
}
