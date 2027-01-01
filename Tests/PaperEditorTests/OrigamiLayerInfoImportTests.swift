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
        let source = try #require(document.screen.flattened.first { $0.name == "Source" })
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

    @Test(arguments: [nil, UInt64(0), UInt64(99)])
    func emptyPathReadsDocumentButDanglingPathKeepsItsCables(target: UInt64?) throws {
        let result = try OrigamiImport.load(Self.graph(target: target))
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let info = try #require(document.graph.nodes.first { $0.kind == "origamiLayerInfo" })
        #expect(info.layerID == (target == 99 ? nil : document.screen.id))
        let convert = try #require(document.graph.nodes.first { $0.kind == "origamiConvertPosition" })
        #expect(document.graph.connection(into: .init(node: convert.id, port: "from"))?.from == .init(node: info.id, port: "parent"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: info.id, port: "enabled")) == .bool(target != 99))
        #expect(runtime.outputValue(.init(node: info.id, port: "parent")) == .text(""))
    }

    @Test func parentDrivesConvertPositionAfterReopening() throws {
        let result = try OrigamiImport.load(Self.graph())
        var document = result.package.document
        let container = try #require(document.screen.children.first { $0.name == "Container" })
        let source = try #require(container.children.first { $0.name == "Source" })
        let info = try #require(document.graph.nodes.first { $0.kind == "origamiLayerInfo" })
        #expect(info.layerID == source.id)
        let convert = try #require(document.graph.nodes.first { $0.kind == "origamiConvertPosition" })
        let parent = PortRef(node: info.id, port: "parent")
        document.screen.update(container.id) {
            $0.set(.anchor, .point(.zero))
            $0.set(.position, .point(Point2(x: 37, y: 12)))
        }
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        #expect(reopened.graph.connection(into: PortRef(node: convert.id, port: "from"))?.from == parent)
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(parent) == .text(""))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(parent) == .text(container.id.uuidString))
        #expect(runtime.outputValue(PortRef(node: convert.id, port: "error")) == .bool(false))
        #expect(runtime.outputValue(PortRef(node: convert.id, port: "position")) == .array([.number(37), .number(12), .number(0)]))
    }

    /// Layer Info reads Source inside Container. Scale drives Target and Parent
    /// supplies the source coordinate system for Convert Position.
    static func graph(target layerID: UInt64? = 42) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file(layerID == nil ? [4] : [3, 4])
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)

        if let layerID {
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
            b.number(b.slot(object, 4), layerID, 8)
        }

        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(2)
        b.link(b.slot(hierarchy, 1), children)
        let container = b.table(3, [0, 1])
        b.link(children + 4, container)
        b.number(b.slot(container, 0), 45, 8)
        let nested = b.vector(1)
        b.link(b.slot(container, 1), nested)
        let source = b.table(3, [0])
        b.link(nested + 4, source)
        b.number(b.slot(source, 0), 42, 8)
        let target = b.table(3, [0])
        b.link(children + 8, target)
        b.number(b.slot(target, 0), 43, 8)

        let patches = b.vector(5)
        b.link(b.slot(patch, 9), patches)
        func add(_ index: Int, id: UInt64, builtin: UInt64, name: String, inputs: Int, outputs: Int,
                 prototype: String? = nil) -> (Int, Int) {
            let node = b.table(11, prototype == nil ? [0, 1, 4, 5, 6] : [0, 1, 2, 4, 5, 6])
            if let prototype {
                let value = b.string(prototype)
                b.link(b.slot(node, 2), value)
            }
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

        let (infoInputs, infoOutputs) = add(2, id: 44, builtin: 7100, name: "Layer Info", inputs: 1, outputs: 2)
        _ = port(infoInputs + 4, id: 80, name: "Layer", type: 13, subtype: 1, tag: 100)
        _ = port(infoOutputs + 4, id: 83, name: "Scale", type: 2, subtype: 6, tag: 1003)

        _ = port(infoOutputs + 8, id: 84, name: "Parent", type: 13, subtype: 1, tag: 1004)
        _ = add(3, id: 45, builtin: 7000, name: "Container", inputs: 0, outputs: 0)
        let (convertInputs, _) = add(4, id: 46, builtin: 7112, name: "Convert Position", inputs: 1, outputs: 0,
                                     prototype: "builtin.layer.convertPosition")
        _ = port(convertInputs + 4, id: 92, name: "From Parent", type: 13, subtype: 1, tag: 1002)

        let cables = b.vector(2)
        b.link(b.slot(patch, 10), cables)
        let cable = b.table(4, [0, 1, 2, 3])
        b.link(cables + 4, cable)
        b.number(b.slot(cable, 0), 44, 8)
        b.number(b.slot(cable, 1), 83, 8)
        b.number(b.slot(cable, 2), 43, 8)
        b.number(b.slot(cable, 3), 91, 8)
        let parentCable = b.table(4, [0, 1, 2, 3])
        b.link(cables + 8, parentCable)
        b.number(b.slot(parentCable, 0), 44, 8)
        b.number(b.slot(parentCable, 1), 84, 8)
        b.number(b.slot(parentCable, 2), 46, 8)
        b.number(b.slot(parentCable, 3), 92, 8)
        return b.data
    }
}
