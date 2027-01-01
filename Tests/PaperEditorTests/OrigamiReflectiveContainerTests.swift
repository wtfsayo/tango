import AppKit
import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperEditor

/// Origami's Reflective Container (builtin 7027) and Reflective Element (7028): their typed
/// ports are kept and editable, and a container draws only its element children
/// (RenderStateBuilder.cpp, shouldSkipReflectiveContainerChild). The open-source renderer
/// draws no glass for either.
@MainActor
@Suite struct OrigamiReflectiveContainerTests {
    let red = Value.color(ColorValue(red: 1, green: 0, blue: 0))

    @Test func portsComeInTypedHeldAndCableable() throws {
        var b = OrigamiFixture.Builder()
        let props = OrigamiStructureImportTests.Literal.json(.map([
            ("reflectiveProps", .map([("inputBleedAmount", .float(0.25))])),
        ])).write(&b)
        var graph = OrigamiGraph(data: b.data, assets: [:], sourceProfile: .sRGB)
        graph.patchOrder = [1, 2]
        graph.patches[1] = .init(builtin: 7027, prototype: "private.layer.reflectiveContainer", name: "Glass", inputs: [
            .init(id: 11, name: "Size", defaultValue: .size(.init(width: 200, height: 80)), type: 17, tag: 3),
            .init(id: 12, name: "Background", defaultValue: red, type: 30, tag: 6),
            .init(id: 13, name: "Opacity", defaultValue: .number(0.8), type: 0, tag: 7),
            .init(id: 14, name: "Smoothness", defaultValue: .number(-5), type: 0, tag: 176),
            .init(id: 15, name: "Gaussian Radius", defaultValue: .number(3.5), type: 0, tag: 178),
            .init(id: 16, name: "Props", type: 13, tag: 177),
            .init(id: 17, name: "Stack", defaultValue: .number(1), type: 6, tag: 41),
            .init(id: 18, name: "Cap & Baseline", defaultValue: .bool(true), type: 5, tag: 417),
        ], outputs: [])
        graph.patches[2] = .init(builtin: 7028, prototype: "private.layer.reflectiveElement", name: "Pill", inputs: [
            .init(id: 21, name: "Size", defaultValue: .size(.init(width: 60, height: 40)), type: 17, tag: 3),
            .init(id: 22, name: "Radius", defaultValue: .number(20), type: 0, tag: 24),
            .init(id: 23, name: "Operation", defaultValue: .number(1), type: 6, tag: 179),
            .init(id: 24, name: "Stack", defaultValue: .number(0), type: 6, tag: 41),
        ], outputs: [])
        graph.valueTables[16] = props
        try graph.createNodes()
        let container = try #require(graph.layers[1])
        let element = try #require(graph.layers[2])

        #expect(container.origamiReflective == .container && element.origamiReflective == .element)
        #expect(container.value(.reflectiveTint) == red && container.properties[.fill] == nil)
        #expect(container.value(.reflectiveSmoothness) == .number(0))
        #expect(container.value(.reflectiveGaussianRadius) == .number(3.5))
        #expect(container.value(.reflectiveProps).value(atPath: "reflectiveProps.inputBleedAmount") == .number(0.25))
        #expect(container.value(.sublayerStacking) == .number(1) && container.value(.capBaseline) == .bool(true))
        #expect(container.value(.opacity) == .number(0.8) && container.smoothCorners == true)
        #expect(element.value(.reflectiveOperation) == .number(1) && element.value(.cornerRadius) == .number(20))
        #expect(element.smoothCorners == true)

        for property: LayerProperty in [.reflectiveTint, .reflectiveSmoothness, .reflectiveGaussianRadius, .reflectiveProps, .sublayerStacking, .capBaseline] {
            #expect(container.applicable.contains(property), "\(property)")
        }
        for property: LayerProperty in [.fill, .cornerRadius, .strokeWidth, .scale, .reflectiveOperation] {
            #expect(!container.applicable.contains(property), "\(property)")
        }
        for property: LayerProperty in [.reflectiveOperation, .cornerRadius, .scale, .rotation, .pivot, .sublayerStacking, .shadowRadius] {
            #expect(element.applicable.contains(property), "\(property)")
        }
        for property: LayerProperty in [.fill, .reflectiveTint, .reflectiveProps, .reflectiveSmoothness, .strokeWidth] {
            #expect(!element.applicable.contains(property), "\(property)")
        }
        #expect(!Layer(kind: .view).applicable.contains(.reflectiveSmoothness))

        // Cables into the typed ports reach the view's own inputs.
        #expect(graph.ports[1]?[12] == LayerProperty.reflectiveTint.rawValue)
        #expect(graph.ports[1]?[14] == LayerProperty.reflectiveSmoothness.rawValue)
        #expect(graph.ports[1]?[15] == LayerProperty.reflectiveGaussianRadius.rawValue)
        #expect(graph.ports[1]?[16] == LayerProperty.reflectiveProps.rawValue)
        #expect(graph.ports[1]?[17] == LayerProperty.sublayerStacking.rawValue)
        #expect(graph.ports[2]?[23] == LayerProperty.reflectiveOperation.rawValue)
        let view = try #require(graph.nodes[1])
        let ports = PatchRegistry.standard.ports(for: view).inputs.map(\.id)
        #expect(ports.contains(LayerProperty.reflectiveSmoothness.rawValue) && ports.contains(LayerProperty.reflectiveOperation.rawValue))

        #expect(graph.warnings.contains { $0.contains("“Glass”") && $0.contains("draws no merged glass") }, "\(graph.warnings)")
        #expect(graph.warnings.contains { $0.contains("“Pill”") && $0.contains("adds no shape") }, "\(graph.warnings)")
        #expect(!graph.warnings.contains { $0.contains("approximated") || $0.contains("was not imported") }, "\(graph.warnings)")

        var holder = container
        var stray = Layer(name: "Stray", kind: .view)
        stray.origamiTransform = true
        holder.children = [element, stray]
        graph.noteReflectiveContainerChildren([OrigamiGraph.importedScreen(children: [holder])])
        #expect(graph.warnings.contains { $0.contains("Reflective Container “Glass”") && $0.contains("“Stray”") && !$0.contains("“Pill”") },
                "\(graph.warnings)")
    }

    /// The plain spacer would separate the element and mask if it participated in layout.
    private func scene() -> (document: PaperModel.Document, container: Layer, spacer: Layer, stray: Layer, pill: Layer, mask: Layer) {
        func imported(_ name: String, _ role: Layer.ReflectiveRole?, size: Size2) -> Layer {
            var layer = Layer(name: name, kind: .view, properties: [.size: .size(size)])
            layer.origamiTransform = true
            layer.origamiReflective = role
            if role != nil { layer.smoothCorners = true }
            return layer
        }
        var spacer = imported("Spacer", nil, size: Size2(width: 200, height: 60))
        spacer.set(.fill, .color(ColorValue(red: 0, green: 1, blue: 0)))
        var stray = imported("Stray", nil, size: Size2(width: 200, height: 50))
        stray.set(.fill, red)
        stray.set(.absolute, .bool(true))
        stray.set(.position, .point(Point2(x: 0, y: 150)))
        var label = imported("Label", nil, size: Size2(width: 20, height: 20))
        label.set(.fill, .color(ColorValue(red: 0, green: 0, blue: 1)))
        var pill = imported("Pill", .element, size: Size2(width: 100, height: 50))
        pill.children = [label]
        var group = Layer(name: "Shape mask", kind: .view, properties: [.size: .size(Size2(width: 40, height: 40))])
        group.maskGroup = true
        group.children = [imported("Shape", .element, size: Size2(width: 40, height: 40)), imported("Masked", nil, size: Size2(width: 40, height: 40))]
        var container = imported("Glass", .container, size: Size2(width: 200, height: 200))
        container.set(.reflectiveTint, red)
        container.set(.layout, .text("Stack"))
        container.children = [pill, spacer, stray, group]
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 200, height: 200))], children: [container])
        return (PaperModel.Document(screen: screen), container, spacer, stray, pill, group)
    }

    @Test func containersDrawLayOutAndTouchOnlyTheirElements() throws {
        let (document, container, spacer, stray, pill, mask) = scene()
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let glass = try #require(runtime.resolved.find(container.id))
        #expect(glass.children.map(\.id) == [pill.id, mask.id])
        #expect(runtime.resolved.find(spacer.id) == nil && runtime.resolved.find(stray.id) == nil)
        // Imported stacks lay out back to front. The mask comes first, then the pill with no gap.
        #expect(runtime.resolved.find(mask.id)?.frame.minY == 0)
        #expect(runtime.resolved.find(pill.id)?.frame.minY == 40)
        #expect(!runtime.resolved.hitTest(Point2(x: 100, y: 175)).contains(stray.id))
        #expect(runtime.resolved.find(container.id)?.value(.fill) == .color(.clear))

        // Every copy of a skipped child stays out; every copy of an element is drawn.
        let copies: [LayerID: [LayerProperty: [Value]]] = [
            pill.id: [.opacity: [.number(1), .number(0.5)]], stray.id: [.opacity: [.number(1), .number(0.5)]],
        ]
        let looped = try #require(ResolvedLayer(document.screen, loops: copies).find(container.id))
        #expect(looped.children.map(\.id) == [pill.id, pill.id, mask.id])

        // The Canvas reads the document the same way.
        #expect(ResolvedLayer(document.screen).find(container.id)?.children.map(\.id) == [pill.id, mask.id])
        // An element outside a container, or a plain view, keeps every child.
        var outside = pill
        outside.children.append(stray)
        #expect(ResolvedLayer(outside).children.count == 2)

        let bitmap = try #require(ViewerSnapshot.bitmaps(of: document, steps: [.look]).first)
        let label = try #require(bitmap.sRGBColorAt(x: 10, y: 50))
        #expect(label.blueComponent > 0.9 && label.redComponent < 0.1)
        for (x, y) in [(100, 175), (150, 100)] {
            let pixel = try #require(bitmap.sRGBColorAt(x: x, y: y))
            #expect(pixel.greenComponent > 0.9 && pixel.blueComponent > 0.9, "(\(x), \(y)) \(pixel)")
        }
    }

    @Test func editsCablesAndCopiesSurviveReopening() throws {
        let made = scene()
        var document = made.document
        let container = made.container, stray = made.stray, pill = made.pill, mask = made.mask
        let glassView = try #require(document.graph.viewNode(layer: container.id))
        let pillView = try #require(document.graph.viewNode(layer: pill.id))
        let radius = document.graph.add(PatchNode(kind: "value", inputs: ["value": .number(-4)], valueType: .number))
        let operation = document.graph.add(PatchNode(kind: "value", inputs: ["value": .number(1.6)], valueType: .number))
        document.graph.connect(from: PortRef(node: radius, port: "value"),
                               to: PortRef(node: glassView.id, port: LayerProperty.reflectiveGaussianRadius.rawValue))
        document.graph.connect(from: PortRef(node: operation, port: "value"),
                               to: PortRef(node: pillView.id, port: LayerProperty.reflectiveOperation.rawValue))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let edited = Value.object(["highlightProps": .object(["active": .bool(true)])])
        store.setProperty(.reflectiveSmoothness, of: container.id, to: .number(12))
        store.setProperty(.reflectiveProps, of: container.id, to: edited)
        store.setProperty(.reflectiveTint, of: container.id, to: .color(.white))
        store.setProperty(.cornerRadius, of: pill.id, to: .number(8))

        func reopen() throws -> (PaperModel.Document, Runtime) {
            let reopened = try PaperModel.Document.decode(from: store.document.encoded())
            let runtime = Runtime(document: reopened)
            runtime.tick(dt: 0)
            return (reopened, runtime)
        }
        var (reopened, runtime) = try reopen()
        let glass = try #require(reopened.layer(container.id))
        #expect(glass.origamiReflective == .container && reopened.layer(pill.id)?.origamiReflective == .element)
        #expect(glass.value(.reflectiveSmoothness) == .number(12) && glass.value(.reflectiveProps) == edited)
        #expect(glass.value(.reflectiveTint) == .color(.white) && glass.value(.reflectiveGaussianRadius) == .number(0))
        #expect(reopened.layer(stray.id) != nil)
        let drawn = try #require(runtime.resolved.find(container.id))
        #expect(drawn.value(.reflectiveSmoothness) == .number(12) && drawn.value(.reflectiveProps) == edited)
        // Gaussian Radius is never below 0; Operation is a whole number.
        #expect(drawn.value(.reflectiveGaussianRadius) == .number(0))
        #expect(runtime.resolved.find(pill.id)?.value(.reflectiveOperation) == .number(1))
        #expect(runtime.resolved.find(pill.id)?.value(.cornerRadius) == .number(8))
        #expect(drawn.value(.fill) == .color(.clear))

        store.setLiteral(.number(7.5), node: radius, port: "value")
        (reopened, runtime) = try reopen()
        #expect(runtime.resolved.find(container.id)?.value(.reflectiveGaussianRadius) == .number(7.5))
        #expect(reopened.layer(container.id)?.value(.reflectiveGaussianRadius) == .number(0))

        // A duplicate is a container of the same elements, and skips the same children.
        var fragment = DocumentFragment()
        fragment.layers = [glass]
        let copy = try #require(store.insertCopy(fragment, into: reopened.screen.id, home: nil, actionName: "Duplicate")?.layers.first)
        (reopened, runtime) = try reopen()
        let duplicate = try #require(reopened.layer(copy))
        #expect(duplicate.origamiReflective == .container && duplicate.value(.reflectiveSmoothness) == .number(12))
        #expect(duplicate.children.count == 4)
        let shown = try #require(runtime.resolved.find(copy)).children
        #expect(shown.count == 2 && shown.allSatisfy { $0.reflectiveRole == .element || $0.isMaskGroup })
        #expect(!shown.contains { $0.id == mask.id || $0.id == pill.id })
    }

    @Test func aComponentWhoseRootIsAnElementJoinsTheContainer() {
        var root = Layer(name: "Chip", kind: .view, properties: [.size: .size(Size2(width: 40, height: 40))])
        root.origamiReflective = .element
        let definition = ComponentDefinition(name: "Chip", root: root)
        var container = Layer(name: "Glass", kind: .view)
        container.origamiReflective = .container
        let instance = definition.instance()
        container.children = [instance, Layer(name: "Stray", kind: .view)]
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [container]))
        document.components = [definition]
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.find(container.id)?.children.map(\.id) == [instance.id])
    }
}
