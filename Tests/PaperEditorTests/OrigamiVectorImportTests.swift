import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiVectorImportTests {
    @Test func taggedComponentsKeepTheirValuesAndCablesAfterReopening() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        #expect(!imported.warnings.contains { $0.contains("omitted") })
        var document = imported.package.document
        func node(_ kind: String) throws -> PatchNode { try #require(document.graph.nodes.first { $0.kind == kind }) }
        let make = try node("origamiMakeVec4"), get = try node("origamiGetVec4")
        let spacing = try node("origamiMakeSpacingVec2"), split = try node("origamiGetSpacingVec2")
        let corners = try node("origamiGetCorners"), edges = try node("origamiGetEdges")
        let layout = try node("origamiSpacingLayout")
        let packed = try node("origamiMakeCorners")
        let axis = PortRef(node: spacing.id, port: "x")
        let vector = PortRef(node: get.id, port: "vector")
        let before = Runtime(document: document)
        before.tick(dt: 0)
        #expect(before.outputValue(.init(node: get.id, port: "w")) == .number(-7.5))
        #expect(before.outputValue(.init(node: layout.id, port: "distribution")) == .text("Space Evenly"))
        #expect(before.outputValue(.init(node: layout.id, port: "amount")) == .number(0))
        let index = try #require(document.graph.nodes.firstIndex { $0.id == make.id })
        document.graph.nodes[index].inputs["w"] = .number(93.5)
        document = try PaperModel.Document.decode(from: document.encoded())
        #expect(document.graph.connection(into: vector)?.from == PortRef(node: make.id, port: "vector"))
        #expect(document.graph.connection(into: axis)?.from == PortRef(node: split.id, port: "y"))
        let after = Runtime(document: document)
        after.tick(dt: 0)
        #expect(after.outputValue(.init(node: get.id, port: "x")) == .number(31))
        #expect(after.outputValue(.init(node: get.id, port: "w")) == .number(93.5))
        #expect(after.outputValues(.init(node: packed.id, port: "vector")) == [0.0, 1, 2].map {
            Value.array([.number(31), .number($0), .number(-10000), .number(93.5)])
        })
        #expect(after.outputValue(.init(node: corners.id, port: "bl")) == .number(-10000))
        #expect(after.outputValue(.init(node: corners.id, port: "br")) == .number(9))
        #expect(after.outputValue(.init(node: edges.id, port: "l")) == .number(-10000))
        #expect(after.outputValue(.init(node: spacing.id, port: "spacing")) == .array([
            .array([.number(2), .number(37)]), .array([.number(1), .number(11)])]))
        document.graph.disconnect(input: vector)
        document.graph.disconnect(input: axis)
        let disconnected = Runtime(document: document)
        disconnected.tick(dt: 0)
        #expect(disconnected.outputValue(.init(node: get.id, port: "w")) == .number(-21))
        #expect(disconnected.outputValue(.init(node: layout.id, port: "amount")) == .number(-4.5))
        #expect(disconnected.outputValue(.init(node: spacing.id, port: "spacing")) == .array([
            .array([.number(0), .number(-4.5)]), .array([.number(1), .number(11)])]))
    }

    @Test(arguments: [OrigamiImport.SourceProfile.sRGB, .displayP3])
    func colorCablesUseTheImportProfileAndKeepAlpha(profile: OrigamiImport.SourceProfile) throws {
        let result = try OrigamiImport.load(Self.fixture(), sourceProfile: profile)
        #expect(!result.warnings.contains { $0.contains("omitted") })
        var document = result.package.document
        let make = try #require(document.graph.nodes.first { $0.kind == "origamiMakeVec4" })
        let split = try #require(document.graph.nodes.first { $0.kind == "origamiColorToVector" })
        let build = try #require(document.graph.nodes.first { $0.kind == "origamiVectorToColor" })
        document.graph.update(make.id) { $0.inputs = ["x": .number(1), "y": .number(0), "z": .number(0), "w": .number(0.375)] }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let space: OrigamiColorSpace = profile == .displayP3 ? .displayP3 : .sRGB
        let expected = space.color(fromSource: ColorValue(red: 1, green: 0, blue: 0, alpha: 0.375))
        #expect(runtime.outputValue(.init(node: build.id, port: "color")) == .color(expected))
        #expect(runtime.outputValue(.init(node: split.id, port: "vector")) == .array([.number(1), .number(0), .number(0), .number(0.375)]))
    }

    @Test(arguments: [OrigamiImport.SourceProfile.sRGB, .displayP3])
    func fourAxisTransitionDrivesAnEditableColorBlend(profile: OrigamiImport.SourceProfile) throws {
        let result = try OrigamiImport.load(Self.fixture(), sourceProfile: profile)
        #expect(!result.warnings.contains { $0.contains("omitted") || $0.contains("bound property directly") })
        var document = result.package.document
        let make = try #require(document.graph.nodes.first { $0.kind == "origamiMakeVec4" })
        let transition = try #require(document.graph.nodes.first { $0.kind == "transition4D" })
        let combiner = try #require(document.graph.nodes.first { $0.kind == "origamiCombiner" })
        document.graph.update(make.id) { $0.inputs = ["x": .number(1), "y": .number(0), "z": .number(0), "w": .number(0.25)] }
        let space: OrigamiColorSpace = profile == .displayP3 ? .displayP3 : .sRGB
        for offset in [false, true] {
            document.graph.update(combiner.id) { $0.inputs["type"] = .number(offset ? 1 : 0) }
            let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
            runtime.tick(dt: 0)
            #expect(runtime.outputValue(.init(node: transition.id, port: "value")) ==
                .array([.number(0.5), .number(0), .number(0.5), .number(0.625)]))
            let expected = ColorValue(red: 0.25, green: offset ? 1 : 0.5, blue: 0.25, alpha: offset ? 1.3125 : 0.8125)
            #expect(runtime.outputValue(.init(node: combiner.id, port: "value")) == .color(space.color(fromSource: expected)))
        }
    }

    @Test func shuffledPointSizeAndDepthPortsUseSourceTags() throws {
        typealias Port = OrigamiGraph.SourcePort
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2, 3, 4]
        for (index, type) in [UInt64(1), 2].enumerated() {
            let make = UInt64(index + 1), split = make + 2
            let input = Port(id: 1, name: "", type: type, subtype: 2, tag: 100)
            let components = (1...(index + 2)).reversed().map { i in
                Port(id: UInt64(i + 1), name: "", defaultValue: .number(Double(i)), type: 0, tag: UInt64(i))
            }
            graph.patches[make] = .init(builtin: 7999 + type, prototype: "", name: "", inputs: components, outputs: [input])
            graph.patches[split] = .init(builtin: 8002 + type, prototype: "", name: "", inputs: [input], outputs: components.map {
                var output = $0
                output.tag += 200
                return output
            })
        }
        try graph.createNodes()
        #expect(graph.nodes[1]?.inputs["width"] == .number(1))
        #expect(graph.nodes[1]?.inputs["height"] == .number(2))
        #expect(graph.ports[3]?[3] == "height")
        #expect(graph.nodes[2]?.inputs["z"] == .number(3))
        #expect(graph.ports[4]?[4] == "z")
    }

    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4]), graph = b.table(11, [9, 10]), nodes = b.vector(14)
        b.link(b.slot(root, 4), graph)
        b.link(b.slot(graph, 9), nodes)
        enum Literal {
            case number(Double), vector([Double]), axis(UInt64, Double), pair
        }
        func literal(_ value: Literal) -> Int {
            switch value {
            case let .number(n): return OrigamiFixture.numberValue(&b, n)
            case let .vector(parts):
                let v = b.table(8, [0, 4])
                b.number(b.slot(v, 0), 3, 1)
                for (i, n) in parts.enumerated() { b.number(b.slot(v, 4 + i), n.bitPattern, 8) }
                return v
            case let .axis(mode, n):
                let v = b.table(15, [0, 14])
                b.number(b.slot(v, 0), 19, 1)
                let axis = OrigamiFixture.dimensionTable(&b, mode: mode, value: n)
                b.link(b.slot(v, 14), axis)
                return v
            case .pair:
                let v = b.table(16, [0, 15]), pair = b.table(2, [0, 1])
                b.number(b.slot(v, 0), 20, 1)
                b.link(b.slot(v, 15), pair)
                let x = OrigamiFixture.dimensionTable(&b, mode: 1, value: 11)
                let y = OrigamiFixture.dimensionTable(&b, mode: 2, value: 37)
                b.link(b.slot(pair, 0), x)
                b.link(b.slot(pair, 1), y)
                return v
            }
        }
        let map = b.table(1, [0]), entries = b.vector(3)
        b.link(b.slot(root, 3), map)
        b.link(b.slot(map, 0), entries)
        let overrides: [(UInt64, Literal)] = [(21, .vector([8, 6, 2, -21])), (31, .pair), (41, .axis(0, -4.5))]
        for (index, item) in overrides.enumerated() {
            let entry = b.table(2, [0, 1])
            b.link(entries + 4 * (index + 1), entry)
            b.number(b.slot(entry, 0), item.0, 8)
            let value = literal(item.1)
            b.link(b.slot(entry, 1), value)
        }
        typealias Spec = (id: UInt64, tag: UInt64, type: UInt64, subtype: UInt64, value: Literal?)
        func patch(_ id: UInt64, _ builtin: UInt64, _ inputs: [Spec], _ outputs: [Spec]) {
            let p = b.table(7, [0, 1, 5, 6])
            b.link(nodes + 4 * Int(id), p)
            b.number(b.slot(p, 0), id, 8)
            b.number(b.slot(p, 1), builtin, 2)
            for (side, ports) in [(5, inputs), (6, outputs)] {
                let list = b.vector(ports.count)
                b.link(b.slot(p, side), list)
                for (i, spec) in ports.enumerated() {
                    let port = b.table(5, spec.value == nil ? [0, 1, 3] : [0, 1, 3, 4])
                    b.link(list + 4 * (i + 1), port)
                    b.number(b.slot(port, 0), spec.id, 8)
                    b.number(b.slot(port, 1), spec.tag, 8)
                    let info = OrigamiFixture.typeInfo(&b, type: spec.type, subtype: spec.subtype)
                    b.link(b.slot(port, 3), info)
                    if let value = spec.value {
                        let raw = literal(value)
                        b.link(b.slot(port, 4), raw)
                    }
                }
            }
        }
        patch(1, 8002, [(14, 4, 0, 1, .number(-7.5)), (12, 2, 0, 1, .number(2)), (11, 1, 0, 1, .number(31)), (13, 3, 0, 1, .number(6))], [(15, 5, 3, 1, nil)])
        patch(2, 8005, [(21, 100, 3, 1, .vector([0, 0, 0, 0]))], [(24, 204, 0, 1, nil), (22, 201, 0, 1, nil)])
        patch(3, 8014, [(31, 1, 20, 0, nil)], [(33, 200, 19, 0, nil), (32, 100, 19, 0, nil)])
        patch(4, 8013, [(42, 2, 19, 0, .axis(0, 6)), (41, 1, 19, 0, .axis(0, 22))], [(43, 100, 20, 0, nil)])
        patch(5, 8005, [(51, 100, 3, 13, .vector([0, 1, -10000, 9]))], [(52, 203, 0, 13, nil), (53, 204, 0, 13, nil)])
        patch(6, 8005, [(61, 100, 3, 12, .vector([1, 2, 3, -10000]))], [(62, 204, 0, 12, nil)])
        patch(7, 4001, [(71, 1, 20, 0, nil)], [(72, 2, 20, 0, nil)])
        patch(8, 7000, [(81, 407, 20, 0, nil), (82, 401, 6, 0, .number(1))], [])
        patch(9, 8002, [(94, 4, 0, 13, nil), (93, 3, 0, 13, nil), (92, 2, 0, 13, nil), (91, 1, 0, 13, nil)], [(95, 5, 3, 13, nil)])
        patch(10, 10000, [(101, 1, 6, 0, .number(3))], [(102, 2, 6, 0, nil)])
        patch(11, 4001, [(111, 1, 3, 4, nil)], [(112, 2, 3, 4, nil)])
        patch(12, 4001, [(121, 1, 3, 0, nil)], [(122, 2, 3, 0, nil)])
        patch(13, 1007, [(133, 3, 3, 0, .vector([0, 0, 1, 1])), (131, 1, 0, 6, .number(0.5)),
                         (132, 2, 3, 0, nil)], [(134, 100, 3, 0, nil)])
        patch(14, 4018, [(141, 1, 0, 6, .number(0.5)), (142, 3, 3, 4, nil), (143, 4, 6, 2, .number(0)),
                         (144, 2, 3, 4, .vector([0, 1, 0, 1]))], [(145, 100, 3, 4, nil)])
        let links: [(UInt64, UInt64)] = [(15, 111), (112, 121), (15, 21), (33, 41), (32, 42), (43, 71), (72, 81),
                                         (22, 91), (102, 92), (52, 93), (24, 94), (112, 132), (134, 142)]
        let cables = b.vector(links.count)
        b.link(b.slot(graph, 10), cables)
        for (index, link) in links.enumerated() {
            OrigamiFixture.cable(&b, vector: cables, index: index, from: (link.0 / 10, link.0), to: (link.1 / 10, link.1))
        }
        return b.data
    }
}
