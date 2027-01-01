import AppKit
import Testing
import PaperModel
import PaperEngine
import PaperRender
@testable import PaperEditor

@MainActor
@Suite struct OrigamiScreenContentTests {
    private typealias Port = OrigamiGraph.SourcePort

    @Test func everyScreenDrawsItsContentInASublayerPlaceholder() throws {
        let red = ColorValue(red: 1, green: 0, blue: 0)
        for prototype in ["ios.Screen", "desktop.Screen", "material.Screen"] {
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.patches = [1: .init(builtin: 7000, prototype: prototype, name: "Artboard 1", inputs: [
                Port(id: 11, name: "Background", defaultValue: .color(red)),
                Port(id: 12, name: "Spacing", defaultValue: .number(0)),
                Port(id: 13, name: "Padding", defaultValue: .color(ColorValue(red: 8, green: 8, blue: 8, alpha: 8))),
            ], outputs: [], position: Point2(x: 400, y: 300))]
            graph.patchOrder = [1]
            try graph.createNodes()

            let page = try #require(graph.layers[1])
            #expect(page.isPage)
            #expect(page.value(.fill) == .color(.clear))
            #expect(page.value(.paddingLeft) == .number(0))
            let container = try #require(graph.screenContainers[1])
            #expect((container.pushBackground != nil) == (prototype == "material.Screen"))
            #expect(page.value(.clips) == .bool(true))
            #expect(container.sublayer.value(.clips) == .bool(true))
            #expect(container.sublayer.name == "Sublayer Placeholder")
            #expect(container.sublayer.screenContent == true)
            #expect(container.sublayer.value(.fill) == .color(red))
            #expect(container.sublayer.value(.paddingLeft) == .number(8))
            #expect(container.sublayer.value(.widthMode) == .text("Grow"))
            #expect(container.sublayer.value(.heightMode) == .text("Grow"))
            let views = try #require(graph.screenContainerViews[1])
            #expect((views.pushBackground != nil) == (prototype == "material.Screen"))
            #expect(graph.routedInputs[1]?[11] == PortRef(node: views.sublayer, port: LayerProperty.fill.rawValue))
            #expect(graph.routedInputs[1]?[12] == PortRef(node: views.sublayer, port: LayerProperty.spacing.rawValue))
        }
    }

    @Test func onlyAnImportedIOSPushKeepsItsBackdropOnTheInitialPage() throws {
        for (prototype, transition, decorated) in [
            ("ios.Screen", 0, true), ("ios.Screen", 1, false), ("ios.Screen", 2, false),
            ("material.Screen", 1, false), ("desktop.Screen", 0, false),
        ] {
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.patches = [1: .init(builtin: 7000, prototype: prototype, name: "Home", inputs: [
                Port(id: 11, name: "Transition", defaultValue: .number(Double(transition))),
            ], outputs: [], position: .zero)]
            graph.patchOrder = [1]
            try graph.createNodes()
            var page = try #require(graph.layers[1])
            page.children = [try #require(graph.screenContainers[1]).sublayer]
            let screen = Layer(kind: .screen, children: [page])
            var cables: [Connection] = []
            graph.attachNavigation(to: screen, cables: &cables)
            let document = PaperModel.Document(screen: screen, graph: Graph(
                nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
            let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
            runtime.tick(dt: 1 / 60)
            let initial = try #require(runtime.resolved.find(page.id))
            #expect(initial.importedPush == (decorated ? ImportedPush(progress: 1, presenting: true) : nil))
        }
    }

    @Test func pushSlidesTheContentAndLeavesTheScreenInPlace() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            1: .init(builtin: 7000, prototype: "ios.Screen", name: "Home", inputs: [], outputs: [],
                     position: Point2(x: 400, y: 300)),
            2: .init(builtin: 7000, prototype: "ios.Screen", name: "Detail", inputs: [Port(id: 21, name: "Present")],
                     outputs: [], position: Point2(x: 400, y: 600)),
        ]
        graph.patchOrder = [1, 2]
        graph.connections = [(3, 31, 2, 21)]
        try graph.createNodes()
        func page(_ id: UInt64) throws -> Layer {
            var page = try #require(graph.layers[id])
            page.children = [try #require(graph.screenContainers[id]).sublayer]
            return page
        }
        var home = try page(1), detail = try page(2)
        home.children[0].set(.fill, .color(ColorValue(red: 0, green: 0, blue: 1)))
        // Straddle the sliding edge while both halves are inside the stationary page.
        detail.children[0].children = [Layer(kind: .view, properties: [
            .position: .point(Point2(x: -10, y: 0)), .size: .size(Size2(width: 20, height: 667)),
            .fill: .color(ColorValue(red: 1, green: 0, blue: 0)),
        ])]
        let screen = Layer(name: "Screen", kind: .screen,
                           properties: [.size: .size(Size2(width: 375, height: 667))], children: [home, detail])
        var cables: [Connection] = []
        graph.attachNavigation(to: screen, cables: &cables)
        let go = try #require(graph.routedInputs[2]?[21])
        let pulse = PatchNode(kind: "startPulse", position: Point2(x: 0, y: 600))
        cables.append(Connection(from: PortRef(node: pulse.id, port: "pulse"), to: go))
        let runtime = Runtime(document: PaperModel.Document(screen: screen, graph: Graph(
            nodes: Array(graph.nodes.values) + graph.generated + [pulse], connections: cables)))
        for _ in 0..<5 { runtime.tick(dt: 1.0 / 60) }

        let placement = runtime.navigation.placement(of: detail.id, in: runtime.resolved.size)
        #expect(placement.visible)
        #expect(placement.offset.x > 0)
        let arriving = try #require(runtime.resolved.find(detail.id))
        #expect(arriving.frame.minX == 0)
        #expect(arriving.importedPush?.edge == placement.offset.x)
        let content = try #require(arriving.children.first { $0.isScreenContent })
        // Yoga stores the content's position as a float, unlike the screen's spring.
        let expectedX = Double(Float(placement.offset.x))
        #expect(content.origin.x == expectedX)
        #expect(content.size == arriving.size)

        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(runtime.resolved)
        let image = NSBitmapImageRep(cgImage: try #require(renderer.snapshot(layer: screen.id)))
        try #require((5..<370).contains(expectedX))
        let edge = Int(expectedX)
        let outside = try #require(image.sRGBColorAt(x: edge - 5, y: 333))
        let inside = try #require(image.sRGBColorAt(x: edge + 5, y: 333))
        #expect(outside.blueComponent > outside.redComponent)
        #expect(inside.redComponent > inside.blueComponent)

        runtime.advance(seconds: 2)
        let settled = try #require(runtime.resolved.find(detail.id))
        #expect(runtime.navigation.move == nil)
        #expect(settled.importedPush == ImportedPush(progress: 1, presenting: true))
    }

    /// Navigation_Transition frame 149: the back screen's X Offset leaves it 0.038 points
    /// off the left edge, so its last column is partly uncovered. Origami shows its black
    /// root there, darkening the column, where a white root lightened it.
    @Test func aScreenSlidOffByAFractionShowsTheBlackRootPastItsEdge() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: .init(builtin: 7000, prototype: "ios.Screen", name: "Artboard", inputs: [
            Port(id: 11, name: "Background", defaultValue: .color(ColorValue(red: 0, green: 0, blue: 1))),
        ], outputs: [], position: Point2(x: 400, y: 300))]
        graph.patchOrder = [1]
        try graph.createNodes()
        var page = try #require(graph.layers[1])
        page.children = [try #require(graph.screenContainers[1]).sublayer]
        var screen = OrigamiGraph.importedScreen(children: [page])
        screen.set(.size, .size(Size2(width: 375, height: 667)))
        #expect(screen.value(.fill) == .color(.black))

        let tree = ResolvedLayer(screen, overrides: [page.id: [.position: .point(Point2(x: -0.037924, y: 0))]]).laidOut()
        #expect(tree.children[0].frame.minX < 0)
        #expect(tree.children[0].children.first?.frame.minX == 0)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(tree)
        let image = NSBitmapImageRep(cgImage: try #require(renderer.snapshot(layer: screen.id)))
        let inside = try #require(image.sRGBColorAt(x: 373, y: 333))
        let edge = try #require(image.sRGBColorAt(x: 374, y: 333))
        // A white root would lift red and green by about 0.11 and leave the blue whole.
        #expect(inside.blueComponent > 0.9)
        #expect(edge.redComponent <= inside.redComponent + 0.01)
        #expect(edge.greenComponent <= inside.greenComponent + 0.01)
        // The screen's clip, the placeholder's clip and its fill each cover 96.2% of the
        // column: about 0.89 of the blue, as Origami draws it (208 of 234 at frame 149).
        #expect((0.84...0.94).contains(edge.blueComponent / inside.blueComponent))
    }
}
