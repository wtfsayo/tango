import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiConvertPositionImportTests {
    private func reopened(legacy: Bool = false, destination: UInt64 = 2, axes: [Double]? = nil) throws -> PaperModel.Document {
        let imported = try OrigamiImport.load(Self.graph(legacy: legacy, destination: destination, axes: axes))
        #expect(!imported.warnings.contains { $0.contains("connection") }, "\(imported.warnings)")
        var document = imported.package.document
        for layer in document.screen.children {
            document.screen.update(layer.id) {
                $0.set(.anchor, .point(.zero))
                $0.set(.pivot, .point(.zero))
                $0.set(.size, .size(layer.name == "Source" ? Size2(width: 40, height: 80) : Size2(width: 20, height: 10)))
            }
        }
        return try PaperModel.Document.decode(from: document.encoded())
    }

    @Test(arguments: [false, true])
    func bothAnchorsAndAllThreeCabledAxesSurviveEdits(legacy: Bool) throws {
        var document = try reopened(legacy: legacy)
        let source = try #require(document.screen.children.first { $0.name == "Source" })
        let result = try #require(document.screen.children.first { $0.name == "Result" })
        let flag = try #require(document.graph.nodes.first { $0.name == "Failed" })
        let runtime = Runtime(document: document)
        let failed = PortRef(node: flag.id, port: "value")
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(failed) == .bool(true))
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(failed) == .bool(false))
        #expect(runtime.resolved.find(result.id)?.position == Point2(x: 108, y: 34))
        #expect(runtime.resolved.find(result.id)?.positionZ == 5)

        document.screen.update(source.id) { $0.set(.scale, .number(2)) }
        runtime.update(document: try PaperModel.Document.decode(from: document.encoded()))
        #expect(runtime.settle(within: 1))
        #expect(runtime.resolved.find(result.id)?.position == Point2(x: 131, y: 58))
        #expect(runtime.resolved.find(result.id)?.positionZ == 10)
    }

    @Test(arguments: [[7.0, 9], [7.0, 9, -11]])
    func missingParentKeepsErrorAndPositionCablesAndRecovers(axes: [Double]) throws {
        var document = try reopened(destination: 999, axes: axes)
        let convert = try #require(document.graph.nodes.first { $0.kind == "origamiConvertPosition" })
        let result = try #require(document.screen.children.first { $0.name == "Result" })
        let flag = try #require(document.graph.nodes.first { $0.name == "Failed" })
        let runtime = Runtime(document: document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(.init(node: flag.id, port: "value")) == .bool(true))
        #expect(runtime.resolved.find(result.id)?.position == .zero)
        #expect(runtime.resolved.find(result.id)?.positionZ == 0)
        let destination = try #require(document.screen.children.first { $0.name == "Destination" })
        document.graph.update(convert.id) { $0.inputs["to"] = .text(destination.id.uuidString) }
        runtime.update(document: try PaperModel.Document.decode(from: document.encoded()))
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(.init(node: flag.id, port: "value")) == .bool(false))
        #expect(runtime.resolved.find(result.id)?.position == Point2(x: 112, y: 39))
        #expect(runtime.resolved.find(result.id)?.positionZ == (axes.count == 3 ? -11 : 0))
        document.graph.disconnect(input: .init(node: convert.id, port: "position"))
        runtime.update(document: document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.resolved.find(result.id)?.position == Point2(x: 108, y: 34))
        #expect(runtime.resolved.find(result.id)?.positionZ == 5)
    }

    @Test func aConversionInsideARepeatedBodyReadsOnlyItsOwnSourceAndDestinationZero() throws {
        var document = try reopened()
        let source = try #require(document.screen.children.first { $0.name == "Source" })
        let destination = try #require(document.screen.children.first { $0.name == "Destination" })
        let fromView = try #require(document.graph.viewNode(layer: source.id))
        let toView = try #require(document.graph.viewNode(layer: destination.id))
        let convert = try #require(document.graph.nodes.first { $0.kind == "origamiConvertPosition" })
        let body = UUID()
        var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)],
                              valueType: .number, layerID: source.id)
        input.origamiBodies = [body]
        let boundary = document.graph.add(input)
        document.graph.update(convert.id) { $0.origamiBodies = [body] }
        let positions = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(10), "value1": .number(80)],
                                                    valueType: .number, inputCount: 2))
        document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: boundary, port: "value"))
        document.graph.connect(from: .init(node: boundary, port: "value"), to: .init(node: fromView.id, port: "x"))
        document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: toView.id, port: "x"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        #expect(runtime.settle(within: 1))
        let output = PortRef(node: convert.id, port: "position")
        #expect(runtime.outputValues(output) == [18, 88].map { .array([.number($0), .number(34), .number(5)]) })
        document.graph.update(positions) { $0.inputs["value1"] = .number(110) }
        runtime.update(document: document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValues(output) == [18, 118].map { .array([.number($0), .number(34), .number(5)]) })
    }

    @Test func nestedConversionsFollowTheFlattenedSourceAfterResizingTheInnerLoop() throws {
        var document = try reopened()
        let source = try #require(document.screen.children.first { $0.name == "Source" })
        let view = try #require(document.graph.viewNode(layer: source.id))
        let convert = try #require(document.graph.nodes.first { $0.kind == "origamiConvertPosition" })
        let bodies = [UUID(), UUID()]
        document.graph.update(convert.id) { $0.origamiBodies = bodies }
        func loop(_ numbers: [Double]) -> NodeID {
            document.graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array(numbers.map(Value.number))],
                                         valueType: .number))
        }
        let positions = loop([10, 20, 30, 40, 50, 60])
        document.graph.connect(from: .init(node: positions, port: "value"), to: .init(node: view.id, port: "x"))
        let sizes = [loop([1, 2]), loop([1, 2, 3])]
        for depth in bodies.indices {
            var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)],
                                  valueType: .number)
            input.origamiBodies = Array(bodies[...depth])
            let boundary = document.graph.add(input)
            document.graph.connect(from: .init(node: sizes[depth], port: "value"), to: .init(node: boundary, port: "value"))
        }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func convertedX() -> [Double] {
            runtime.outputValues(.init(node: convert.id, port: "position")).compactMap { $0.arrayValue.first?.numberValue }
        }
        #expect(runtime.settle(within: 1))
        // The cable replaces X. Add the point and source anchor, then subtract the destination and its anchor.
        let offset = 3.0 + 40 * 0.5 - 10 - 20 * 0.25
        #expect(convertedX() == [10, 20, 30, 40, 50, 60].map { $0 + offset })
        document.graph.update(sizes[1]) { $0.inputs["array"] = .array([.number(1), .number(2)]) }
        runtime.update(document: document)
        #expect(runtime.settle(within: 1))
        #expect(convertedX() == [10, 20, 30, 40].map { $0 + offset })
    }

    // The conversion has no display names. The tagged version omits even its
    // TypeInfo; the old version supplies only the prototype and declaration order.
    private static func graph(legacy: Bool, destination: UInt64, axes: [Double]?) -> Data {
        var b = OrigamiFixture.Builder()
        let file = b.file([3, 4]), graph = b.table(11, [3, 9, 10])
        b.link(b.slot(file, 4), graph)
        let hierarchy = b.table(2, [1]), children = b.vector(3)
        b.link(b.slot(graph, 3), hierarchy)
        b.link(b.slot(hierarchy, 1), children)
        for i in 1...3 {
            let layer = b.table(1, [0])
            b.link(children + 4 * i, layer)
            b.number(b.slot(layer, 0), UInt64(i), 8)
        }
        let list = b.vector(axes == nil ? 6 : 7)
        b.link(b.slot(graph, 9), list)
        func patch(_ id: Int, _ builtin: UInt64, _ name: String) -> Int {
            let p = b.table(7, builtin == 0 ? [0, 2, 4, 5, 6] : [0, 1, 4, 5, 6])
            b.link(list + 4 * id, p)
            b.number(b.slot(p, 0), UInt64(id), 8)
            if builtin == 0 {
                let prototype = b.string("builtin.layer.convertPosition")
                b.link(b.slot(p, 2), prototype)
            } else { b.number(b.slot(p, 1), builtin, 2) }
            let label = b.string(name)
            b.link(b.slot(p, 4), label)
            return p
        }
        typealias Port = (id: UInt64, tag: UInt64, type: UInt64?, literal: [Double]?)
        func ports(_ patch: Int, _ slot: Int, _ specs: [Port]) {
            let list = b.vector(specs.count)
            b.link(b.slot(patch, slot), list)
            for (index, spec) in specs.enumerated() {
                let port = b.table(5, [0, 1] + (spec.type == nil ? [] : [3]) + (spec.literal == nil ? [] : [4]))
                b.link(list + 4 * (index + 1), port)
                b.number(b.slot(port, 0), spec.id, 8)
                b.number(b.slot(port, 1), spec.tag, 8)
                if let type = spec.type {
                    let info = OrigamiFixture.typeInfo(&b, type: type, subtype: type == 13 ? 1 : 0)
                    b.link(b.slot(port, 3), info)
                }
                if let axes = spec.literal {
                    let slot = axes.count, raw = b.table(6, [0, slot])
                    b.link(b.slot(port, 4), raw)
                    b.number(b.slot(raw, 0), UInt64(slot - 1), 1)
                    for (i, axis) in axes.enumerated() { b.number(b.slot(raw, slot + i), axis.bitPattern, 8) }
                }
            }
        }
        for (i, name) in ["Source", "Destination", "Result"].enumerated() {
            let node = patch(i + 1, 7000, name)
            ports(node, 5, [(UInt64(i + 1) * 10, 2, 2, i == 0 ? [100, 20, 0] : [10, 5, 0])])
            ports(node, 6, [])
        }
        let conversion = patch(4, legacy ? 0 : 7112, "Conversion")
        let inputs: [Port] = [(41, 1002, nil, nil), (42, 1000, nil, [3, 4, 5]), (43, 1001, nil, [0.5, 0.25]),
                              (44, 1003, nil, nil), (45, 1004, nil, [0.25, 0.5])]
        ports(conversion, 5, legacy ? inputs.map { ($0.id, 0, nil, $0.literal) } : [inputs[4], inputs[2], inputs[3], inputs[0], inputs[1]])
        ports(conversion, 6, legacy ? [(46, 0, nil, nil), (47, 0, nil, nil)] : [(47, 2001, nil, nil), (46, 2000, nil, nil)])
        let flag = patch(5, 4001, "Failed")
        ports(flag, 5, [(51, 1, 5, nil)])
        ports(flag, 6, [(52, 2, 5, nil)])
        let parent = patch(6, 4001, "Parent")
        ports(parent, 5, [(61, 1, 13, nil)])
        ports(parent, 6, [(62, 2, 13, nil)])
        let map = b.table(1, [0]), entries = b.vector(2)
        b.link(b.slot(file, 3), map)
        b.link(b.slot(map, 0), entries)
        for (index, id) in [UInt64(1), destination].enumerated() {
            let entry = b.table(2, [0, 1]), raw = b.table(11, [0, 10]), object = b.table(5, [0, 4])
            b.link(entries + 4 * (index + 1), entry)
            b.number(b.slot(entry, 0), index == 0 ? 61 : 44, 8)
            b.link(b.slot(entry, 1), raw)
            b.number(b.slot(raw, 0), 13, 1)
            b.link(b.slot(raw, 10), object)
            b.number(b.slot(object, 0), 4, 1)
            b.number(b.slot(object, 4), id, 8)
        }
        var links: [(UInt64, UInt64)] = [(62, 41), (46, 30), (47, 51)]
        if let axes {
            let point = patch(7, 4001, "Point")
            let type = UInt64(axes.count - 1)
            ports(point, 5, [(71, 1, type, axes)])
            ports(point, 6, [(72, 2, type, nil)])
            links.append((72, 42))
        }
        let cables = b.vector(links.count)
        b.link(b.slot(graph, 10), cables)
        for (i, link) in links.enumerated() {
            OrigamiFixture.cable(&b, vector: cables, index: i, from: (link.0 / 10, link.0), to: (link.1 / 10, link.1))
        }
        return b.data
    }
}
