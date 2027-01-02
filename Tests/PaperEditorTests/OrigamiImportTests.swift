import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiImportTests {
    private func popSwitchGraph(
        gesture: Double, start: Double, end: Double, enable: Value = .bool(true),
        layer: Layer? = nil, screen: Layer
    ) -> (graph: OrigamiGraph, cables: [Connection]) {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: .init(builtin: 0, prototype: "origami.PopSwitch", name: "Pop Switch", inputs: [
            .init(id: 11, name: "Layer"),
            .init(id: 12, name: "Gesture", defaultValue: .number(gesture)),
            .init(id: 13, name: "Start Value", defaultValue: .number(start)),
            .init(id: 14, name: "End Value", defaultValue: .number(end)),
            .init(id: 18, name: "Enable", defaultValue: enable),
        ], outputs: [
            .init(id: 15, name: "Value"), .init(id: 16, name: "Progress"), .init(id: 17, name: "On / Off"),
        ])]
        graph.patchOrder = [1]
        graph.nodes[1] = PatchNode(kind: "origamiPopSwitch", position: .zero,
            inputs: ["start": .number(start), "end": .number(end), "enabled": enable])
        if let layer {
            graph.targets[11] = 99
            graph.layers[99] = layer
        }
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        return (graph, cables)
    }

    @Test func phoneStartsInAnAllowedOrientationWithoutChangingCustomScreens() {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        let portrait = Size2(width: 375, height: 667), landscape = Size2(width: 667, height: 375)
        let rotated = Point2(x: 667, y: 375)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        #expect(graph.viewportSize(device: "Custom", selected: rotated) == landscape)
        #expect(graph.viewportSize(device: "iPhone6", selected: Point2(x: 640, y: 400)) == Size2(width: 640, height: 400))

        let inputs = [101, 102, 104, 103, 105].map { tag in
            OrigamiGraph.SourcePort(id: UInt64(tag), name: "", defaultValue: nil, defaultTable: nil, tag: UInt64(tag))
        }
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 5013, prototype: "", name: "", inputs: inputs, outputs: [], position: nil)
        graph.values = [101: .number(1)]
        #expect(graph.viewportSize(device: "iPhone6", selected: .zero) == landscape)
        graph.values[103] = .bool(false)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        graph.values[102] = .bool(false)
        #expect(graph.viewportSize(device: "iPhone6", selected: nil) == landscape)
        graph.values[104] = .bool(false)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        graph.patches[2] = .init(builtin: 5013, prototype: "", name: "", inputs: [
            .init(id: 201, name: "", defaultValue: .number(2), defaultTable: nil, tag: 101)
        ], outputs: [], position: nil)
        graph.patchOrder.append(2)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        graph.values[101] = .number(-1)
        #expect(graph.viewportSize(device: "iPhone6", selected: nil) == landscape)
    }

    @Test func knownDevicesFallBackToNativeSizeWhenSelectionIsMissingOrZero() {
        let graph = OrigamiGraph(data: Data(), assets: [:])
        let mac = Size2(width: 1440, height: 900)
        #expect(graph.viewportSize(device: "MacBookPro-15", selected: .zero) == mac)
        #expect(graph.viewportSize(device: "MacBookPro-15", selected: nil) == mac)
        #expect(graph.viewportSize(device: "iPhone13Pro", selected: .zero) == Size2(width: 390, height: 844))
        #expect(graph.viewportSize(device: "SonySmartWatch", selected: nil) == Size2(width: 213, height: 213))
        // Keys are matched case-insensitively, as in the native lookup.
        #expect(graph.viewportSize(device: "macbookpro-15", selected: .zero) == mac)
        #expect(graph.viewportSize(device: "iPhoneXS Max", selected: .zero) == Size2(width: 414, height: 896))
        #expect(graph.viewportSize(device: "iphonexs max", selected: nil) == Size2(width: 414, height: 896))
        // Origami omits the device key for its default phone.
        #expect(graph.viewportSize(device: nil, selected: .zero) == Size2(width: 375, height: 667))
        #expect(graph.viewportSize(device: "", selected: nil) == Size2(width: 375, height: 667))
        // Unknown devices keep the selected bounds, or none.
        #expect(graph.viewportSize(device: "Custom", selected: nil) == nil)
        #expect(graph.viewportSize(device: "FuturePhone", selected: .zero) == nil)
        #expect(graph.viewportSize(device: "FuturePhone", selected: Point2(x: 500, y: 300)) == Size2(width: 500, height: 300))
        // Known devices keep custom bounds and interpret a rotated native selection.
        #expect(graph.viewportSize(device: "MacBookPro-15", selected: Point2(x: 640, y: 400)) == Size2(width: 640, height: 400))
        #expect(graph.viewportSize(device: "MacBookPro-15", selected: Point2(x: 900, y: 1440)) == mac)
    }

    @Test func knownPhoneFallbackFollowsAllowedOrientation() {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 5013, prototype: "", name: "", inputs: [
            .init(id: 101, name: "", defaultValue: nil, defaultTable: nil, tag: 101),
        ], outputs: [], position: nil)
        graph.values = [101: .number(1)]
        let landscape = Size2(width: 844, height: 390)
        #expect(graph.viewportSize(device: "iPhone13Pro", selected: .zero) == landscape)
        #expect(graph.viewportSize(device: "iPhone13Pro", selected: nil) == landscape)
        #expect(graph.viewportSize(device: "iPhone13Pro", selected: Point2(x: 390, y: 844)) == landscape)
        #expect(graph.viewportSize(device: "iPhone13Pro", selected: Point2(x: 844, y: 390)) == landscape)
        #expect(graph.viewportSize(device: "iPhone13Pro", selected: Point2(x: 640, y: 400)) == Size2(width: 640, height: 400))
        // An unknown device never reinterprets its bounds from orientation.
        #expect(graph.viewportSize(device: "FuturePhone", selected: Point2(x: 390, y: 844)) == Size2(width: 390, height: 844))
        #expect(graph.viewportSize(device: "FuturePhone", selected: .zero) == nil)
    }

    @Test func sourceProfileAppliesToViewGraphAndFormattedTextButNotInsets() throws {
        let data = OrigamiFixture.colors()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).origami")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let standard = try PrototypeImport.load(url, sourceProfile: .sRGB).package.document
        let wide = try OrigamiImport.load(data).package.document
        let automatic = try PrototypeImport.load(url).package.document
        #expect(automatic.screen.children.map { $0.value(.fill) } == wide.screen.children.map { $0.value(.fill) })
        let original = ColorValue(red: 0.25, green: 0.75, blue: 0.5, alpha: 0.625)
        for document in [standard, wide] {
            let card = try #require(document.screen.children.first { $0.kind == .view })
            let text = try #require(document.screen.children.first { $0.kind == .text })
            let node = try #require(document.graph.nodes.first { $0.kind == "value" })
            let fill = card.value(.fill)
            #expect(text.value(.textColor) == fill)
            #expect(node.inputs["value"] == fill)
            #expect(fill.colorValue.alpha == original.alpha)
            #expect(card.value(.paddingRight) == .number(original.green))
            #expect(card.value(.paddingLeft) == .number(original.alpha))
        }
        #expect(standard.screen.children.first { $0.kind == .view }?.value(.fill) == .color(original))
        #expect(try #require(wide.screen.children.first { $0.kind == .view }).value(.fill).colorValue.red < 0.15)
    }

    @Test func importsAnEditableNestedView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph())
        let group = try #require(result.package.document.screen.children.first)
        #expect(group.name == "Imported card")
        #expect(group.value(.opacity) == .number(0.4))
        let store = DocumentStore(package: result.package)
        store.setProperty(.opacity, of: group.id, to: .number(0.8))
        #expect(store.document.layer(group.id)?.value(.opacity) == .number(0.8))
        #expect(result.warnings.contains { $0.contains("layout") })
    }

    @Test func reopenedImportRunsFeedbackUntilTheDelayedChangeArrives() throws {
        var document = try OrigamiImport.load(OrigamiFixture.graph()).package.document
        let add = document.graph.add(PatchNode(kind: "add", inputs: ["b": .number(1)]))
        let delay = document.graph.add(PatchNode(kind: "origamiDelayOne"))
        let result = PortRef(node: add, port: "result")
        let previous = PortRef(node: delay, port: "value")
        document.graph.connect(from: result, to: previous)
        document.graph.connect(from: previous, to: .init(node: add, port: "a"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        // Add is the first DFS seed. Its output takes the backwards cable to Delay 1,
        // then one more evaluation through Delay 1 itself.
        for expected in [1.0, 1, 2, 2, 3] {
            #expect(runtime.tick(dt: 0))
            #expect(runtime.outputValue(result) == .number(expected))
        }
    }

    @Test func sharedControlsRemainAboveEveryImportedPage() throws {
        let document = try OrigamiImport.load(OrigamiFixture.pagesWithSharedControl()).package.document
        let runtime = Runtime(document: document)
        let control = try #require(document.screen.children.first { !$0.isPage })
        let pages = document.screen.pages
        #expect(pages.count == 2)
        for page in pages {
            runtime.startPage = page.id
            runtime.restart()
            runtime.tick(dt: 1.0 / 60)
            #expect(runtime.resolved.find(page.id)?.size == runtime.resolved.size)
            let point = try #require(ViewerSnapshot.center(of: control.id, in: runtime.resolved))
            let hits = runtime.resolved.hits(at: point).map(\.layer)
            #expect(hits.first == control.id)
            #expect(hits.contains(page.id))
        }
    }

    @Test func importedGraphDrivesTheView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph())
        let layer = try #require(result.package.document.screen.children.first)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(layer.id)?.opacity == 0.5)
        runtime.tick(dt: 1.0 / 60)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func drawingCountsOnePublishedPathAcrossStrokes() throws {
        var document = try OrigamiImport.load(OrigamiFixture.drawingCount()).package.document
        let drawing = try #require(document.graph.nodes.first { $0.kind == "origamiDrawing" })
        let count = try #require(document.graph.nodes.first { $0.kind == "origamiArrayCount" })
        let runtime = Runtime(document: document)
        let result = PortRef(node: count.id, port: "count")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.number(0)])
        for (sample, x) in [(true, 0.0), (false, 0.0), (true, 0.0), (true, 3.0)] {
            document.graph.update(drawing.id) {
                $0.inputs["sample"] = .bool(sample)
                $0.inputs["position"] = .point(.init(x: x, y: 0))
            }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValues(result) == [.number(1)])
        }
        let dot: Value = .object(["op": .text("curve"), "first": .point(.zero), "second": .point(.zero), "position": .point(.zero)])
        #expect(runtime.outputValues(.init(node: drawing.id, port: "shape")) == [.array([
            .object(["op": .text("move"), "position": .point(.zero)]), dot,
            .object(["op": .text("move"), "position": .point(.zero)]), dot,
        ])])
    }

    // Origami's legacy Shape layer (no Size port) has no size and is placed from its
    // parent's center, so its path draws around that point rather than a 100-point box.
    @Test func legacyShapeLayerIsUnsizedAtItsParentsCenter() throws {
        let document = try OrigamiImport.load(OrigamiFixture.legacyShapeLayer()).package.document
        let layer = try #require(document.screen.children.first)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        let screen = runtime.resolved.size
        #expect(runtime.resolved.find(layer.id)?.frame == CGRect(x: screen.width / 2, y: screen.height / 2, width: 0, height: 0))
    }

    @Test func boundedBindingsLimitTheOutputWithoutClippingTheirSource() throws {
        let result = try OrigamiImport.load(OrigamiFixture.boundedBinding())
        let store = DocumentStore(package: result.package)
        let source = try #require(store.document.graph.nodes.first { $0.name == "Source" })
        let binding = try #require(store.document.graph.nodes.first { $0.name == "Binding" })
        for (input, expected) in [(-3.0, -2.0), (0.25, 0.25), (1.008, 1.0)] {
            store.setLiteral(.number(input), node: source.id, port: "value")
            let runtime = Runtime(document: try Document.decode(from: store.document.encoded()))
            runtime.tick(dt: 1.0 / 60)
            #expect(runtime.outputValue(.init(node: source.id, port: "value")) == .number(input))
            #expect(runtime.outputValue(.init(node: binding.id, port: "result")) == .number(expected))
        }
    }

    @Test func vectorAdditionKeepsDepthAndProjectsOnlyAtFlatDestinations() throws {
        let result = try OrigamiImport.load(OrigamiFixture.vectorAddition())
        #expect(!result.warnings.contains { $0.contains("omitted") })
        let store = DocumentStore(package: result.package)
        func binding(_ name: String) throws -> PortRef {
            let node = try #require(store.document.graph.nodes.first { $0.name == name })
            return PortRef(node: node.id, port: "value")
        }
        let point = try binding("Point"), size = try binding("Size"), scalar = try binding("Scalar")
        let position = try binding("Position"), flat = try binding("Flat"), x = try binding("X")
        store.setLiteral(.point(Point2(x: 5, y: -4)), node: point.node, port: point.port)
        store.setLiteral(.size(Size2(width: 12, height: 9)), node: size.node, port: size.port)
        store.setLiteral(.number(2), node: scalar.node, port: scalar.port)
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 1.0 / 60)
        // Point and Size contribute zero depth, the literal adds (1, -2, 7)
        // and the scalar adds 2 to every coordinate.
        #expect(runtime.outputValue(position) == .array([.number(20), .number(5), .number(9)]))
        #expect(runtime.outputValue(flat) == .point(Point2(x: 20, y: 5)))
        #expect(runtime.outputValue(x) == .number(20))
    }

    @Test func importedPopSwitchPinchScaleStartsImmediatelyAndUsesFullScale() throws {
        let page = Layer.newPage(name: "Page")
        let screen = Layer(name: "Screen", kind: .screen, children: [page])
        // Enable off and Layer unwired must not gate a pinch.
        let (graph, cables) = popSwitchGraph(gesture: 3, start: 1, end: 2, enable: .bool(false), screen: screen)
        let input = try #require(graph.generated.first { $0.kind == "origamiTwoFinger" })
        #expect(input.layerID == screen.id)
        #expect(graph.generated.allSatisfy { $0.kind != PatchKind.pinch })
        let pop = try #require(graph.nodes[1])
        let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
        let runtime = Runtime(document: document)
        let frame = 1.0 / 60
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 0, Point2(x: 145, y: 400)))
        runtime.send(.touchBegan(id: 1, Point2(x: 245, y: 400)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: input.id, port: "active"))?.boolValue == true)
        // Two points of spread is a full 1.02 scale, not native pinch's slop-adjusted value.
        runtime.send(.touchChanged(id: 0, Point2(x: 144, y: 400)))
        runtime.send(.touchChanged(id: 1, Point2(x: 246, y: 400)))
        runtime.tick(dt: frame)
        #expect(abs(runtime.outputValue(.init(node: input.id, port: "scale"))!.numberValue - 1.02) < 1e-9)
        #expect(abs(runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue - 1.02) < 1e-9)
        runtime.send(.touchEnded(id: 1, Point2(x: 246, y: 400)))
        runtime.send(.touchEnded(id: 0, Point2(x: 144, y: 400)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: input.id, port: "active"))?.boolValue == false)

        // The Mac trackpad's pinch drives the same input with no fingers.
        let trackpad = Runtime(document: document)
        trackpad.tick(dt: frame)
        trackpad.send(.pinchBegan(Point2(x: 195, y: 400)))
        trackpad.tick(dt: frame)
        trackpad.send(.pinchChanged(scale: 1.25, rotation: 0))
        trackpad.tick(dt: frame)
        #expect(abs(trackpad.outputValue(.init(node: pop.id, port: "value"))!.numberValue - 1.25) < 1e-9)
    }

    @Test func importedPopSwitchPinchRotateFollowsPureRotationWithoutSlop() throws {
        let page = Layer.newPage(name: "Page")
        let screen = Layer(name: "Screen", kind: .screen, children: [page])
        let (graph, cables) = popSwitchGraph(gesture: 4, start: 0, end: 90, enable: .bool(false), screen: screen)
        let pop = try #require(graph.nodes[1])
        let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
        let runtime = Runtime(document: document)
        let frame = 1.0 / 60
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 0, Point2(x: 145, y: 400)))
        runtime.send(.touchBegan(id: 1, Point2(x: 245, y: 400)))
        runtime.tick(dt: frame)
        let angle = 2.0 * Double.pi / 180
        let arm = Point2(x: cos(angle) * 50, y: sin(angle) * 50)
        runtime.send(.touchChanged(id: 0, Point2(x: 195, y: 400) - arm))
        runtime.send(.touchChanged(id: 1, Point2(x: 195, y: 400) + arm))
        runtime.tick(dt: frame)
        // The reference subtracts the second touch from the first, so a horizontal
        // press starts at 180° and a 2° turn is -358°, not wrapped to +2°.
        #expect(abs(runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue + 358) < 1e-6)
    }

    @Test func importedPopSwitchPinchRotateMatchesOrigamiInteractionPinch() throws {
        let page = Layer.newPage(name: "Page")
        let screen = Layer(name: "Screen", kind: .screen, children: [page])
        let (graph, cables) = popSwitchGraph(gesture: 4, start: 0, end: 90, enable: .bool(false), screen: screen)
        let pop = try #require(graph.nodes[1])
        let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
        let runtime = Runtime(document: document)
        let frame = 1.0 / 60
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 1, Point2(x: 147.5, y: 333.5)))
        runtime.send(.touchBegan(id: 2, Point2(x: 227.5, y: 333.5)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 1, Point2(x: 137.5, y: 329.5)))
        runtime.send(.touchChanged(id: 2, Point2(x: 237.5, y: 337.5)))
        runtime.tick(dt: frame)
        #expect(abs(runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue + 355.4260787400991) < 1e-9)
        runtime.send(.touchChanged(id: 1, Point2(x: 127.5, y: 317.5)))
        runtime.send(.touchChanged(id: 2, Point2(x: 247.5, y: 349.5)))
        runtime.tick(dt: frame)
        #expect(abs(runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue + 350.2473307809808) < 1e-6)
        runtime.send(.touchChanged(id: 1, Point2(x: 117.5, y: 303.5)))
        runtime.send(.touchChanged(id: 2, Point2(x: 257.5, y: 363.5)))
        runtime.tick(dt: frame)
        #expect(abs(runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue + 346.11374411322549) < 1e-6)
        runtime.send(.touchEnded(id: 1, Point2(x: 117.5, y: 303.5)))
        runtime.send(.touchEnded(id: 2, Point2(x: 257.5, y: 363.5)))
        runtime.tick(dt: frame)
        #expect(abs(runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue + 341.45757679978851) < 1e-6)
    }

    @Test func importedPopSwitchPinchPanUsesTwoFingerOffset() throws {
        for (gesture, offset) in [(5.0, Point2(x: 12, y: 0)), (6.0, Point2(x: 0, y: 7))] {
            let page = Layer.newPage(name: "Page")
            let screen = Layer(name: "Screen", kind: .screen, children: [page])
            let (graph, cables) = popSwitchGraph(gesture: gesture, start: 0, end: 100, enable: .bool(false), screen: screen)
            let pop = try #require(graph.nodes[1])
            let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
            let runtime = Runtime(document: document)
            let frame = 1.0 / 60
            runtime.tick(dt: frame)
            runtime.send(.touchBegan(id: 0, Point2(x: 145, y: 400)))
            runtime.send(.touchBegan(id: 1, Point2(x: 245, y: 400)))
            runtime.tick(dt: frame)
            runtime.send(.touchChanged(id: 0, Point2(x: 145, y: 400) + offset))
            runtime.send(.touchChanged(id: 1, Point2(x: 245, y: 400) + offset))
            runtime.tick(dt: frame)
            let want = gesture == 5 ? offset.x : offset.y
            #expect(abs(runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue - want) < 1e-9)
        }
    }

    @Test func importedPopSwitchesShareOneTwoFingerInputAndClampTheirGesture() throws {
        let page = Layer.newPage(name: "Page")
        let screen = Layer(name: "Screen", kind: .screen, children: [page])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        for (id, gesture) in [(UInt64(1), 3.0), (UInt64(2), 9.0), (UInt64(3), 0.0)] {
            graph.patches[id] = .init(builtin: 0, prototype: "origami.PopSwitch", name: "Pop Switch", inputs: [
                .init(id: 100 * id + 1, name: "Gesture", defaultValue: .number(gesture)),
                .init(id: 100 * id + 2, name: "Layer"),
            ], outputs: [.init(id: 100 * id + 3, name: "Value")])
            graph.patchOrder.append(id)
            graph.nodes[id] = PatchNode(kind: "origamiPopSwitch", position: .zero, inputs: ["start": .number(0), "end": .number(100)])
        }
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        let inputs = graph.generated.filter { $0.kind == "origamiTwoFinger" }
        #expect(inputs.count == 1)
        let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
        let runtime = Runtime(document: document)
        let frame = 1.0 / 60
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 0, Point2(x: 100, y: 200)))
        runtime.send(.touchBegan(id: 1, Point2(x: 200, y: 200)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 0, Point2(x: 75, y: 207)))
        runtime.send(.touchChanged(id: 1, Point2(x: 225, y: 207)))
        runtime.tick(dt: frame)
        // Gesture 9 behaves like 6 (Pinch Y); None ignores both fingers.
        for (id, expected) in [(UInt64(1), 0.5), (2, 7.0), (3, 0.0)] {
            let pop = try #require(graph.nodes[id])
            #expect(runtime.outputValue(.init(node: pop.id, port: "value")) == .number(expected))
        }
        #expect(!graph.warnings.contains { $0.contains("Gesture") })
    }

    @Test func importedPopSwitchSwipeStaysGatedByEnable() throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 45, y: 300)), .size: .size(Size2(width: 300, height: 200)),
        ])
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        let frame = 1.0 / 60
        func drag(_ runtime: Runtime) {
            runtime.send(.touchBegan(id: 0, Point2(x: 100, y: 350)))
            runtime.tick(dt: frame)
            runtime.send(.touchChanged(id: 0, Point2(x: 60, y: 350)))
            runtime.tick(dt: frame)
        }
        for enabled in [true, false] {
            let (graph, cables) = popSwitchGraph(gesture: 1, start: 0, end: -100, enable: .bool(enabled), layer: card, screen: screen)
            let pop = try #require(graph.nodes[1])
            let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
            let runtime = Runtime(document: document)
            runtime.tick(dt: frame)
            drag(runtime)
            let value = runtime.outputValue(.init(node: pop.id, port: "value"))!.numberValue
            #expect(enabled ? value < 0 : value == 0)
        }
    }

    @Test func importedSwipeSwitchesOnOneLayerKeepIndependentEnableValues() throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 45, y: 300)), .size: .size(Size2(width: 300, height: 200)),
        ])
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        for (id, enabled) in [(UInt64(1), true), (UInt64(2), false)] {
            graph.patches[id] = .init(builtin: 0, prototype: "origami.PopSwitch", name: "Pop Switch", inputs: [
                .init(id: 100 * id + 1, name: "Layer"),
                .init(id: 100 * id + 2, name: "Gesture", defaultValue: .number(1)),
                .init(id: 100 * id + 3, name: "Start Value", defaultValue: .number(0)),
                .init(id: 100 * id + 4, name: "End Value", defaultValue: .number(-100)),
                .init(id: 100 * id + 5, name: "Enable", defaultValue: .bool(enabled)),
            ], outputs: [.init(id: 100 * id + 6, name: "Value")])
            graph.patchOrder.append(id)
            graph.targets[100 * id + 1] = 99
            graph.nodes[id] = PatchNode(kind: "origamiPopSwitch", position: .zero,
                inputs: ["start": .number(0), "end": .number(-100), "enabled": .bool(enabled)])
        }
        graph.layers[99] = card
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        let pop1 = try #require(graph.nodes[1])
        let pop2 = try #require(graph.nodes[2])
        let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
        let runtime = Runtime(document: document)
        let frame = 1.0 / 60
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 0, Point2(x: 100, y: 350)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 0, Point2(x: 60, y: 350)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: pop1.id, port: "value"))!.numberValue < 0)
        #expect(runtime.outputValue(.init(node: pop2.id, port: "value"))!.numberValue == 0)
    }

    @Test func scrollGeometryStaysLocalWhenSettingsAreSharedOrIndirect() throws {
        typealias Port = OrigamiGraph.SourcePort
        func content(_ name: String, anchor: Point2, padding: (Double, Double, Double, Double) = (0, 0, 0, 0)) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .anchor: .point(anchor),
                .paddingTop: .number(padding.0), .paddingRight: .number(padding.1),
                .paddingBottom: .number(padding.2), .paddingLeft: .number(padding.3),
            ])
        }
        let contentA = content("A", anchor: Point2(x: 0.25, y: 0.5), padding: (20, 0, 20, 0))
        let contentB = content("B", anchor: .zero)
        let contentC = content("C", anchor: Point2(x: 0.5, y: 0.25), padding: (5, 10, 5, 10))
        let contentD = content("D", anchor: Point2(x: 0, y: 0.5), padding: (8, 0, 8, 0))
        var views: [Layer] = []
        for child in [contentA, contentB, contentC, contentD] {
            var view = Layer(name: child.name + " view", kind: .view)
            view.children = [child]
            views.append(view)
        }
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.layers = [1: contentA, 2: views[0], 3: contentB, 4: views[1], 5: contentC, 6: views[2], 7: contentD, 8: views[3]]
        for (id, layer) in graph.layers { graph.nodes[id] = PatchNode.view(of: layer.id) }
        func scrollSource(_ id: UInt64, _ base: UInt64, _ x: Double, _ y: Double) -> OrigamiGraph.SourcePatch {
            .init(builtin: 7502, prototype: "builtin.layer.scroll", name: "Scroll \(id)", inputs: [
                Port(id: base, name: "Content Layer"),
                Port(id: base + 1, name: "Settings"),
                Port(id: base + 2, name: "Scroll X", defaultValue: .number(x)),
                Port(id: base + 3, name: "Scroll Y", defaultValue: .number(y)),
            ], outputs: [
                Port(id: base + 4, name: "X"), Port(id: base + 5, name: "Y"),
                Port(id: base + 6, name: "Page X"), Port(id: base + 7, name: "Page Y"),
            ])
        }
        graph.patches = [
            10: scrollSource(10, 100, 1, 2), 11: scrollSource(11, 110, 1, 2),
            12: scrollSource(12, 120, 2, 1), 13: scrollSource(13, 130, 0, 2),
        ]
        graph.patchOrder = [10, 11, 12, 13]
        for id in [UInt64(10), 11, 12, 13] { graph.nodes[id] = PatchNode(kind: "scroll") }
        graph.nodes[20] = PatchNode(kind: "origamiScrollSettings", inputs: [
            "contentPadding": .size(Size2(width: 99, height: 99)),
        ])
        graph.nodes[21] = PatchNode(kind: "value", inputs: ["value": .text("indirect")])
        graph.nodes[22] = PatchNode(kind: "origamiScrollSettings")
        graph.targets = [100: 1, 110: 3, 120: 5, 130: 7]
        graph.connections = [
            (20, 200, 10, 101), (20, 200, 11, 111),
            (21, 210, 12, 121), (22, 220, 13, 131),
        ]
        let screen = Layer(kind: .screen, children: views)
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        try graph.connectScroll(screen: screen, cables: &cables)

        #expect(graph.connections.count == 4)
        #expect(graph.nodes[20]?.inputs["contentPadding"] == .size(Size2(width: 99, height: 99)))
        #expect(graph.nodes[21]?.inputs["value"] == .text("indirect"))
        let expected: [(UInt64, Size2, Point2)] = [
            (10, Size2(width: 0, height: 40), Point2(x: 0.25, y: 0.5)),
            (11, .zero, .zero),
            (12, Size2(width: 20, height: 0), Point2(x: 0.5, y: 0.25)),
        ]
        for (id, padding, anchor) in expected {
            let node = try #require(graph.nodes[id])
            #expect(node.inputs["contentPadding"] == .size(padding), "scroll \(id) padding")
            #expect(node.inputs["contentAnchor"] == .point(anchor), "scroll \(id) anchor")
            #expect(node.inputs["localGeometry"] == .bool(true), "scroll \(id) local")
        }
        let exclusive = try #require(graph.nodes[13])
        #expect(exclusive.inputs["localGeometry"] == nil)
        #expect(graph.nodes[22]?.inputs["contentPadding"] == .size(Size2(width: 0, height: 16)))
        #expect(graph.nodes[22]?.inputs["contentAnchor"] == .point(Point2(x: 0, y: 0.5)))
        #expect(graph.ports[10]?[104] == "offsetX" && graph.ports[10]?[105] == "offsetY")
        #expect(graph.ports[10]?[106] == "pageX" && graph.ports[10]?[107] == "pageY")
        let viewport = try #require(graph.nodes[2])
        let contentNode = try #require(graph.nodes[1])
        let scroll = try #require(graph.nodes[10])
        for (from, fromPort, toPort) in [
            (viewport.id, "frameWidth", "viewportWidth"), (viewport.id, "frameHeight", "viewportHeight"),
            (contentNode.id, "frameWidth", "contentWidth"), (contentNode.id, "frameHeight", "contentHeight"),
        ] {
            #expect(cables.contains { $0.from == PortRef(node: from, port: fromPort) && $0.to == PortRef(node: scroll.id, port: toPort) })
        }
    }

    @Test func importedScreenCarriesEdgeSwipeToNavigate() throws {
        typealias Port = OrigamiGraph.SourcePort
        func makeGraph(edgeSwipe: Bool?, live: Bool) -> (OrigamiGraph, Layer, Layer) {
            let detail = Layer.newPage(name: "Detail")
            let screen = Layer(kind: .screen, children: [detail])
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.layers = [1: detail]
            graph.nodes = [1: PatchNode(kind: "view", position: Point2(x: 200, y: 200), layerID: detail.id)]
            graph.patches = [1: .init(builtin: 7000, prototype: "ios.Screen", name: "Detail", inputs: [
                Port(id: 11, name: "Present"),
                Port(id: 12, name: "Edge Swipe", defaultValue: .bool(true)),
            ], outputs: [])]
            graph.patchOrder = [1]
            if let edgeSwipe { graph.values[12] = .bool(edgeSwipe) }
            graph.connections = [(2, 21, 1, 11)] + (live ? [(2, 22, 1, 12)] : [])
            return (graph, screen, detail)
        }

        // Edge Swipe on is carried as an input, and off locks the swipe.
        let cases: [(Bool?, Bool)] = [(nil, true), (true, true), (false, false)]
        for (enabled, expected) in cases {
            var (graph, screen, detail) = makeGraph(edgeSwipe: enabled, live: false)
            var cables: [Connection] = []
            graph.attachNavigation(to: screen, cables: &cables)
            let show = try #require(graph.generated.first { $0.kind == PatchKind.navigate })
            #expect(show.layerID == detail.id)
            #expect(show.inputs["style"] == .text("Push"))
            #expect(show.inputs["origamiTiming"] == .bool(true))
            #expect(show.inputs["edgeSwipe"] == .bool(expected))
        }

        // A wired Edge Swipe port stays live on the Navigate patch.
        var (live, screen, _) = makeGraph(edgeSwipe: true, live: true)
        var liveCables: [Connection] = []
        live.attachNavigation(to: screen, cables: &liveCables)
        let show = try #require(live.generated.first { $0.kind == PatchKind.navigate })
        #expect(show.inputs["edgeSwipe"] == nil)
        #expect(live.routedInputs[1]?[12] == PortRef(node: show.id, port: "edgeSwipe"))
    }

    @Test func unwiredScreenOutputsReportTheLiveTransitionState() throws {
        typealias Port = OrigamiGraph.SourcePort
        for width in [375.0, 1440.0] {
            let page = Layer.newPage(name: "Home")
            let screen = Layer(name: "Screen", kind: .screen,
                               properties: [.size: .size(Size2(width: width, height: 667))], children: [page])
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.layers = [1: page]
            graph.nodes = [1: PatchNode(kind: PatchKind.view, position: Point2(x: 400, y: 300), layerID: page.id)]
            graph.patches = [1: .init(builtin: 7000, prototype: "ios.Screen", name: "Home", inputs: [], outputs: [
                Port(id: 11, name: "Progress", tag: 1001),
                Port(id: 12, name: "Presented", tag: 1002),
                Port(id: 13, name: "X Offset", tag: 1003),
            ])]
            graph.patchOrder = [1]
            var cables: [Connection] = []
            graph.attachNavigation(to: screen, cables: &cables)
            let progress = try #require(graph.routedOutputs[1]?[11])
            let presented = try #require(graph.routedOutputs[1]?[12])
            let xOffset = try #require(graph.routedOutputs[1]?[13])
            let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated))
            let runtime = Runtime(document: document)
            runtime.tick(dt: 1.0 / 60)
            #expect(runtime.outputValue(progress)?.numberValue == 1)
            #expect(runtime.outputValue(presented)?.boolValue == true)
            let expected = -Navigation.parallax * width
            #expect(abs((runtime.outputValue(xOffset)?.numberValue ?? .nan) - expected) < 1e-9)
        }
    }

    @Test func screenOutputsFollowPresentWithoutAnyWires() throws {
        typealias Port = OrigamiGraph.SourcePort
        func makeGraph() -> (OrigamiGraph, Layer, Layer, Layer) {
            let home = Layer.newPage(name: "Home")
            let detail = Layer.newPage(name: "Detail")
            let screen = Layer(name: "Screen", kind: .screen,
                               properties: [.size: .size(Size2(width: 375, height: 667))], children: [home, detail])
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.layers = [1: home, 2: detail]
            graph.nodes = [
                1: PatchNode(kind: PatchKind.view, position: Point2(x: 400, y: 300), layerID: home.id),
                2: PatchNode(kind: PatchKind.view, position: Point2(x: 400, y: 500), layerID: detail.id),
                3: PatchNode(kind: "startPulse", position: Point2(x: 700, y: 500)),
            ]
            let outputs: [Port] = [
                Port(id: 11, name: "Progress", tag: 1001),
                Port(id: 12, name: "Presented", tag: 1002),
                Port(id: 13, name: "X Offset", tag: 1003),
            ]
            graph.patches = [
                1: .init(builtin: 7000, prototype: "ios.Screen", name: "Home", inputs: [], outputs: outputs),
                2: .init(builtin: 7000, prototype: "ios.Screen", name: "Detail", inputs: [
                    Port(id: 21, name: "Present"),
                    Port(id: 22, name: "Transition", defaultValue: .number(2)),
                ], outputs: outputs),
                3: .init(builtin: 4021, prototype: "", name: "When Prototype Starts", inputs: [], outputs: [
                    Port(id: 31, name: "Pulse"),
                ]),
            ]
            graph.patchOrder = [1, 2, 3]
            graph.connections = [(3, 31, 2, 21)]
            return (graph, screen, home, detail)
        }
        @MainActor func values(_ runtime: Runtime, _ graph: OrigamiGraph, _ patch: UInt64) throws -> (Double, Bool, Double) {
            let progress = try #require(graph.routedOutputs[patch]?[11])
            let presented = try #require(graph.routedOutputs[patch]?[12])
            let xOffset = try #require(graph.routedOutputs[patch]?[13])
            return (runtime.outputValue(progress)?.numberValue ?? .nan,
                    runtime.outputValue(presented)?.boolValue ?? false,
                    runtime.outputValue(xOffset)?.numberValue ?? .nan)
        }

        // With nothing wired, the first page is presented and the second is not.
        var (quiet, quietScreen, _, _) = makeGraph()
        var quietCables: [Connection] = []
        quiet.attachNavigation(to: quietScreen, cables: &quietCables)
        let quietRuntime = Runtime(document: Document(screen: quietScreen, graph: Graph(nodes: Array(quiet.nodes.values) + quiet.generated)))
        quietRuntime.tick(dt: 1.0 / 60)
        let quietHome = try values(quietRuntime, quiet, 1), quietDetail = try values(quietRuntime, quiet, 2)
        #expect(quietHome.0 == 1 && quietHome.1 && abs(quietHome.2 + Navigation.parallax * 375) < 1e-9)
        #expect(quietDetail.0 == 0 && !quietDetail.1 && quietDetail.2 == 0)

        // Instant presents Detail without pulsing Home's Dismiss.
        var (wired, wiredScreen, home, detail) = makeGraph()
        var wiredCables: [Connection] = []
        wired.attachNavigation(to: wiredScreen, cables: &wiredCables)
        let go = try #require(wired.routedInputs[2]?[21])
        let pulse = try #require(wired.nodes[3]).id
        wiredCables.append(Connection(from: PortRef(node: pulse, port: "pulse"), to: go))
        let wiredRuntime = Runtime(document: Document(screen: wiredScreen, graph: Graph(nodes: Array(wired.nodes.values) + wired.generated, connections: wiredCables)))
        wiredRuntime.tick(dt: 1.0 / 60)
        let wiredHome = try values(wiredRuntime, wired, 1), wiredDetail = try values(wiredRuntime, wired, 2)
        #expect(wiredRuntime.navigation.stack.map(\.page) == [home.id, detail.id])
        #expect(wiredHome == quietHome)
        #expect(wiredDetail.0 == 1 && wiredDetail.1 && abs(wiredDetail.2 + Navigation.parallax * 375) < 1e-9)
    }

    @Test func desktopScreenOutputsBindWithoutATransition() throws {
        typealias Port = OrigamiGraph.SourcePort
        let page = Layer.newPage(name: "Home")
        let screen = Layer(name: "Screen", kind: .screen,
                           properties: [.size: .size(Size2(width: 375, height: 667))], children: [page])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.layers = [1: page]
        graph.nodes = [1: PatchNode(kind: PatchKind.view, position: Point2(x: 400, y: 300), layerID: page.id)]
        graph.patches = [1: .init(builtin: 7000, prototype: "desktop.Screen", name: "Home", inputs: [], outputs: [
            Port(id: 11, name: "Progress", tag: 1001),
            Port(id: 12, name: "Presented", tag: 1002),
        ])]
        graph.patchOrder = [1]
        var cables: [Connection] = []
        graph.attachNavigation(to: screen, cables: &cables)
        let show = try #require(graph.generated.first { $0.kind == PatchKind.navigate })
        #expect(show.inputs["style"] == .text(Navigation.Style.replace.rawValue))
        #expect(graph.generated.allSatisfy { $0.kind != "multiply" })
        let progress = try #require(graph.routedOutputs[1]?[11])
        let presented = try #require(graph.routedOutputs[1]?[12])
        let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(progress)?.numberValue == 1)
        #expect(runtime.outputValue(presented)?.boolValue == true)
    }

    @Test func iosScreenEdgeSwipeIsNotAnUnsupportedLayerProperty() throws {
        for enabled in [true, false] {
            let result = try OrigamiImport.load(OrigamiFixture.pageWithEdgeSwipe(enabled))
            #expect(result.package.document.screen.pages.count == 1)
            #expect(!result.warnings.contains { $0.contains("Edge Swipe") })
        }
    }

    @Test func extraOperandsAffectTheImportedResult() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph(operandCount: 3))
        let layer = try #require(result.package.document.screen.children.first)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(layer.id)?.opacity == 0.75)
    }

    @Test func compatibleNewerWritersOpenButIncompatibleFilesDoNot() throws {
        for (version, compatibility) in [(Int32(125), Int32(125)), (132, 130), (133, 132)] {
            let file = OrigamiFixture.graph(version: version, compatibility: compatibility)
            let result = try OrigamiImport.load(file)
            #expect(result.package.document.screen.children.first?.name == "Imported card")
        }
        for version: Int32 in [-1, 0, 124] {
            let file = OrigamiFixture.graph(version: version, compatibility: 124)
            #expect(throws: OrigamiImport.Error.formatTooOld) { try OrigamiImport.load(file) }
        }
        let newer = OrigamiFixture.graph(version: 133, compatibility: 133)
        let zip = OrigamiFixture.zip([("Example.diamond/graph", newer)])
        #expect(throws: OrigamiImport.Error.formatTooNew) { try OrigamiImport.load(zip) }
    }

    @Test func mainResourceWinsOverBookmarksPreviewsAndNamesakes() throws {
        let graph = OrigamiFixture.graph(resource: "Card.png")
        let sidecars = ["42.bookmark", "42.preview.png", "42.jpg"]
        for (names, expected) in [(["42.png", "Card.png"], "42.png"), (["Card.png"], "Card.png"), ([], nil)] {
            let entries = (sidecars + names).map { ("Example.diamond/resources/\($0)", Data($0.utf8)) }
            let archive = OrigamiFixture.zip([("Example.diamond/graph", graph)] + entries)
            var selected: String?
            let result = try OrigamiImport.load(archive, sourceProfile: .sRGB, preview: nil) {
                selected = $0.resourceNames[42]
            }
            #expect(selected == expected)
            #expect(result.warnings.contains { $0.contains("Resource 42 was not found") } == (expected == nil))
            if let expected { #expect(result.package.assets[expected] == Data(expected.utf8)) }
        }
    }

    @Test func directResourcesWinBeforeFlatteningAndReopenWithTheirOwnBytes() throws {
        let graph = OrigamiFixture.graph(resource: "Card.png")
        let files = [
            ("Example.diamond/graph", graph),
            ("Example.diamond/42.png", Data([1])),
            ("Example.diamond/Previews/42.PNG", Data([2])),
            ("Example.diamond/resources/nested/42.png", Data([3])),
            ("Example.diamond/resources/42.png", Data([4])),
            ("Example.diamond/resources/42.BOOKMARK", Data([5])),
            ("Example.diamond/resources/preview.png", Data([6])),
            ("Example.diamond/preview.png", Data([7])),
            ("Elsewhere/42.png", Data([8])),
        ]
        for entries in [files, Array(files.reversed())] {
            let result = try OrigamiImport.load(OrigamiFixture.zip(entries))
            let reopened = try DocumentPackage(archive: result.package.archived())
            #expect(reopened.assets == ["42.png": Data([4]), "preview.png": Data([6])])
            #expect(reopened.document.screen.origamiImageNames?["42.png"] == "Card.png")
            let omitted = ["42.png", "Previews/42.PNG", "preview.png", "resources/nested/42.png"].map {
                "Asset Example.diamond/\($0) was omitted because another asset has the same filename."
            }
            #expect(result.warnings.filter { $0.hasPrefix("Asset ") } == omitted)
            #expect(!result.warnings.contains { $0.contains("Resource 42 was not found") })
        }
    }

    @Test func originalNameInResourcesPrecedesLegacyIDButLegacyFilesStillWork() throws {
        let graph = OrigamiFixture.graph(resource: "Card.png")
        for canonical in [true, false] {
            var files = [("Example.diamond/graph", graph), ("Example.diamond/legacy/42.png", Data([1]))]
            if canonical { files.append(("Example.diamond/resources/Card.png", Data([2]))) }
            var selected: String?
            let result = try OrigamiImport.load(OrigamiFixture.zip(files), sourceProfile: .sRGB, preview: nil) {
                selected = $0.resourceNames[42]
            }
            let name = try #require(selected)
            #expect(name == (canonical ? "Card.png" : "42.png"))
            #expect(result.package.assets[name] == Data([canonical ? 2 : 1]))
        }
    }

    @Test func directResourcesMustHaveDistinctPackageNames() throws {
        let archive = OrigamiFixture.zip([
            ("Example.diamond/graph", OrigamiFixture.graph(resource: "Card.png")),
            ("Example.diamond/resources/42.PNG", Data([1])),
            ("Example.diamond/resources/42.png", Data([2])),
        ])
        #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiImport.load(archive) }
    }

    @Test func importsStoredZipAssetsAndRejectsBadChecksum() throws {
        let archive = OrigamiFixture.zip([
            ("Example.diamond/graph", OrigamiFixture.graph()),
            ("Example.diamond/resources/42.png", Data([1, 2, 3])),
        ])
        let result = try OrigamiImport.load(archive)
        #expect(result.package.assets["42.png"] == Data([1, 2, 3]))
        var corrupt = archive
        let payload = 30 + "Example.diamond/graph".utf8.count
        corrupt[payload + 4] = 0
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(corrupt) }
    }

    @Test func importsSlicesAtTheirOwnOrigin() throws {
        let graph = OrigamiFixture.graph()
        let zip = OrigamiFixture.zip([("Example.diamond/graph", graph)])
        for file in [graph, zip] {
            let data = Data(repeating: 0xff, count: 37) + file
            let result = try OrigamiImport.load(data.dropFirst(37))
            #expect(result.package.document.screen.children.first?.name == "Imported card")
        }
    }

    @Test func numberDrivesAllFourBackgroundChannelsAfterReopening() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph(property: "Background"))
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let card = try #require(document.screen.children.first)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.find(card.id)?.value(.fill) == .color(ColorValue(white: 0.5, alpha: 0.5)))
        #expect(!result.warnings.contains { $0.contains("connection") })
    }

    @Test func sizeBuilderDrivesBoundViewAfterEditingAndReopening() throws {
        let result = try OrigamiImport.load(OrigamiFixture.sizeBuilderGraph())
        let store = DocumentStore(package: result.package)
        let layer = try #require(store.document.screen.children.first)
        let builder = try #require(store.document.graph.nodes.first { $0.kind == "makeSize" })
        let output = PortRef(node: builder.id, port: "size")
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(output) == .size(Size2(width: 120, height: 48)))
        #expect(runtime.resolved.find(layer.id)?.size == Size2(width: 120, height: 48))

        store.setLiteral(.number(82), node: builder.id, port: "height")
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let replay = Runtime(document: reopened)
        replay.tick(dt: 1.0 / 60)
        #expect(replay.outputValue(output) == .size(Size2(width: 120, height: 82)))
        #expect(replay.resolved.find(layer.id)?.size == Size2(width: 120, height: 82))
    }

    @Test func sizeBuilderKeepsNonFixedAxisThroughBinding() throws {
        let result = try OrigamiImport.load(OrigamiFixture.sizeBuilderGraph(widthMode: 2))
        let store = DocumentStore(package: result.package)
        let card = try #require(store.document.screen.children.first)
        // In free layout only an absolute child grows to the parent’s width.
        store.setProperty(.absolute, of: card.id, to: .bool(true))
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let layer = try #require(reopened.screen.children.first)
        #expect(layer.value(.widthMode) == .text("Grow"))
        #expect(layer.value(.heightMode) == .text("Fixed"))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(layer.id)?.size == Size2(width: runtime.resolved.size.width, height: 48))
    }

    @Test func percentWidthSurvivesSizeBuilderAndBinding() throws {
        let imported = try OrigamiImport.load(OrigamiFixture.sizeBuilderGraph(widthMode: 3, width: 0.25))
        let document = try PaperModel.Document.decode(from: imported.package.document.encoded())
        let layer = try #require(document.screen.children.first)
        #expect(layer.value(.widthMode) == .text("Percent"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(layer.id)?.size == Size2(width: runtime.resolved.size.width / 4, height: 48))
    }

    @Test func optionPickerPreservesSizeModesThroughBinding() throws {
        let grow = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(option: 0)).package.document
        let growLayer = try #require(grow.screen.children.first)
        #expect(growLayer.value(.widthMode) == .text("Grow"))
        #expect(growLayer.value(.heightMode) == .text("Grow"))

        let fixed = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(option: 1)).package.document
        let fixedLayer = try #require(fixed.screen.children.first)
        #expect(fixedLayer.value(.widthMode) == .text("Fixed"))
        #expect(fixedLayer.value(.heightMode) == .text("Fixed"))

        let dynamic = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(option: 0, dynamicOption: true)).package.document
        let dynamicLayer = try #require(dynamic.screen.children.first)
        #expect(dynamicLayer.value(.widthMode) == .text("Grow"))
        #expect(dynamicLayer.value(.heightMode) == .text("Grow"))
        let view = try #require(dynamic.graph.viewNode(layer: dynamicLayer.id))
        let modeNodes = dynamic.graph.nodes.filter { $0.kind == "origamiOptionPicker" && $0.valueType == .text }
        #expect(modeNodes.count == 1)
        let modes = try #require(modeNodes.first)
        #expect(modes.inputs["value0"] == .text("Grow"))
        #expect(modes.inputs["value1"] == .text("Fixed"))
        #expect(dynamic.graph.connections.contains {
            $0.from == PortRef(node: modes.id, port: "value") && $0.to == PortRef(node: view.id, port: "widthMode")
        })
        #expect(dynamic.graph.connections.contains {
            $0.from == PortRef(node: modes.id, port: "value") && $0.to == PortRef(node: view.id, port: "heightMode")
        })
        let runtime = Runtime(document: dynamic)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(dynamicLayer.id)?.value(.widthMode) == .text("Grow"))
        #expect(runtime.resolved.find(dynamicLayer.id)?.value(.heightMode) == .text("Grow"))
    }

    @Test func sharedNestedOptionPickersKeepOneCompanionPerSelector() throws {
        let document = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(nested: true)).package.document
        let layer = try #require(document.screen.children.first)
        #expect(layer.value(.widthMode) == .text("Grow"))
        #expect(layer.value(.heightMode) == .text("Grow"))
        let modeNodes = document.graph.nodes.filter { $0.kind == "origamiOptionPicker" && $0.valueType == .text }
        #expect(modeNodes.count == 2)
        let inner = try #require(modeNodes.first { $0.inputCount == 2 })
        let outer = try #require(modeNodes.first { $0.inputCount == 3 })
        #expect(inner.inputs["value0"] == .text("Grow"))
        #expect(inner.inputs["value1"] == .text("Fixed"))
        #expect(outer.inputs["value0"] == nil)
        #expect(outer.inputs["value1"] == nil)
        #expect(outer.inputs["value2"] == .text("Grow"))
        let outerInputs = document.graph.connections.filter {
            $0.to.node == outer.id && ($0.to.port == "value0" || $0.to.port == "value1")
        }
        #expect(outerInputs.count == 2)
        #expect(outerInputs.allSatisfy { $0.from == PortRef(node: inner.id, port: "value") })
        let view = try #require(document.graph.viewNode(layer: layer.id))
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: outer.id, port: "value") && $0.to == PortRef(node: view.id, port: "widthMode")
        })
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: outer.id, port: "value") && $0.to == PortRef(node: view.id, port: "heightMode")
        })
    }

    @Test(arguments: [nil, UInt64(0), UInt64(99)])
    func builtin7500MapsForceAndImportedInteractionBehavior(target: UInt64?) throws {
        typealias Port = OrigamiGraph.SourcePort
        var page = Layer.newPage(name: "Page")
        page.set(.opacity, .number(0))
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 375, height: 667))],
                           children: [page])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [10: .init(builtin: 7500, prototype: "builtin.layer.interaction", name: "Interaction", inputs: [
            Port(id: 100, name: "Layer"),
            Port(id: 101, name: "Enable", defaultValue: .bool(true)),
        ], outputs: [
            Port(id: 200, name: "Down"), Port(id: 201, name: "Tap"),
            Port(id: 202, name: "Position"), Port(id: 203, name: "Force"),
        ])]
        graph.patchOrder = [10]
        graph.targets[100] = target
        try graph.createNodes()
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        let node = try #require(graph.nodes[10])
        #expect(node.layerID == (target == 99 ? nil : screen.id))
        #expect(node.kind == PatchKind.interaction)
        #expect(node.origamiInteraction == true)
        #expect(node.observesDescendantTouches == true)
        #expect(graph.ports[10]?[203] == "force")
        let ports = PatchRegistry.standard.ports(for: node)
        #expect(ports.output("force")?.type == .number)
        #expect(PatchRegistry.standard.ports(for: PatchNode(kind: PatchKind.interaction)).output("force") == nil)

        // A global touch is independent of whether the page can be hit.
        let runtime = Runtime(document: Document(screen: screen, graph: Graph(nodes: [node])))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchDown(Point2(x: 120, y: 180)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: node.id, port: "down")) == .bool(target != 99))
        let position = target == 99 ? Point2.zero : Point2(x: -67.5, y: -153.5)
        #expect(runtime.outputValue(.init(node: node.id, port: "position")) == .point(position))
    }

    @Test func rejectsTruncatedAndInvalidGraphs() {
        let graph = OrigamiFixture.graph()
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(Data(graph.prefix(12))) }
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(Data([0, 1, 2, 3])) }
        var corrupt = graph
        corrupt[0] = 0xff
        corrupt[1] = 0xff
        corrupt[2] = 0xff
        corrupt[3] = 0x7f
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(corrupt) }
    }
}

/// Builds a small ORGM file without relying on another application's installation.
enum OrigamiFixture {
    struct Builder {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

        mutating func file(_ fields: [Int] = [4], version: Int32 = 132, compatibility: Int32 = 130) -> Int {
            let root = table(16, [0, 1] + fields)
            number(0, UInt64(root), 4)
            number(slot(root, 0), UInt64(UInt32(bitPattern: compatibility)), 4)
            number(slot(root, 1), UInt64(UInt32(bitPattern: version)), 4)
            return root
        }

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

    static func zip(_ entries: [(String, Data)]) -> Data {
        func little(_ value: UInt64, _ count: Int) -> Data {
            Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func crc(_ bytes: Data) -> UInt32 {
            var value: UInt32 = 0xffffffff
            for byte in bytes {
                value ^= UInt32(byte)
                for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xedb88320) }
            }
            return value ^ 0xffffffff
        }
        var archive = Data(), directory = Data()
        for (path, content) in entries {
            let name = Data(path.utf8), offset = archive.count, sum = crc(content)
            archive.append(little(0x04034b50, 4))
            archive.append(little(20, 2))
            archive.append(little(0, 2))
            archive.append(little(0, 2))
            archive.append(Data(count: 4))
            archive.append(little(UInt64(sum), 4))
            archive.append(little(UInt64(content.count), 4))
            archive.append(little(UInt64(content.count), 4))
            archive.append(little(UInt64(name.count), 2))
            archive.append(little(0, 2))
            archive.append(name)
            archive.append(content)
            directory.append(little(0x02014b50, 4))
            directory.append(little(20, 2))
            directory.append(little(20, 2))
            directory.append(little(0, 2))
            directory.append(little(0, 2))
            directory.append(Data(count: 4))
            directory.append(little(UInt64(sum), 4))
            directory.append(little(UInt64(content.count), 4))
            directory.append(little(UInt64(content.count), 4))
            directory.append(little(UInt64(name.count), 2))
            directory.append(Data(count: 12))
            directory.append(little(UInt64(offset), 4))
            directory.append(name)
        }
        let start = archive.count
        archive.append(directory)
        archive.append(little(0x06054b50, 4))
        archive.append(Data(count: 4))
        archive.append(little(UInt64(entries.count), 2))
        archive.append(little(UInt64(entries.count), 2))
        archive.append(little(UInt64(directory.count), 4))
        archive.append(little(UInt64(start), 4))
        archive.append(little(0, 2))
        return archive
    }

    static func dimensionTable(_ b: inout Builder, mode: UInt64, value: Double) -> Int {
        let t = b.table(2, [0, 1])
        b.number(b.slot(t, 0), mode, 1)
        b.number(b.slot(t, 1), value.bitPattern, 8)
        return t
    }

    static func sizeTable(_ b: inout Builder, widthMode: UInt64, width: Double, heightMode: UInt64, height: Double) -> Int {
        let value = b.table(13, [0, 12])
        b.number(b.slot(value, 0), 17, 1)
        let dimensions = b.table(2, [0, 1])
        b.link(b.slot(value, 12), dimensions)
        let x = dimensionTable(&b, mode: widthMode, value: width)
        let y = dimensionTable(&b, mode: heightMode, value: height)
        b.link(b.slot(dimensions, 0), x)
        b.link(b.slot(dimensions, 1), y)
        return value
    }

    static func typeInfo(_ b: inout Builder, type: UInt64, subtype: UInt64 = 0) -> Int {
        let t = b.table(2, [0, 1])
        b.number(b.slot(t, 0), type, 1)
        b.number(b.slot(t, 1), subtype, 1)
        return t
    }

    static func numberValue(_ b: inout Builder, _ value: Double) -> Int {
        let t = b.table(2, [0, 1])
        b.number(b.slot(t, 0), 0, 1)
        b.number(b.slot(t, 1), value.bitPattern, 8)
        return t
    }

    static func optionPort(_ b: inout Builder, id: UInt64, option: Double) -> Int {
        let port = b.table(5, [0, 2, 3, 4])
        b.number(b.slot(port, 0), id, 8)
        let name = b.string("Option")
        b.link(b.slot(port, 2), name)
        let info = typeInfo(&b, type: 6)
        b.link(b.slot(port, 3), info)
        let value = numberValue(&b, option)
        b.link(b.slot(port, 4), value)
        return port
    }

    static func sizePort(
        _ b: inout Builder, id: UInt64, name: String,
        widthMode: UInt64, width: Double, heightMode: UInt64, height: Double
    ) -> Int {
        let port = b.table(5, [0, 2, 3, 4])
        b.number(b.slot(port, 0), id, 8)
        let portName = b.string(name)
        b.link(b.slot(port, 2), portName)
        let info = typeInfo(&b, type: 17)
        b.link(b.slot(port, 3), info)
        let value = sizeTable(&b, widthMode: widthMode, width: width, heightMode: heightMode, height: height)
        b.link(b.slot(port, 4), value)
        return port
    }

    static func sizeOutputPort(_ b: inout Builder, id: UInt64, name: String) -> Int {
        let port = b.table(4, [0, 2, 3])
        b.number(b.slot(port, 0), id, 8)
        let portName = b.string(name)
        b.link(b.slot(port, 2), portName)
        let info = typeInfo(&b, type: 17)
        b.link(b.slot(port, 3), info)
        return port
    }

    static func cable(_ b: inout Builder, vector: Int, index: Int, from: (UInt64, UInt64), to: (UInt64, UInt64)) {
        let t = b.table(4, [0, 1, 2, 3])
        b.link(vector + 4 + index * 4, t)
        b.number(b.slot(t, 0), from.0, 8)
        b.number(b.slot(t, 1), from.1, 8)
        b.number(b.slot(t, 2), to.0, 8)
        b.number(b.slot(t, 3), to.1, 8)
    }

    static func legacyShapeLayer() -> Data {
        var b = Builder()
        let root = b.file()
        let patch = b.table(11, [3, 9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(1)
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
        b.number(b.slot(layer, 1), 7001, 2)
        let name = b.string("Drawing")
        b.link(b.slot(layer, 4), name)
        let inputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        let port = b.table(5, [0, 2])
        b.link(inputs + 4, port)
        b.number(b.slot(port, 0), 99, 8)
        let portName = b.string("Position")
        b.link(b.slot(port, 2), portName)
        return b.data
    }

    static func drawingCount() -> Data {
        var b = Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(2)
        b.link(b.slot(graph, 9), patches)
        func ports(_ patch: Int, _ slot: Int, _ entries: [(UInt64, String, UInt64)]) {
            let vector = b.vector(entries.count)
            b.link(b.slot(patch, slot), vector)
            for (index, entry) in entries.enumerated() {
                let port = b.table(4, [0, 2, 3])
                b.link(vector + 4 * (index + 1), port)
                b.number(b.slot(port, 0), entry.0, 8)
                let name = b.string(entry.1)
                b.link(b.slot(port, 2), name)
                let info = typeInfo(&b, type: entry.2)
                b.link(b.slot(port, 3), info)
            }
        }
        let drawing = b.table(7, [0, 2, 5, 6])
        b.link(patches + 4, drawing)
        b.number(b.slot(drawing, 0), 1, 8)
        let prototype = b.string("com.facebook.local.1")
        b.link(b.slot(drawing, 2), prototype)
        ports(drawing, 5, [(11, "Sample", 5), (12, "Position", 1)])
        ports(drawing, 6, [(13, "Shape", 13)])
        let count = b.table(7, [0, 1, 5, 6])
        b.link(patches + 8, count)
        b.number(b.slot(count, 0), 2, 8)
        b.number(b.slot(count, 1), 9004, 2)
        ports(count, 5, [(21, "Array", 13)])
        ports(count, 6, [(22, "", 6)])
        let cables = b.vector(1)
        b.link(b.slot(graph, 10), cables)
        cable(&b, vector: cables, index: 0, from: (1, 13), to: (2, 21))
        return b.data
    }

    static func boundedBinding() -> Data {
        var b = Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(2)
        b.link(b.slot(graph, 9), patches)
        for id in 1...2 {
            let node = b.table(7, [0, 1, 4, 5, 6])
            b.link(patches + id * 4, node)
            b.number(b.slot(node, 0), UInt64(id), 8)
            b.number(b.slot(node, 1), 4001, 2)
            let label = b.string(id == 1 ? "Source" : "Binding")
            b.link(b.slot(node, 4), label)
            for side in [5, 6] {
                let ports = b.vector(1)
                b.link(b.slot(node, side), ports)
                let port = b.table(4, [0, 2, 3])
                b.link(ports + 4, port)
                b.number(b.slot(port, 0), UInt64(id * 10 + side), 8)
                let name = b.string("Amount")
                b.link(b.slot(port, 2), name)
                let info = b.table(4, id == 2 && side == 5 ? [2, 3] : [])
                b.link(b.slot(port, 3), info)
                if id == 2 && side == 5 {
                    let low = numberValue(&b, -2), high = numberValue(&b, 1)
                    b.link(b.slot(info, 2), low)
                    b.link(b.slot(info, 3), high)
                }
            }
        }
        let cables = b.vector(1)
        b.link(b.slot(graph, 10), cables)
        cable(&b, vector: cables, index: 0, from: (1, 16), to: (2, 25))
        return b.data
    }

    static func vectorAddition() -> Data {
        var b = Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(7)
        b.link(b.slot(graph, 9), patches)
        func patch(_ id: UInt64, _ name: String, type: UInt64, add: Bool = false) {
            let node = b.table(7, [0, 1, 4, 5, 6])
            b.link(patches + Int(id) * 4, node)
            b.number(b.slot(node, 0), id, 8)
            b.number(b.slot(node, 1), add ? 1000 : 4001, 2)
            let label = b.string(name)
            b.link(b.slot(node, 4), label)
            for side in [5, 6] {
                let count = add && side == 5 ? 4 : 1
                let ports = b.vector(count)
                b.link(b.slot(node, side), ports)
                for index in 0..<count {
                    let literal = index == 2
                    let port = b.table(5, literal ? [0, 3, 4] : [0, 3])
                    b.link(ports + 4 + index * 4, port)
                    b.number(b.slot(port, 0), id * 10 + (side == 5 ? UInt64(index) : 9), 8)
                    let info = typeInfo(&b, type: type, subtype: name == "Position" ? 1 : 0)
                    b.link(b.slot(port, 3), info)
                    if literal {
                        let value = b.table(6, [0, 3])
                        b.link(b.slot(port, 4), value)
                        b.number(b.slot(value, 0), 2, 1)
                        for (axis, component) in [1.0, -2.0, 7.0].enumerated() {
                            b.number(b.slot(value, 3) + 8 * axis, component.bitPattern, 8)
                        }
                    }
                }
            }
        }
        patch(1, "Point", type: 1)
        patch(2, "Size", type: 17)
        patch(3, "Scalar", type: 0)
        patch(4, "Sum", type: 2, add: true)
        patch(5, "Position", type: 2)
        patch(6, "Flat", type: 1)
        patch(7, "X", type: 0)
        let cables = b.vector(6)
        b.link(b.slot(graph, 10), cables)
        cable(&b, vector: cables, index: 0, from: (1, 19), to: (4, 40))
        cable(&b, vector: cables, index: 1, from: (2, 29), to: (4, 41))
        cable(&b, vector: cables, index: 2, from: (3, 39), to: (4, 43))
        for id in 5...7 {
            cable(&b, vector: cables, index: id - 2, from: (4, 49), to: (UInt64(id), UInt64(id * 10)))
        }
        return b.data
    }

    static func boundSizeGraph(_ b: inout Builder, count: Int) -> (Int, Int) {
        let root = b.file()
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(count)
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
        b.number(b.slot(layer, 1), 7000, 2)
        let layerName = b.string("Imported card")
        b.link(b.slot(layer, 4), layerName)
        let layerInputs = b.vector(1)
        b.link(b.slot(layer, 5), layerInputs)
        let layerSize = sizePort(&b, id: 99, name: "Size", widthMode: 0, width: 300, heightMode: 0, height: 300)
        b.link(layerInputs + 4, layerSize)

        let binding = b.table(11, [0, 1, 2, 4, 5, 6])
        b.link(patches + 8, binding)
        b.number(b.slot(binding, 0), 43, 8)
        b.number(b.slot(binding, 1), 4001, 2)
        let bindingProto = b.string("builtin.layer.binding")
        b.link(b.slot(binding, 2), bindingProto)
        let bindingName = b.string("Size")
        b.link(b.slot(binding, 4), bindingName)
        let bindingInputs = b.vector(1)
        b.link(b.slot(binding, 5), bindingInputs)
        let bindingInput = sizePort(&b, id: 100, name: "Size", widthMode: 0, width: 300, heightMode: 0, height: 300)
        b.link(bindingInputs + 4, bindingInput)
        let bindingOutputs = b.vector(1)
        b.link(b.slot(binding, 6), bindingOutputs)
        let bindingOutput = sizeOutputPort(&b, id: 101, name: "Size")
        b.link(bindingOutputs + 4, bindingOutput)
        return (patch, patches)
    }

    static func sizeBuilderGraph(widthMode: UInt64 = 0, width: Double = 120) -> Data {
        var b = Builder()
        let (patch, patches) = boundSizeGraph(&b, count: 3)
        let point = b.table(11, [0, 1, 2, 5, 6])
        b.link(patches + 12, point)
        b.number(b.slot(point, 0), 44, 8)
        b.number(b.slot(point, 1), 8000, 2)
        let prototype = b.string("builtin.point")
        b.link(b.slot(point, 2), prototype)
        let inputs = b.vector(2)
        b.link(b.slot(point, 5), inputs)
        for (index, axis) in ["W", "H"].enumerated() {
            let port = b.table(5, [0, 2, 3, 4])
            b.link(inputs + 4 + index * 4, port)
            b.number(b.slot(port, 0), UInt64(102 + index), 8)
            let name = b.string(axis)
            b.link(b.slot(port, 2), name)
            let info = typeInfo(&b, type: 16)
            b.link(b.slot(port, 3), info)
            let value = b.table(12, [0, 11])
            b.link(b.slot(port, 4), value)
            b.number(b.slot(value, 0), 16, 1)
            let dimension = dimensionTable(&b, mode: index == 0 ? widthMode : 0, value: index == 0 ? width : 48)
            b.link(b.slot(value, 11), dimension)
        }
        let outputs = b.vector(1)
        b.link(b.slot(point, 6), outputs)
        let output = sizeOutputPort(&b, id: 104, name: "")
        b.link(outputs + 4, output)
        let cables = b.vector(2)
        b.link(b.slot(patch, 10), cables)
        cable(&b, vector: cables, index: 0, from: (44, 104), to: (43, 100))
        cable(&b, vector: cables, index: 1, from: (43, 101), to: (42, 99))
        return b.data
    }

    static func dimensionModeGraph(option: Double = 0, dynamicOption: Bool = false, nested: Bool = false) -> Data {
        var b = Builder()
        let (patch, patches) = boundSizeGraph(&b, count: nested ? 5 : (dynamicOption ? 4 : 3))

        let picker = b.table(11, [0, 1, 2, 4, 5, 6])
        b.link(patches + 12, picker)
        b.number(b.slot(picker, 0), 44, 8)
        b.number(b.slot(picker, 1), 4000, 2)
        let pickerProto = b.string("builtin.multiplexer")
        b.link(b.slot(picker, 2), pickerProto)
        let pickerName = b.string("Option Picker")
        b.link(b.slot(picker, 4), pickerName)
        let pickerInputs = b.vector(3)
        b.link(b.slot(picker, 5), pickerInputs)
        let pickerOption = optionPort(&b, id: 102, option: option)
        b.link(pickerInputs + 4, pickerOption)
        let pickerValue0 = sizePort(&b, id: 103, name: "", widthMode: 2, width: 150, heightMode: 2, height: 150)
        b.link(pickerInputs + 8, pickerValue0)
        let pickerValue1 = sizePort(&b, id: 104, name: "", widthMode: 0, width: 40, heightMode: 0, height: 20)
        b.link(pickerInputs + 12, pickerValue1)
        let pickerOutputs = b.vector(1)
        b.link(b.slot(picker, 6), pickerOutputs)
        let pickerOutput = sizeOutputPort(&b, id: 105, name: "")
        b.link(pickerOutputs + 4, pickerOutput)

        var bindingSourcePort: UInt64 = 105
        var counterPatch: UInt64 = 45
        var counterPatchIndex = 3
        if nested {
            let outer = b.table(11, [0, 1, 2, 4, 5, 6])
            b.link(patches + 16, outer)
            b.number(b.slot(outer, 0), 45, 8)
            b.number(b.slot(outer, 1), 4000, 2)
            let outerProto = b.string("builtin.multiplexer")
            b.link(b.slot(outer, 2), outerProto)
            let outerName = b.string("Outer Option Picker")
            b.link(b.slot(outer, 4), outerName)
            let outerInputs = b.vector(4)
            b.link(b.slot(outer, 5), outerInputs)
            let outerOption = optionPort(&b, id: 112, option: 0)
            b.link(outerInputs + 4, outerOption)
            let outerValue0 = sizePort(&b, id: 113, name: "", widthMode: 0, width: 40, heightMode: 0, height: 20)
            b.link(outerInputs + 8, outerValue0)
            let outerValue1 = sizePort(&b, id: 114, name: "", widthMode: 0, width: 40, heightMode: 0, height: 20)
            b.link(outerInputs + 12, outerValue1)
            let outerValue2 = sizePort(&b, id: 115, name: "", widthMode: 2, width: 150, heightMode: 2, height: 150)
            b.link(outerInputs + 16, outerValue2)
            let outerOutputs = b.vector(1)
            b.link(b.slot(outer, 6), outerOutputs)
            let outerOutput = sizeOutputPort(&b, id: 116, name: "")
            b.link(outerOutputs + 4, outerOutput)
            bindingSourcePort = 116
            counterPatch = 46
            counterPatchIndex = 4
        }

        var counterOutputPort: UInt64 = 0
        if dynamicOption || nested {
            let counter = b.table(11, [0, 1, 2, 4, 5, 6])
            b.link(patches + 4 + counterPatchIndex * 4, counter)
            b.number(b.slot(counter, 0), counterPatch, 8)
            b.number(b.slot(counter, 1), 4007, 2)
            let counterProto = b.string("builtin.counter")
            b.link(b.slot(counter, 2), counterProto)
            let counterName = b.string("Counter")
            b.link(b.slot(counter, 4), counterName)
            let counterInputs = b.vector(1)
            b.link(b.slot(counter, 5), counterInputs)
            let increase = b.table(5, [0, 2])
            b.link(counterInputs + 4, increase)
            b.number(b.slot(increase, 0), 110, 8)
            let increaseName = b.string("Increase")
            b.link(b.slot(increase, 2), increaseName)
            let counterOutputs = b.vector(1)
            b.link(b.slot(counter, 6), counterOutputs)
            let counterOutput = b.table(4, [0, 2, 3])
            b.link(counterOutputs + 4, counterOutput)
            counterOutputPort = 117
            b.number(b.slot(counterOutput, 0), counterOutputPort, 8)
            let counterOutputName = b.string("")
            b.link(b.slot(counterOutput, 2), counterOutputName)
            let counterInfo = typeInfo(&b, type: 6)
            b.link(b.slot(counterOutput, 3), counterInfo)
        }

        let cables = b.vector(nested ? 6 : (dynamicOption ? 3 : 2))
        b.link(b.slot(patch, 10), cables)
        var cableIndex = 0
        if nested {
            cable(&b, vector: cables, index: cableIndex, from: (44, 105), to: (45, 113))
            cableIndex += 1
            cable(&b, vector: cables, index: cableIndex, from: (44, 105), to: (45, 114))
            cableIndex += 1
            cable(&b, vector: cables, index: cableIndex, from: (45, bindingSourcePort), to: (43, 100))
            cableIndex += 1
        } else {
            cable(&b, vector: cables, index: cableIndex, from: (44, bindingSourcePort), to: (43, 100))
            cableIndex += 1
        }
        cable(&b, vector: cables, index: cableIndex, from: (43, 101), to: (42, 99))
        cableIndex += 1
        if dynamicOption || nested {
            cable(&b, vector: cables, index: cableIndex, from: (counterPatch, counterOutputPort), to: (44, 102))
            cableIndex += 1
            if nested {
                cable(&b, vector: cables, index: cableIndex, from: (counterPatch, counterOutputPort), to: (45, 112))
            }
        }
        return b.data
    }

    static func colors() -> Data {
        var b = Builder()
        let root = b.file([3, 4])
        let patch = b.table(10, [9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(3)
        b.link(b.slot(patch, 9), patches)
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 10, 8)

        func inputs(_ index: Int, builtin: UInt64, count: Int) -> Int {
            let patch = b.table(6, [0, 1, 5])
            b.link(patches + 4 * (index + 1), patch)
            b.number(b.slot(patch, 0), UInt64(index + 1), 8)
            b.number(b.slot(patch, 1), builtin, 2)
            let ports = b.vector(count)
            b.link(b.slot(patch, 5), ports)
            return ports
        }
        func port(_ location: Int, id: UInt64, name: String, type: UInt64, subtype: UInt64 = 0, tag: UInt64 = 0) -> Int {
            let port = b.table(5, [0, 1, 2, 3, 4])
            b.link(location, port)
            b.number(b.slot(port, 0), id, 8)
            b.number(b.slot(port, 1), tag, 8)
            let label = b.string(name)
            b.link(b.slot(port, 2), label)
            let info = typeInfo(&b, type: type, subtype: subtype)
            b.link(b.slot(port, 3), info)
            return b.slot(port, 4)
        }
        func writeColor(_ offset: Int) {
            for (component, value) in [0.25, 0.75, 0.5, 0.625].enumerated() {
                b.number(offset + component * 8, value.bitPattern, 8)
            }
        }
        let card = inputs(0, builtin: 7000, count: 2)
        let background = port(card + 4, id: 10, name: "Background", type: 3, subtype: 4)
        let padding = port(card + 8, id: 11, name: "Padding", type: 3, subtype: 12)
        let clear = b.table(1, [0])
        b.number(b.slot(clear, 0), 3, 1)
        b.link(background, clear)
        let vector = b.table(8, [0, 4])
        b.number(b.slot(vector, 0), 3, 1)
        writeColor(b.slot(vector, 4))
        b.link(b.slot(entry, 1), vector)
        b.link(padding, vector)

        let binding = inputs(1, builtin: 4001, count: 1)
        let literal = port(binding + 4, id: 12, name: "Value", type: 30)
        let value = b.table(21, [0, 20])
        b.link(literal, value)
        b.number(b.slot(value, 0), 30, 1)
        let gradient = b.table(1, [0])
        b.link(b.slot(value, 20), gradient)
        let stops = b.vector(1)
        b.link(b.slot(gradient, 0), stops)
        let stop = b.table(5, [1])
        b.link(stops + 4, stop)
        writeColor(b.slot(stop, 1))

        let text = inputs(2, builtin: 7002, count: 1)
        let style = port(text + 4, id: 13, name: "Text Attributes", type: 18, tag: 188)
        let formatted = b.table(14, [0, 13])
        b.link(style, formatted)
        b.number(b.slot(formatted, 0), 18, 1)
        let attributes = b.table(2, [0, 1])
        b.link(b.slot(formatted, 13), attributes)
        b.number(b.slot(attributes, 0), 1, 8)
        let runs = b.vector(1)
        b.link(b.slot(attributes, 1), runs)
        let run = b.table(7, [0, 3])
        b.link(runs + 4, run)
        let range = b.table(2, [1])
        b.link(b.slot(run, 0), range)
        b.number(b.slot(range, 1), 1, 8)
        writeColor(b.slot(run, 3))
        return b.data
    }

    static func pagesWithSharedControl() -> Data {
        var b = Builder()
        let root = b.file()
        let patch = b.table(11, [3, 9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(3)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(3)
        b.link(b.slot(hierarchy, 1), children)
        for (index, prototype) in ["ios.Screen", "desktop.Screen", "builtin.layer.layer"].enumerated() {
            let id = UInt64(index + 1)
            let child = b.table(3, [0])
            b.link(children + 4 * (index + 1), child)
            b.number(b.slot(child, 0), id, 8)
            let layer = b.table(11, [0, 1, 2])
            b.link(patches + 4 * (index + 1), layer)
            b.number(b.slot(layer, 0), id, 8)
            b.number(b.slot(layer, 1), 7000, 2)
            let kind = b.string(prototype)
            b.link(b.slot(layer, 2), kind)
        }
        return b.data
    }

    static func pageWithEdgeSwipe(_ enabled: Bool) -> Data {
        var b = Builder()
        let root = b.file([3, 4])
        let patch = b.table(11, [3, 9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(1)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let layerHierarchy = b.table(3, [0])
        b.link(children + 4, layerHierarchy)
        b.number(b.slot(layerHierarchy, 0), 42, 8)
        let layer = b.table(11, [0, 1, 2, 4, 5])
        b.link(patches + 4, layer)
        b.number(b.slot(layer, 0), 42, 8)
        b.number(b.slot(layer, 1), 7000, 2)
        let prototype = b.string("ios.Screen")
        b.link(b.slot(layer, 2), prototype)
        let name = b.string("Screen")
        b.link(b.slot(layer, 4), name)
        let inputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        let port = b.table(8, [0, 1, 2, 3])
        b.link(inputs + 4, port)
        b.number(b.slot(port, 0), 99, 8)
        b.number(b.slot(port, 1), 104, 8)
        let portName = b.string("Edge Swipe")
        b.link(b.slot(port, 2), portName)
        let info = b.table(2, [0, 1])
        b.link(b.slot(port, 3), info)
        b.number(b.slot(info, 0), 5, 1)
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 99, 8)
        let value = b.table(7, [0, 6])
        b.link(b.slot(entry, 1), value)
        b.number(b.slot(value, 0), 5, 1)
        b.number(b.slot(value, 6), enabled ? 1 : 0, 1)
        return b.data
    }

    static func graph(property: String = "Opacity", operandCount: Int = 2,
                      version: Int32 = 132, compatibility: Int32 = 130, resource: String? = nil) -> Data {
        var b = Builder()
        let root = b.file(resource == nil ? [3, 4] : [2, 3, 4], version: version, compatibility: compatibility)
        if let resource {
            let resources = b.vector(1)
            b.link(b.slot(root, 2), resources)
            let info = b.table(9, [0, 1, 8])
            b.link(resources + 4, info)
            b.number(b.slot(info, 0), 42, 8)
            b.number(b.slot(info, 1), 7, 1)
            let name = b.string(resource)
            b.link(b.slot(info, 8), name)
        }
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(2)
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
        b.number(b.slot(layer, 1), 7000, 2)
        let name = b.string("Imported card")
        b.link(b.slot(layer, 4), name)
        let inputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        let port = b.table(5, [0, 2])
        b.link(inputs + 4, port)
        b.number(b.slot(port, 0), 99, 8)
        let portName = b.string(property)
        b.link(b.slot(port, 2), portName)
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 99, 8)
        let value = b.table(2, [1])
        b.link(b.slot(entry, 1), value)
        b.number(b.slot(value, 1), Double(0.4).bitPattern, 8)
        let add = b.table(11, [0, 1, 5, 6])
        b.link(patches + 8, add)
        b.number(b.slot(add, 0), 43, 8)
        b.number(b.slot(add, 1), 1000, 2)
        let addInputs = b.vector(operandCount)
        b.link(b.slot(add, 5), addInputs)
        for index in 0..<operandCount {
            let input = b.table(5, [0, 2, 4])
            b.link(addInputs + 4 + index * 4, input)
            b.number(b.slot(input, 0), UInt64(100 + index), 8)
            let label = b.string("")
            b.link(b.slot(input, 2), label)
            let literal = b.table(2, [1])
            b.link(b.slot(input, 4), literal)
            b.number(b.slot(literal, 1), Double(0.25).bitPattern, 8)
        }
        let outputs = b.vector(1)
        b.link(b.slot(add, 6), outputs)
        let output = b.table(3, [0, 2])
        b.link(outputs + 4, output)
        b.number(b.slot(output, 0), 200, 8)
        let outputName = b.string("Result")
        b.link(b.slot(output, 2), outputName)
        let cables = b.vector(1)
        b.link(b.slot(patch, 10), cables)
        let cable = b.table(4, [0, 1, 2, 3])
        b.link(cables + 4, cable)
        b.number(b.slot(cable, 0), 43, 8)
        b.number(b.slot(cable, 1), 200, 8)
        b.number(b.slot(cable, 2), 42, 8)
        b.number(b.slot(cable, 3), 99, 8)
        return b.data
    }
}
