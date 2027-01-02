import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// An imported view's Scale vector (LayerPorts::Scale: VEC3, auto marker -10000, Y and Z
/// following X) becomes three editable inputs, literal or cabled.
@Suite struct OrigamiLayerScaleImportTests {
    private func axes(_ document: PaperModel.Document, _ layer: LayerID) throws -> SIMD3<Double> {
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 1.0 / 60)
        return try #require(runtime.resolved.find(layer)?.scaleAxes)
    }

    @Test func literalYIsKeptAndEditableAfterReopening() throws {
        let result = try OrigamiImport.load(Self.graph(scale: [2, 0.5, -10000]))
        #expect(!result.warnings.contains { $0.contains("scale") || $0.contains("Scale") }, "\(result.warnings)")
        let store = DocumentStore(package: result.package)
        let card = try #require(store.document.screen.children.first)
        #expect(card.value(.scale) == .number(2) && card.properties[.scaleY] == .number(0.5))
        #expect(card.inputs.contains(ViewInput(.scaleY)))
        #expect(try axes(store.document, card.id) == SIMD3(2, 0.5, 2))
        store.setProperty(.scaleY, of: card.id, to: .number(0.75))
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.screen.children.first?.properties[.scaleY] == .number(0.75))
        #expect(try axes(reopened, card.id) == SIMD3(2, 0.75, 2))
    }

    @Test func autoYFollowsAnEditedX() throws {
        let result = try OrigamiImport.load(Self.graph(scale: [1.5, -10000, -10000]))
        let store = DocumentStore(package: result.package)
        let card = try #require(store.document.screen.children.first)
        #expect(card.properties[.scaleY] == nil)
        #expect(card.properties[.scaleZ] == nil)
        store.setProperty(.scale, of: card.id, to: .number(3))
        #expect(try axes(store.document, card.id) == SIMD3(3, 3, 3))
    }

    @Test func explicitDepthStaysIndependentEvenWhenItMatchesX() throws {
        let result = try OrigamiImport.load(Self.graph(scale: [2, -10000, 2]))
        let store = DocumentStore(package: result.package)
        let card = try #require(store.document.screen.children.first)
        #expect(card.inputs.contains(ViewInput(.scaleZ)))
        #expect(card.properties[.scaleZ] == .number(2))
        store.setProperty(.scale, of: card.id, to: .number(3))
        #expect(try axes(store.document, card.id) == SIMD3(3, 3, 2))
        store.setProperty(.scaleZ, of: card.id, to: .number(-0.5))
        #expect(try axes(store.document, card.id) == SIMD3(3, 3, -0.5))
    }

    @Test func sceneViewAxesStaySeparateFromObjectScaleAfterReopening() throws {
        let result = try OrigamiImport.load(Self.graph(scale: [-2, 0.5, -10000], builtin: 14000))
        #expect(!result.warnings.contains { $0.contains("Nonuniform scale") }, "\(result.warnings)")
        let store = DocumentStore(package: result.package)
        let view = try #require(store.document.screen.children.first { $0.scene != nil })
        #expect(view.inputs.contains(ViewInput(.scaleY)) && view.inputs.contains(ViewInput(.scaleZ)))
        #expect(try axes(store.document, view.id) == SIMD3(-2, 0.5, -2))
        store.setProperty(.scale, of: view.id, to: .number(3))
        #expect(try axes(store.document, view.id) == SIMD3(3, 0.5, 3))
        store.setProperty(.scaleZ, of: view.id, to: .number(-4))

        let box = SceneObject(id: "box", name: "Box", shape: .box, values: ["scale": .number(5), "scaleY": .number(6)])
        var document = store.document
        document.screen.update(view.id) { $0.scene?.objects.append(box) }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let resolved = try #require(runtime.resolved.find(view.id))
        #expect(resolved.scaleAxes == SIMD3(3, 0.5, -4))
        let object = try #require(resolved.scene?.object(box.id))
        #expect(SceneMath.size(of: object) == SIMD3(5, 6, 5))

        var native = Layer(name: "Native", kind: .view)
        native.scene = SceneUse(objects: [box], values: [:])
        #expect(!native.inputs.contains(ViewInput(.scaleY)) && !native.inputs.contains(ViewInput(.scaleZ)))
    }

    @Test(arguments: [UInt64(2), 1, 0], [UInt64(7000), 14000])
    func cableDrivesEachAxis(type: UInt64, builtin: UInt64) throws {
        let result = try OrigamiImport.load(Self.graph(scale: [1, 0.25, 4], source: type, builtin: builtin))
        #expect(!result.warnings.contains { $0.contains("omitted") || $0.contains("could not be represented") }, "\(result.warnings)")
        #expect(!result.warnings.contains { $0.contains("Scale") }, "\(result.warnings)")
        let store = DocumentStore(package: result.package)
        let card = try #require(store.document.screen.children.first)
        let view = try #require(store.document.graph.viewNode(layer: card.id))
        let source = try #require(store.document.graph.nodes.first { $0.name == "Source" })
        let scaleY = PortRef(node: view.id, port: LayerProperty.scaleY.rawValue)
        #expect(store.document.graph.connection(into: scaleY) != nil)
        let scaleZ = PortRef(node: view.id, port: LayerProperty.scaleZ.rawValue)
        let depth = try #require(store.document.graph.connection(into: scaleZ))
        switch type {
        case 2:
            store.setLiteral(.array([.number(2), .number(0.5), .number(1)]), node: source.id, port: "value")
            #expect(try axes(store.document, card.id) == SIMD3(2, 0.5, 1))
            store.setLiteral(.array([.number(-2), .number(-10000), .number(-0.75)]), node: source.id, port: "value")
            #expect(try axes(store.document, card.id) == SIMD3(-2, -2, -0.75))
            store.setLiteral(.array([.number(3), .number(-10000), .number(-10000)]), node: source.id, port: "value")
            #expect(try axes(store.document, card.id) == SIMD3(3, 3, 3))
        case 1:
            store.setLiteral(.point(Point2(x: 2, y: 0.5)), node: source.id, port: "value")
            #expect(try axes(store.document, card.id) == SIMD3(2, 0.5, 0))
            store.setLiteral(.number(0.75), node: depth.from.node, port: "value")
            #expect(try axes(store.document, card.id) == SIMD3(2, 0.5, 0.75))
        default:
            // A number replaces both independent literals.
            store.setLiteral(.number(2), node: source.id, port: "value")
            #expect(try axes(store.document, card.id) == SIMD3(2, 2, 2))
        }
        var document = store.document
        document.graph.disconnect(input: PortRef(node: view.id, port: LayerProperty.scale.rawValue))
        document.graph.disconnect(input: scaleY)
        document.graph.disconnect(input: scaleZ)
        #expect(try axes(document, card.id) == SIMD3(1, 0.25, 4))
    }

    /// A Layer or 3D Scene with a 100 × 40 Size and a Scale vector, and optionally
    /// a Value patch “Source” of Origami type `source` cabled into that Scale.
    static func graph(scale: [Double], source: UInt64? = nil, builtin: UInt64 = 7000) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let patch = b.table(11, source == nil ? [3, 9] : [3, 9, 10])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(source == nil ? 1 : 2)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let layerHierarchy = b.table(3, [0])
        b.link(children + 4, layerHierarchy)
        b.number(b.slot(layerHierarchy, 0), 42, 8)

        let layer = b.table(11, [0, 1, 4, 5])
        b.link(patches + 4, layer)
        b.number(b.slot(layer, 0), 42, 8)
        b.number(b.slot(layer, 1), builtin, 2)
        let name = b.string("Card")
        b.link(b.slot(layer, 4), name)
        let inputs = b.vector(2)
        b.link(b.slot(layer, 5), inputs)
        let size = OrigamiFixture.sizePort(&b, id: 99, name: "Size", widthMode: 0, width: 100, heightMode: 0, height: 40)
        b.link(inputs + 4, size)
        let port = b.table(5, [0, 1, 2, 3, 4])
        b.link(inputs + 8, port)
        b.number(b.slot(port, 0), 98, 8)
        b.number(b.slot(port, 1), 13, 8)
        let label = b.string("Scale")
        b.link(b.slot(port, 2), label)
        let info = OrigamiFixture.typeInfo(&b, type: 2)
        b.link(b.slot(port, 3), info)
        let value = b.table(6, [0, 3])
        b.link(b.slot(port, 4), value)
        b.number(b.slot(value, 0), 2, 1)
        for (axis, component) in scale.enumerated() {
            b.number(b.slot(value, 3) + 8 * axis, component.bitPattern, 8)
        }

        guard let source else { return b.data }
        let relay = b.table(11, [0, 1, 4, 5, 6])
        b.link(patches + 8, relay)
        b.number(b.slot(relay, 0), 43, 8)
        b.number(b.slot(relay, 1), 4001, 2)
        let relayName = b.string("Source")
        b.link(b.slot(relay, 4), relayName)
        for (side, id) in [(5, UInt64(431)), (6, UInt64(439))] {
            let ports = b.vector(1)
            b.link(b.slot(relay, side), ports)
            let port = b.table(4, [0, 2, 3])
            b.link(ports + 4, port)
            b.number(b.slot(port, 0), id, 8)
            let portName = b.string("Value")
            b.link(b.slot(port, 2), portName)
            let type = OrigamiFixture.typeInfo(&b, type: source)
            b.link(b.slot(port, 3), type)
        }
        let cables = b.vector(1)
        b.link(b.slot(patch, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (43, 439), to: (42, 98))
        return b.data
    }
}
