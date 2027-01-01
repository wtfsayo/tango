import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// An imported Layer Info keeps its Scale output, and Scale cabled into a view's Scale
/// gives it X, as Origami does when a VEC3 reaches a scalar.
@MainActor
@Suite struct OrigamiLayerInfoImportTests {
    @Test func layerInfoScaleDrivesAnotherViewsScale() throws {
        let result = try OrigamiImport.load(Self.graph())
        let document = result.package.document
        #expect(!result.warnings.contains { $0.contains("connection") }, "\(result.warnings)")
        let source = try #require(document.screen.children.first { $0.name == "Source" })
        let target = try #require(document.screen.children.first { $0.name == "Target" })
        #expect(source.value(.scale) == .number(1.5))
        let info = try #require(document.graph.nodes.first { $0.kind == "origamiLayerInfo" })
        #expect(info.layerID == source.id)
        let view = try #require(document.graph.viewNode(layer: target.id))
        let into = try #require(document.graph.connection(into: PortRef(node: view.id, port: LayerProperty.scale.rawValue)))
        let split = try #require(document.graph.node(into.from.node))
        #expect(split.kind == "split3D" && into.from.port == "x")
        #expect(document.graph.connection(into: PortRef(node: split.id, port: "vector"))?.from == PortRef(node: info.id, port: "scale"))

        let reopened = try PaperModel.Document.decode(from: document.encoded())
        #expect(reopened.graph.connections == document.graph.connections)
        let runtime = Runtime(document: reopened)
        let scale = PortRef(node: info.id, port: "scale")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(scale) == [.array([.number(1), .number(-10000), .number(-10000)])])
        #expect(runtime.resolved.find(target.id)?.scale == 1)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(scale) == [.array([.number(1.5), .number(1.5), .number(1.5)])])
        #expect(runtime.resolved.find(target.id)?.scale == 1.5)
    }

    /// Two layers, Source at Scale (1.5, follow, follow) and Target, and a Layer Info reading
    /// Source whose Scale (tag 1003) is cabled into Target's Scale.
    static func graph() -> Data {
        var b = Builder()
        let root = b.table(5, [3, 4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)

        // Layer Info's Layer input (port 80) picks layer 42.
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 80, 8)
        let reference = b.table(11, [0, 10])
        b.link(b.slot(entry, 1), reference)
        b.number(b.slot(reference, 0), 13, 1)
        let object = b.table(5, [0, 4])
        b.link(b.slot(reference, 10), object)
        b.number(b.slot(object, 0), 4, 1)
        b.number(b.slot(object, 4), 42, 8)

        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(2)
        b.link(b.slot(hierarchy, 1), children)
        for (index, id) in [42, 43].enumerated() {
            let child = b.table(3, [0])
            b.link(children + 4 * (index + 1), child)
            b.number(b.slot(child, 0), UInt64(id), 8)
        }

        let patches = b.vector(3)
        b.link(b.slot(patch, 9), patches)
        func add(_ index: Int, id: UInt64, builtin: UInt64, name: String, inputs: Int, outputs: Int) -> (Int, Int) {
            let node = b.table(11, [0, 1, 4, 5, 6])
            b.link(patches + 4 * (index + 1), node)
            b.number(b.slot(node, 0), id, 8)
            b.number(b.slot(node, 1), builtin, 2)
            let label = b.string(name)
            b.link(b.slot(node, 4), label)
            let ins = b.vector(inputs), outs = b.vector(outputs)
            b.link(b.slot(node, 5), ins)
            b.link(b.slot(node, 6), outs)
            return (ins, outs)
        }
        func port(_ location: Int, id: UInt64, name: String, type: UInt64, subtype: UInt64, tag: UInt64) -> Int {
            let port = b.table(5, [0, 1, 2, 3])
            b.link(location, port)
            b.number(b.slot(port, 0), id, 8)
            b.number(b.slot(port, 1), tag, 8)
            let label = b.string(name)
            b.link(b.slot(port, 2), label)
            let info = b.table(2, [0, 1])
            b.number(b.slot(info, 0), type, 1)
            b.number(b.slot(info, 1), subtype, 1)
            b.link(b.slot(port, 3), info)
            return port
        }

        let (sourceInputs, _) = add(0, id: 42, builtin: 7000, name: "Source", inputs: 1, outputs: 0)
        let sourceScale = b.table(5, [0, 1, 2, 3, 4])
        b.link(sourceInputs + 4, sourceScale)
        b.number(b.slot(sourceScale, 0), 90, 8)
        b.number(b.slot(sourceScale, 1), 13, 8)
        let scaleName = b.string("Scale")
        b.link(b.slot(sourceScale, 2), scaleName)
        let scaleInfo = b.table(2, [0, 1])
        b.number(b.slot(scaleInfo, 0), 2, 1)
        b.number(b.slot(scaleInfo, 1), 6, 1)
        b.link(b.slot(sourceScale, 3), scaleInfo)
        let vector = b.table(6, [0, 3])
        b.number(b.slot(vector, 0), 2, 1)
        for (component, value) in [1.5, -10000, -10000].enumerated() {
            b.number(b.slot(vector, 3) + component * 8, value.bitPattern, 8)
        }
        b.link(b.slot(sourceScale, 4), vector)

        let (targetInputs, _) = add(1, id: 43, builtin: 7000, name: "Target", inputs: 1, outputs: 0)
        _ = port(targetInputs + 4, id: 91, name: "Scale", type: 2, subtype: 6, tag: 13)

        let (infoInputs, infoOutputs) = add(2, id: 44, builtin: 7100, name: "Layer Info", inputs: 1, outputs: 1)
        _ = port(infoInputs + 4, id: 80, name: "Layer", type: 13, subtype: 1, tag: 100)
        _ = port(infoOutputs + 4, id: 83, name: "Scale", type: 2, subtype: 6, tag: 1003)

        let cables = b.vector(1)
        b.link(b.slot(patch, 10), cables)
        let cable = b.table(4, [0, 1, 2, 3])
        b.link(cables + 4, cable)
        b.number(b.slot(cable, 0), 44, 8)
        b.number(b.slot(cable, 1), 83, 8)
        b.number(b.slot(cable, 2), 43, 8)
        b.number(b.slot(cable, 3), 91, 8)
        return b.data
    }

    /// Writes the few FlatBuffer shapes an ORGM graph needs.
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
}
