import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

// Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
struct OrigamiExampleTests {
    private func examples() throws -> URL {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @Test func allExamplesKeepTheirConnectionsAfterReopening() async throws {
        let files = try FileManager.default.contentsOfDirectory(at: examples(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "origami" }
        try #require(files.count == 69)
        let registry = PatchRegistry.standard
        for file in files {
            // Let the Viewer's main-actor tasks finish between imports.
            await Task.yield()
            let name = file.lastPathComponent
            let result = try PrototypeImport.load(file)
            let losses = result.warnings.filter { $0.contains("connection") || $0.contains("no supported target") }
            #expect(losses.isEmpty, "\(name): \(losses)")
            let original = result.package.document
            let document = try PaperModel.Document.decode(from: original.encoded())
            let graph = document.graph
            #expect(graph.connections == original.graph.connections, "\(name)")
            let runtime = Runtime(document: document)
            runtime.advance(seconds: 0.1)
            let page = try #require(runtime.navigation.current, "\(name)")
            #expect(runtime.resolved.find(page)?.size == runtime.resolved.size, "\(name)")
            if name == "Loop_Option.origami" {
                let under = try #require(document.screen.pages.first)
                #expect(runtime.resolved.find(under.id)?.frame.minX == -40)
                #expect(runtime.resolved.children.last(where: \.isPage)?.id == page)
            }
            let previous = graph.connections.map { runtime.outputValues($0.from) }
            runtime.tick(dt: 1 / 60)
            for (index, cable) in graph.connections.enumerated() {
                #expect(registry.canConnect(from: cable.from, to: cable.to, in: graph), "\(name): \(cable)")
                let node = try #require(graph.node(cable.to.node))
                let target = try #require(registry.ports(for: node).input(cable.to.port))
                let received = runtime.inputValues(cable.to)
                #expect(!received.isEmpty && received.allSatisfy(\.isFinite), "\(name): \(cable)")
                // Feedback cables deliver the preceding frame rather than the current output.
                func matches(_ values: [Value]) -> Bool {
                    values.elementsEqual(received) { $0.coerced(to: target.type) == $1 }
                }
                #expect(matches(runtime.outputValues(cable.from)) || matches(previous[index]), "\(name): \(cable)")
            }
        }
    }

    // An absent source route would never appear in a check of the saved cables alone.
    @Test func everySourceRouteReachesItsDestination() async throws {
        let files = try FileManager.default.contentsOfDirectory(at: examples(), includingPropertiesForKeys: nil)
        var count = 0
        for file in files where file.pathExtension == "origami" {
            await Task.yield()
            let archive = try OrigamiArchive(data: Data(contentsOf: file)).read()
            let data = try #require(archive.first { $0.key.hasSuffix(".diamond/graph") }?.value)
            var source = OrigamiGraph(data: data, assets: [:])
            let document = try PaperModel.Document.decode(from: source.load().encoded())
            try Self.checkRoutes(source, in: document.graph, name: file.lastPathComponent)
            count += source.connections.count
        }
        // Includes the internal cables of every instantiated layer component.
        #expect(count == 3_264)
    }

    /// The Sublayer Placeholder of an imported Screen, which holds its Background, its
    /// layout and the layers nested in it.
    private func content(_ screen: ResolvedLayer?) throws -> ResolvedLayer {
        try #require(screen?.children.first { $0.isScreenContent })
    }

    private func content(_ screen: Layer?) throws -> Layer {
        try #require(screen?.children.first { $0.screenContent == true })
    }

    static func checkRoutes(_ source: OrigamiGraph, in graph: Graph, name: String) throws {
        let inputs = Dictionary(uniqueKeysWithValues: graph.connections.map { ($0.to, $0.from) })
        let nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0.kind) })
        func port(_ patch: UInt64, _ id: UInt64) -> PortRef? {
            guard let node = source.nodes[patch], let key = source.ports[patch]?[id] else { return nil }
            return PortRef(node: node.id, port: key)
        }
        func reaches(_ origin: PortRef, _ destination: PortRef, depth: Int = 0) -> Bool {
            guard depth < 5, let output = inputs[destination] else { return false }
            if output == origin { return true }
            func through(_ key: String) -> Bool {
                reaches(origin, PortRef(node: output.node, port: key), depth: depth + 1)
            }
            switch nodes[output.node] {
            case "origamiPulse", "origamiCornerRadii", "origamiVectorValue": return through("value")
            case "origamiSpacingLayout": return through(output.port == "crossAlignment" ? "alignment" : "value")
            case "origamiColorToRGB": return output.port == "red" && through("color")
            case "textLength": return output.port == "length" && through("text")
            case "or": return through("a") && through("b")
            case "origamiNumberToText": return output.port == "text" && through("number")
            case "origamiFontFace":
                let family = destination.port == LayerProperty.fontFamily.rawValue && output.port == "family"
                let name = destination.port == "font" && output.port == "name"
                return (family || name) && through("font")
            case "origamiReadJSON": return output.port == "value" && through("json")
            case "origamiTextCast": return through("text")
            case "makeColor": return ["red", "green", "blue", "alpha"].allSatisfy(through)
            case "origamiVectorToColor": return through("vector")
            case "origamiColorToVector": return through("color")
            case "split3D", "origamiGetVec4": return through("vector")
            case "splitPoint": return through("point")
            case "makePoint": return through("x") && through("y")
            case "vector3D": return through("z") || (through("x") && through("y"))
            default: return false
            }
        }

        var destinations = Set<PortRef>()
        for (from, output, to, input) in source.connections {
            let gradient = source.gradientCable(from, output, to, input)
            var start = try #require(gradient?.output ?? source.routedOutputs[from]?[output] ?? port(from, output), "\(name): \(output)")
            // Drawing publishes one path, read as either commands or a JSON object.
            if nodes[start.node] == "origamiDrawing",
               source.patches[to]?.inputs.first(where: { $0.id == input })?.type == 13 {
                start = PortRef(node: start.node, port: "structure")
            }
            let end = try #require(gradient?.target ?? source.routedInputs[to]?[input] ?? port(to, input), "\(name): \(input)")
            #expect(destinations.insert(end).inserted && reaches(start, end), "\(name): \(output) → \(input)")
        }
    }

    private func open(_ name: String) throws -> Runtime {
        let file = try examples().appendingPathComponent(name + ".origami")
        let document = try OrigamiImport.load(Data(contentsOf: file)).package.document
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        return runtime
    }

    @Test(arguments: [
        ("Component_Shimmer", 375.0, 667.0), ("Loop_Expand", 375.0, 667.0), ("Loop_Sum", 375.0, 667.0),
        ("Navigation_Pull to Refresh", 375.0, 667.0), ("Interaction_Hover", 1440.0, 900.0),
    ])
    func viewportUsesDeviceOrientationNotEditorRotation(_ name: String, width: Double, height: Double) throws {
        let runtime = try open(name)
        #expect(runtime.resolved.size == Size2(width: width, height: height))
    }

    @Test func sliderMeasuresItsTrackBeforeResettingAndDragsOverTheUsableWidth() throws {
        let imported = try open("Component_Video")
        let runtime = Runtime(document: try PaperModel.Document.decode(from: imported.document.encoded()))
        let slider = try #require(runtime.document.graph.nodes.first { $0.kind == "origamiSlider" })
        let progress = PortRef(node: slider.id, port: "progress")
        let tick = 1.0 / 60
        runtime.tick(dt: tick)
        #expect(runtime.outputValue(progress) == .number(0))
        func part(_ name: String, in layer: ResolvedLayer) -> ResolvedLayer? {
            if layer.name == name { return layer }
            for child in layer.children {
                if let match = part(name, in: child) { return match }
            }
            return nil
        }
        #expect(part("Thumb Touch Target", in: runtime.resolved)?.origin.x == 126)
        runtime.tick(dt: tick)
        #expect(runtime.outputValue(progress) == .number(0.5))
        let rail = try #require(part("Slider Track", in: runtime.resolved))
        #expect(rail.origin.x == 16)
        #expect(rail.size == Size2(width: 268, height: 44))
        #expect(part("Fill", in: rail)?.size == Size2(width: 134, height: 4))
        let target = try #require(part("Thumb Touch Target", in: rail))
        #expect(target.origin.x == 112)
        let center = try #require(ViewerSnapshot.center(of: target.id, in: runtime.resolved))
        runtime.send(.touchDown(center))
        runtime.tick(dt: tick)
        runtime.send(.touchMoved(Point2(x: center.x + 60, y: center.y)))
        runtime.tick(dt: tick)
        #expect(runtime.outputValue(progress) == .number(0.75))
        #expect(part("Fill", in: runtime.resolved)?.size.width == 201)
    }

    @Test func loopSwitchSelectsInitiallyTrueRowsAfterReopening() throws {
        let file = try examples().appendingPathComponent("Loop_Switch.origami")
        let document = try OrigamiImport.load(Data(contentsOf: file)).package.document
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        let tick = try #require(document.graph.nodes.first { $0.kind == "value" && $0.name == "Tick" })
        let selected = PortRef(node: tick.id, port: "value")
        for _ in 0..<2 {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValues(selected) == [false, true, false, true, false, false].map(Value.bool))
        }
    }

    @Test func radiusBindingsKeepTheirFourComponentsAfterReopening() throws {
        let runtime = try open("Layer_Full")
        let document = try PaperModel.Document.decode(from: runtime.document.encoded())
        let reopened = Runtime(document: document)
        reopened.tick(dt: 1 / 60)
        let bindings = document.graph.nodes.filter { $0.kind == "value" && $0.name == "Radius" }
        try #require(!bindings.isEmpty)
        for binding in bindings {
            #expect(reopened.outputValue(.init(node: binding.id, port: "value")) == .array(Array(repeating: .number(20), count: 4)))
        }
    }

    @Test func backgroundUsesTheDeviceGamutWithoutConvertingInsets() throws {
        let runtime = try open("Animation_Delay")
        let page = try content(runtime.document.screen.pages.first)
        let fill = page.value(.fill).colorValue
        #expect(fill.red < 0.15)
        #expect(fill.green > 0.8)
        #expect(fill.blue > 0.7)
        #expect(page.value(.paddingTop) == .number(50))
        #expect(page.value(.paddingLeft) == .number(30))
    }

    @Test(arguments: ["Layers_Layout", "Loop_Transform", "Animation_Time"])
    func screenInteractionsReachTheFrontPage(_ name: String) throws {
        let runtime = try open(name)
        let node = try #require(runtime.document.graph.nodes.first { $0.kind == "interaction" })
        #expect(node.layerID == runtime.document.screen.id)
        let point = Point2(x: 120, y: 180)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: node.id, port: "down")) == .bool(true))
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: node.id, port: "tap")) == .pulse(true))
    }

    @Test func layersLayoutKeepsSizeModesThroughDirectionChanges() throws {
        let runtime = try open("Layers_Layout")
        func layout() throws -> ResolvedLayer {
            let page = try content(runtime.resolved.children.first)
            return try #require(page.children.first { $0.name == "Layout" })
        }
        func cards() throws -> [ResolvedLayer] {
            try layout().children.filter { $0.name == "Card" }
        }
        func tap() {
            let point = Point2(x: 120, y: 180)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1.0 / 60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 0.1)
        }

        #expect(try layout().origin == Point2(x: 30, y: 50))
        let rows = try cards()
        #expect(rows.count == 4)
        #expect(rows.allSatisfy { $0.value(.widthMode) == .text("Grow") && $0.value(.heightMode) == .text("Grow") })
        #expect(rows.allSatisfy { $0.size == Size2(width: 315, height: 126.75) })
        #expect(Set(rows.map(\.origin)) == Set([
            Point2(x: 0, y: 0), Point2(x: 0, y: 146.75),
            Point2(x: 0, y: 293.5), Point2(x: 0, y: 440.25),
        ]))

        tap()
        #expect(try layout().origin == Point2(x: 30, y: 50))
        let columns = try cards()
        #expect(columns.count == 2)
        #expect(columns.allSatisfy { $0.value(.widthMode) == .text("Grow") && $0.value(.heightMode) == .text("Grow") })
        #expect(columns.allSatisfy { $0.size == Size2(width: 147.5, height: 567) })
        #expect(Set(columns.map(\.origin)) == Set([Point2(x: 0, y: 0), Point2(x: 167.5, y: 0)]))

        tap()
        #expect(try layout().origin == Point2(x: 30, y: 50))
        let grid = try cards()
        #expect(grid.count == 4)
        #expect(grid.allSatisfy { $0.value(.widthMode) == .text("Fixed") && $0.value(.heightMode) == .text("Fixed") })
        #expect(grid.allSatisfy { $0.size == Size2(width: 147.5, height: 273.5) })
        #expect(Set(grid.map(\.origin)) == Set([
            Point2(x: 0, y: 0), Point2(x: 167.5, y: 0),
            Point2(x: 0, y: 293.5), Point2(x: 167.5, y: 293.5),
        ]))

        tap()
        let rowsAgain = try cards()
        #expect(rowsAgain.count == 4)
        #expect(rowsAgain.allSatisfy { $0.size == Size2(width: 315, height: 126.75) })
    }

    @Test func scalarDivisionOfLayerSizeMakesASquare() throws {
        let runtime = try open("Logic_Sample")
        let divide = try #require(runtime.document.graph.nodes.first { $0.kind == "divide" })
        let result = PortRef(node: divide.id, port: "result")
        #expect(runtime.outputValue(result) == .number(187.5))
        let binding = try #require(runtime.document.graph.connections.first { $0.from == result })
        #expect(runtime.inputValues(binding.to) == [.size(Size2(width: 187.5, height: 187.5))])
    }

    @Test func layerInfoReportsThePreviousLayoutOnTheRealExample() throws {
        let file = try examples().appendingPathComponent("Interaction_Drag.origami")
        let document = try OrigamiImport.load(Data(contentsOf: file)).package.document
        let info = try #require(document.graph.nodes.first { $0.kind == "origamiLayerInfo" })
        let runtime = Runtime(document: document)
        func output(_ port: String) -> Value? {
            runtime.outputValue(.init(node: info.id, port: port))
        }
        // Layers are always a frame behind: the first frame reports the defaults.
        #expect(runtime.tick(dt: 1 / 60))
        #expect(output("enabled") == .bool(false))
        #expect(output("position") == .point(.zero))
        #expect(output("size") == .size(.zero))
        #expect(output("anchor") == .point(.zero))
        runtime.tick(dt: 1 / 60)
        #expect(output("enabled") == .bool(true))
        #expect(output("position") == .point(Point2(x: 30, y: 30)))
        #expect(output("size") == .size(Size2(width: 315, height: 607)))
        #expect(output("anchor") == .point(.zero))
    }

    @Test func fileImportDistinguishesPreviewProfilesAndRespectsOverrides() throws {
        for (name, expected) in [("Interaction_Drag", OrigamiImport.SourceProfile.sRGB),
                                 ("Interaction_Scroll", .sRGB), ("Navigation_Swipeable", .sRGB),
                                 ("Navigation_Vertical Page", .displayP3), ("Navigation_Collapse", .displayP3),
                                 ("Layer_Padding", .displayP3)] {
            let url = try examples().appendingPathComponent(name + ".origami")
            func background(_ profile: OrigamiImport.SourceProfile?) throws -> Value {
                let document = try PrototypeImport.load(url, sourceProfile: profile).package.document
                let page = try content(document.screen.pages.first)
                return page.value(.fill)
            }
            let automatic = try background(nil)
            #expect(try automatic == background(expected), "\(name)")
            #expect(try automatic != background(expected == .sRGB ? .displayP3 : .sRGB), "\(name)")
        }
    }

    @Test func accordionKeepsAuthoredPaddingAndSwitchesAllThreeCells() throws {
        let runtime = try open("Layer_Padding")
        let list = try #require(runtime.document.screen.flattened.first { $0.name == "Accordion List" })
        func cells() throws -> [ResolvedLayer] {
            try #require(runtime.resolved.find(list.id)).children.sorted { $0.origin.y < $1.origin.y }
        }
        let initial = try cells()
        try #require(initial.count == 3)
        let expanded = initial[0].size.height
        let collapsed = initial[1].size.height
        // The saved component has six 28 pt rows. Its 256 pt margin change hides only part of the group.
        let group = try #require(initial[0].children.first { $0.name == "Group" })
        #expect(group.children.map(\.size.height) == Array(repeating: 28, count: 6))
        #expect(abs(expanded - collapsed - 256) < 0.01)
        for (index, y) in [(1, 415.0), (2, 585.0), (0, 80.0)] {
            let point = Point2(x: 180, y: y)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 0.25)
            for (row, cell) in try cells().enumerated() {
                #expect(abs(cell.size.height - (index == row ? expanded : collapsed)) < 0.01)
            }
        }
    }

    @Test func aTapInsideScrollableContentStillExpandsTheCard() throws {
        let runtime = try open("Layer_Full")
        let point = Point2(x: 188, y: 125)
        let switches = runtime.document.graph.nodes.filter { $0.kind == "origamiSwitch" }
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(point))
        runtime.advance(seconds: 0.3)
        #expect(switches.count { runtime.outputValue(.init(node: $0.id, port: "on")) == .bool(true) } == 1)
    }

    @Test func textFieldAcceptsTypingAndTheButtonDismissesIt() throws {
        let runtime = try open("Component_Text Input")
        func tap(_ point: Point2) {
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 0.1)
        }
        let field = try #require(runtime.document.graph.nodes.first { $0.kind == "textInput" })
        let input = try #require(field.layerID)
        tap(try #require(ViewerSnapshot.center(of: input, in: runtime.resolved)))
        #expect(runtime.isEditingText)
        runtime.send(.text("Hello"))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: field.id, port: "text")) == .text("Hello"))
        let button = try #require(runtime.document.graph.nodes.first { $0.kind == "interaction" }?.layerID)
        tap(try #require(ViewerSnapshot.center(of: button, in: runtime.resolved)))
        #expect(!runtime.isEditingText)
    }

    /// The component's Layer Info reads the Text Container as 0 on the first frame, so the
    /// empty field's text overflows there: the reference draws its Display Text "..." on
    /// frame 0 only.
    @Test func textFieldMeasuresAgainstAnUnlaidTextContainerOnTheFirstFrame() throws {
        let file = try examples().appendingPathComponent("Component_Text Input.origami")
        let runtime = Runtime(document: try OrigamiImport.load(Data(contentsOf: file)).package.document)
        let input = try #require(runtime.document.graph.nodes.first { $0.kind == "textInput" }?.layerID)
        #expect(runtime.tick(dt: 1 / 60))
        let first = try #require(runtime.resolved.find(input))
        #expect(first.origamiFieldCursor != nil && first.value(.text).textValue.isEmpty)
        #expect(first.fieldInfoWidth == 0 && first.fieldContainerWidth == 257)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(input)?.fieldInfoWidth == 257)
    }

    @Test func hoveringRowsRequestsTheirCursors() throws {
        let imported = try open("Interaction_Hover")
        let runtime = Runtime(document: try PaperModel.Document.decode(from: imported.document.encoded()))
        runtime.advance(seconds: 0.1)
        let hovers = runtime.document.graph.nodes.filter { $0.kind == "origamiHover" }
        try #require(hovers.count == 3)
        #expect(runtime.usesHover)
        for (row, cursor) in [2, 10, 18].enumerated() {
            let y = Double(160 + row * 290)
            runtime.send(.hover(.init(x: 300, y: y)))
            runtime.advance(seconds: 0.1)
            #expect(runtime.takeEffects().contains {
                if case let .mouseCursor(index, _, _) = $0 { return index == cursor }
                return false
            })
            runtime.send(.hover(.init(x: 720, y: y)))
            runtime.tick(dt: 1 / 60)
            let active = hovers.filter { runtime.outputValue(.init(node: $0.id, port: "hovering")) == .bool(true) }
            #expect(active.count == 1)
            for hover in hovers {
                let expected = hover.id == active.first?.id ? Point2(x: 0, y: y - 450) : .zero
                #expect(runtime.outputValue(.init(node: hover.id, port: "position")) == .point(expected))
            }
            if row == 1 {
                // Leaving the middle row and entering the bottom one together pulses
                // both reset and select. The first input (reset) wins in Origami.
                runtime.send(.hover(.init(x: 720, y: 740)))
                runtime.tick(dt: 1 / 60)
                #expect(runtime.takeEffects().contains {
                    if case .mouseCursor(2, _, _) = $0 { return true }
                    return false
                })
            }
            runtime.send(.hover(nil))
            runtime.tick(dt: 1 / 60)
            _ = runtime.takeEffects()
        }
    }

    @Test func dialTracksMotionBeforeRelease() throws {
        let runtime = try open("Layer_Dial")
        let node = try #require(runtime.document.graph.nodes.first { $0.kind == "interaction" })
        let hand = try #require(node.layerID)
        let point = try #require(ViewerSnapshot.center(of: hand, in: runtime.resolved))
        let group = try #require(runtime.document.graph.connections.first { $0.to.port == "rotation" })
        let before = runtime.inputValue(group.to)
        runtime.send(.touchDown(point))
        runtime.advance(seconds: 0.05)
        runtime.send(.touchMoved(.init(x: point.x + 60, y: point.y - 65)))
        runtime.advance(seconds: 0.05)
        #expect(runtime.inputValue(group.to) != before)
    }

    @Test func replacementRemovesBeforeInsertingOnTheSameTap() throws {
        let runtime = try open("Loop_Replace")
        let insert = try #require(runtime.document.graph.nodes.first { $0.kind == "origamiLoopInsert" })
        let remove = try #require(runtime.document.graph.nodes.first { $0.kind == "origamiLoopRemove" })
        let tap = Point2(x: 102.5, y: 163.5)
        runtime.send(.touchDown(tap))
        runtime.tick(dt: 1 / 60)
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(tap))
        runtime.tick(dt: 1 / 60)
        let replacement = [7, 1, 2, 3, 4, 5].map(Value.number)
        #expect(runtime.outputValues(.init(node: remove.id, port: "loop")) == [1, 2, 3, 4, 5].map(Value.number))
        #expect(runtime.outputValues(.init(node: insert.id, port: "loop")) == replacement)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: remove.id, port: "loop")) == replacement)
    }

    @Test func loopSelectionTurnsOnTheTappedRowWhileClearingTheOthers() throws {
        let runtime = try open("Loop_Choose")
        let choice = try #require(runtime.document.graph.nodes.first { $0.kind == "origamiSwitch" })
        let initial = runtime.outputValues(.init(node: choice.id, port: "on"))
        try #require(initial.count == 5)
        #expect(initial == [true, false, false, false, false].map(Value.bool))
        var rows: [(layer: ResolvedLayer, center: Point2)] = []
        func collect(_ layer: ResolvedLayer, _ parent: CGAffineTransform) {
            let transform = layer.kind == .screen ? parent : layer.transformToParent.concatenating(parent)
            if layer.name == "List Cell" {
                let center = CGPoint(x: layer.size.width / 2, y: layer.size.height / 2).applying(transform)
                rows.append((layer, Point2(x: center.x, y: center.y)))
            }
            for child in layer.children { collect(child, transform) }
        }
        collect(runtime.resolved, .identity)
        rows.sort { $0.center.y < $1.center.y }
        try #require(rows.count == 5)
        #expect(rows.map { $0.layer.instance } == Array(0..<5))
        #expect(rows.map { $0.layer.size.height } == Array(repeating: 70, count: 5))
        let third = rows[2]
        #expect(third.layer.instance == 2)
        let point = third.center
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(point))
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValues(.init(node: choice.id, port: "on")) == [false, false, true, false, false].map(Value.bool))
    }

    @Test func componentInstancesKeepTheirAuthoredSizeOverrides() throws {
        func document(_ name: String) throws -> PaperModel.Document {
            let file = try examples().appendingPathComponent(name + ".origami")
            return try OrigamiImport.load(Data(contentsOf: file)).package.document
        }
        func resolved(_ root: ResolvedLayer) -> [ResolvedLayer] {
            [root] + root.children.flatMap(resolved)
        }
        func sizePatches(_ document: PaperModel.Document, for layer: Layer) -> [Value] {
            let inputs = document.graph.nodes.filter { $0.kind == "component.input" && $0.name == "Size" && $0.layerID == layer.id }
            let ids = Set(inputs.map(\.id))
            let targets = Set(document.graph.connections.filter { ids.contains($0.from.node) && $0.from.port == "value" }.map(\.to.node))
            return document.graph.nodes.filter { targets.contains($0.id) }.compactMap { $0.inputs["value"] }
        }
        func globalOrigins(_ layers: [ResolvedLayer], in root: ResolvedLayer) -> [Point2] {
            var offsets: [LayerID: Point2] = [:]
            func walk(_ layer: ResolvedLayer, from parent: Point2) {
                let point = Point2(x: parent.x + layer.origin.x, y: parent.y + layer.origin.y)
                offsets[layer.id] = point
                for child in layer.children { walk(child, from: point) }
            }
            walk(root, from: .zero)
            return layers.compactMap { offsets[$0.id] }
        }

        // Loop_Index: the card component's body is authored at 300×300; every instance asks
        // for 150×150, so both the stored value patches and the wrapped cards are 150 square.
        let loop = try document("Loop_Index")
        let layout = try #require(loop.screen.flattened.first { $0.name == "Layout" })
        let cardLayer = try #require(layout.children.first { $0.name == "Card" })
        #expect(cardLayer.value(.size) == .size(Size2(width: 150, height: 150)))
        #expect(sizePatches(loop, for: cardLayer) == [.size(Size2(width: 150, height: 150))])
        let loopRuntime = Runtime(document: loop)
        // The first pulse selects the scalar option; the next selects the six-card loop.
        loopRuntime.advance(seconds: 0.1)
        loopRuntime.advance(seconds: 1.1)
        let cards = resolved(loopRuntime.resolved).filter { $0.name == "Card" }
        #expect(cards.count == 6)
        #expect(cards.allSatisfy { $0.size == Size2(width: 150, height: 150) })
        #expect(Set(cards.map(\.origin)) == Set([
            Point2(x: 27.5, y: 78.5), Point2(x: 197.5, y: 78.5),
            Point2(x: 27.5, y: 248.5), Point2(x: 197.5, y: 248.5),
            Point2(x: 27.5, y: 418.5), Point2(x: 197.5, y: 418.5),
        ]))

        // Logic_Condition: the four option components are 100×100, not the body's 300×300.
        let condition = try document("Logic_Condition")
        let options = try #require(condition.screen.flattened.first { $0.name == "Controls" })
        #expect(options.children.map(\.name).sorted() == ["Circle", "Heart", "Square", "Triangle"])
        #expect(options.children.allSatisfy { $0.value(.size) == .size(Size2(width: 100, height: 100)) })
        for option in options.children {
            #expect(sizePatches(condition, for: option) == [.size(Size2(width: 100, height: 100))])
        }
        let conditionRuntime = Runtime(document: condition)
        conditionRuntime.tick(dt: 1 / 60)
        let placedOptions = try #require(conditionRuntime.resolved.find(options.id)).children
        #expect(placedOptions.allSatisfy { $0.size == Size2(width: 100, height: 100) })
        #expect(Set(globalOrigins(placedOptions, in: conditionRuntime.resolved)) == Set([
            Point2(x: 77.5, y: 388.75), Point2(x: 197.5, y: 388.75),
            Point2(x: 77.5, y: 508.75), Point2(x: 197.5, y: 508.75),
        ]))

        // Navigation_Grid: the four direction controls are 100×100 too, and wrap under the grid.
        let navigation = try document("Navigation_Grid")
        let controls = try #require(navigation.screen.flattened.first { $0.name == "Controls" })
        #expect(controls.children.map(\.name).sorted() == ["Down", "Left", "Right", "Up"])
        #expect(controls.children.allSatisfy { $0.value(.size) == .size(Size2(width: 100, height: 100)) })
        for control in controls.children {
            #expect(sizePatches(navigation, for: control) == [.size(Size2(width: 100, height: 100))])
        }
        let navigationRuntime = Runtime(document: navigation)
        navigationRuntime.tick(dt: 1 / 60)
        let grid = try #require(navigation.screen.flattened.first { $0.name == "Grid" })
        let placedGrid = try #require(navigationRuntime.resolved.find(grid.id)).children
        #expect(placedGrid.allSatisfy { $0.size == Size2(width: 140, height: 140) })
        #expect(Set(globalOrigins(placedGrid, in: navigationRuntime.resolved)) == Set([
            Point2(x: 37.5, y: 20), Point2(x: 197.5, y: 20),
            Point2(x: 37.5, y: 180), Point2(x: 197.5, y: 180),
        ]))
        let placedControls = try #require(navigationRuntime.resolved.find(controls.id)).children
        #expect(placedControls.allSatisfy { $0.size == Size2(width: 100, height: 100) })
        #expect(Set(globalOrigins(placedControls, in: navigationRuntime.resolved)) == Set([
            Point2(x: 77.5, y: 387.75), Point2(x: 197.5, y: 387.75),
            Point2(x: 77.5, y: 507.75), Point2(x: 197.5, y: 507.75),
        ]))
    }

    @Test func aLoopOnAnIconRepeatsItsWholeCard() throws {
        let runtime = try open("Loop_Index")
        // The first pulse selects the scalar option; the next selects the six-card loop.
        runtime.advance(seconds: 1.1)
        let page = try content(runtime.resolved.children.first)
        let layout = try #require(page.children.first)
        let cards = layout.children.filter { $0.name == "Card" }
        #expect(cards.map(\.instance) == Array(0..<6))
        #expect(Set(cards.map { $0.origin }).count == 6)
    }

    @Test func iconAlternativesFillTheirPaddedContentBoxWithoutTakingDisabledSlots() throws {
        func resolved(_ root: ResolvedLayer) -> [ResolvedLayer] {
            [root] + root.children.flatMap(resolved)
        }
        func contentSize(_ layer: ResolvedLayer) -> Size2 {
            Size2(
                width: layer.size.width - layer.value(.paddingLeft).numberValue - layer.value(.paddingRight).numberValue,
                height: layer.size.height - layer.value(.paddingTop).numberValue - layer.value(.paddingBottom).numberValue
            )
        }
        func contentOrigin(_ layer: ResolvedLayer) -> Point2 {
            Point2(x: layer.value(.paddingLeft).numberValue, y: layer.value(.paddingTop).numberValue)
        }
        func firstImage(in layer: ResolvedLayer) -> ResolvedLayer? {
            if layer.kind == .image { return layer }
            for child in layer.children {
                if let found = firstImage(in: child) { return found }
            }
            return nil
        }

        // Loop_Index: each 150×150 Card has 33 of padding, so its visible alternative
        // fills the 84×84 content box instead of keeping the component's authored
        // 100/115/300 sizes. Disabled alternatives leave no gap in the stack.
        let loop = try open("Loop_Index")
        loop.advance(seconds: 1.0)
        let loopLayout = try #require(resolved(loop.resolved).first { $0.name == "Layout" })
        let cards = loopLayout.children.filter { $0.name == "Card" }
        #expect(cards.count == 6)
        let cardLayer = try #require(loop.document.screen.flattened.first { $0.name == "Card" })
        #expect(cardLayer.children.map(\.name) == [
            "Wrong", "Correct", "Moon", "Octagon", "Heart", "Triangle", "Rectangle", "Oval",
        ])
        var visibleIcons = Set<String>()
        for card in cards {
            #expect(card.children.count == 1)
            let icon = try #require(card.children.first)
            visibleIcons.insert(icon.name)
            let content = contentSize(card)
            if icon.value(.widthMode) == .text("Grow") && icon.value(.heightMode) == .text("Grow") {
                #expect(icon.size == content, "\(icon.name)")
                #expect(icon.origin == contentOrigin(card), "\(icon.name)")
            } else {
                let expected = Point2(
                    x: contentOrigin(card).x + (content.width - icon.size.width) / 2,
                    y: contentOrigin(card).y + (content.height - icon.size.height) / 2
                )
                #expect(icon.origin == expected, "\(icon.name)")
            }
            if let image = firstImage(in: icon) {
                #expect(image.value(.contentMode) == .text("Fit"), "\(icon.name)")
            }
        }
        #expect(visibleIcons == ["Oval", "Rectangle", "Triangle", "Heart", "Octagon", "Moon"])

        // Logic_Condition: the four 100×100 controls have 30 of padding, so their
        // icons fill a 40×40 box; the two Symbol containers pad their icon to the
        // available height and keep the image's fit content mode.
        let condition = try open("Logic_Condition")
        let options = try #require(resolved(condition.resolved).first { $0.name == "Controls" }).children
        #expect(options.map(\.name).sorted() == ["Circle", "Heart", "Square", "Triangle"])
        let expectedIcons = ["Circle": "Oval", "Heart": "Heart", "Square": "Rectangle", "Triangle": "Triangle"]
        for option in options {
            #expect(option.children.count == 1)
            let icon = try #require(option.children.first)
            #expect(icon.name == expectedIcons[option.name], "\(option.name)")
            #expect(icon.size == contentSize(option), "\(option.name)")
            #expect(icon.origin == contentOrigin(option), "\(option.name)")
        }
        let symbols = resolved(condition.resolved).filter { $0.name == "Symbol" }
        #expect(symbols.count == 2)
        for symbol in symbols {
            #expect(symbol.children.count == 1)
            let icon = try #require(symbol.children.first)
            #expect(icon.size == contentSize(symbol), "\(icon.name)")
            #expect(icon.origin == contentOrigin(symbol), "\(icon.name)")
            let image = try #require(firstImage(in: icon))
            #expect(image.value(.contentMode) == .text("Fit"), "\(icon.name)")
        }

        // A Fill Style 0 image keeps Fill (aspect fill), as photos do.
        let hover = try open("Interaction_Hover")
        let hoverImage = try #require(resolved(hover.resolved).compactMap(firstImage).first)
        #expect(hoverImage.value(.contentMode) == .text("Fill"))
    }

    @Test func nestedSwitchesAreIndependentAndResetTogether() throws {
        let result = try PrototypeImport.load(examples().appendingPathComponent("Layer_List.origami"))
        // The archive references this view only in the Interaction’s Layer input.
        #expect(result.warnings.contains { $0.contains("16719467607901405261") })
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        let nodes = document.graph.nodes
        let switches = nodes.filter { $0.kind == "origamiSwitch" }
        func countOn() -> Int {
            switches.count { runtime.outputValue(.init(node: $0.id, port: "on")) == .bool(true) }
        }
        let targets = nodes.filter { $0.kind == PatchKind.interaction }
        let reset = try #require(targets.first { $0.layerID == nil })
        let rows = targets.compactMap(\.layerID)
        try #require(targets.count == 7 && rows.count == 6)
        #expect(!document.screen.flattened.contains { $0.name == "Reset" })
        let tap = PortRef(node: reset.id, port: "tap")
        #expect(document.graph.connections.count { $0.from == tap } == 6)
        #expect(countOn() == 0)
        for (index, row) in rows.enumerated() {
            let point = try #require(ViewerSnapshot.center(of: row, in: runtime.resolved))
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 0.1)
            #expect(countOn() == index + 1)
        }

        let bottom = Point2(x: 187.5, y: 641)
        runtime.send(.touchDown(bottom))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: reset.id, port: "down")) == .bool(false))
        #expect(runtime.outputValue(.init(node: reset.id, port: "force")) == .number(0))
        #expect(runtime.outputValue(.init(node: reset.id, port: "position")) == .point(.zero))
        runtime.send(.touchUp(bottom))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(tap) == .pulse(false))
        runtime.advance(seconds: 0.1)
        #expect(countOn() == 6)

        // Bind the same patch to the real artboard, without rewiring its fan-out.
        let page = try #require(document.screen.pages.first)
        document.graph.update(reset.id) { $0.layerID = page.id }
        runtime.update(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.advance(seconds: 0.1)
        #expect(countOn() == 6)
        runtime.send(.touchDown(bottom))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(bottom))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(tap) == .pulse(true))
        runtime.advance(seconds: 0.1)
        #expect(countOn() == 0)
    }

    /// Every nested patch the import keeps has its own Origami path, rooted at a root patch:
    /// copies of one component differ by their instance, an expanded copy's outputs map back
    /// to the definition's ports, and tracing them changes nothing the import produces.
    @Test func nestedPathsIdentifyEachCopyWithoutChangingTheImport() async throws {
        let files = try FileManager.default.contentsOfDirectory(at: examples(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "origami" }
        for file in files {
            await Task.yield()
            let name = file.lastPathComponent
            var traced: OrigamiGraph?
            let observed = try PrototypeImport.load(file) { traced = $0 }
            let plain = try PrototypeImport.load(file)
            #expect(observed.warnings == plain.warnings, "\(name)")
            #expect(observed.package.document.graph.connections.count == plain.package.document.graph.connections.count, "\(name)")
            #expect(observed.package.document.graph.nodes.count == plain.package.document.graph.nodes.count, "\(name)")
            let graph = try #require(traced, "\(name)")
            let trace = try #require(graph.trace, "\(name)")
            var seen = Set<[UInt64]>()
            for (id, path) in trace.paths {
                #expect(path.count > 1 && graph.rootPatches[path[0]] != nil && graph.rootPatches[id] == nil, "\(name): \(path)")
                #expect(seen.insert(path).inserted, "\(name): \(path)")
                guard trace.enclosing[id] != nil else { continue }
                for port in graph.patches[id]?.outputs ?? [] {
                    #expect(trace.ports[port.id] != nil, "\(name): \(path) output \(port.id)")
                }
            }
        }
    }

    /// Loop_Rating: the local Card component's Radius input is 55, 55, 55 and 20. Every
    /// copy of the card keeps its tighter bottom-right corner after saving and reopening,
    /// instead of drawing the largest radius, a circle, at all four.
    @Test func ratingCardsKeepEachCornerRadiusAfterReopening() throws {
        let file = try examples().appendingPathComponent("Loop_Rating.origami")
        let result = try OrigamiImport.load(Data(contentsOf: file))
        #expect(!result.warnings.contains { $0.contains("corner radii") })
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        func resolved(_ root: ResolvedLayer) -> [ResolvedLayer] {
            [root] + root.children.flatMap(resolved)
        }
        let cards = resolved(runtime.resolved).filter { $0.name == "Card" }
        #expect(Set(cards.map(\.instance)) == [0, 1, 2, 3])
        for card in cards {
            #expect(card.size == Size2(width: 110, height: 110))
            #expect(card.value(.cornerRadii) == .array([55, 55, 55, 20].map(Value.number)), "card \(card.instance)")
            #expect(card.value(.cornerMask) == .number(15), "card \(card.instance)")
        }
    }
}

/// Origami evaluates component bodies and patch groups as containers, so a parity observer
/// names their state by path. A synthetic file: two copies of a local Card component with a
/// Pop Animation inside, an ios.Screen whose embedded body holds an Interaction, a Pop
/// Animation and a third Card, an instance whose definition is missing, and a patch group.
@MainActor
@Suite struct OrigamiNestedPathTests {
    private struct Builder {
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
        mutating func place(_ child: Int, in list: Int, at index: Int) { link(list + 4 + index * 4, child) }

        /// PortF entries: identifier, name, TypeInfoF type and an optional number default.
        mutating func ports(_ entries: [(UInt64, String, UInt64, Double?)], in patch: Int, field: Int) {
            let list = vector(entries.count)
            link(slot(patch, field), list)
            for (index, (id, name, kind, value)) in entries.enumerated() {
                let port = table(5, value == nil ? [0, 2, 3] : [0, 2, 3, 4])
                place(port, in: list, at: index)
                number(slot(port, 0), id, 8)
                let label = string(name)
                link(slot(port, 2), label)
                let info = table(2, [0, 1])
                link(slot(port, 3), info)
                number(slot(info, 0), kind, 1)
                if let value {
                    let literal = table(2, [0, 1])
                    link(slot(port, 4), literal)
                    number(slot(literal, 1), value.bitPattern, 8)
                }
            }
        }

        /// A PatchF without subpatches; PatchKind 5 is a component instance, 4 a builtin.
        mutating func patch(
            _ id: UInt64, builtin: UInt64, prototype: String, name: String,
            inputs: [(UInt64, String, UInt64, Double?)] = [], outputs: [(UInt64, String, UInt64, Double?)] = [],
            instance: Bool = false
        ) -> Int {
            let patch = table(14, [0, 1, 2, 4, 5, 6, 11])
            number(slot(patch, 0), id, 8)
            number(slot(patch, 1), builtin, 2)
            number(slot(patch, 11), instance ? 5 : 4, 2)
            let label = string(prototype)
            link(slot(patch, 2), label)
            let title = string(name)
            link(slot(patch, 4), title)
            ports(inputs, in: patch, field: 5)
            ports(outputs, in: patch, field: 6)
            return patch
        }

        /// A PatchF with subpatches: a file's root, a component definition or a patch group.
        mutating func container(
            _ id: UInt64, prototype: String, kind: UInt64, layers: [UInt64], count: Int
        ) -> (patch: Int, subpatches: Int) {
            let patch = table(14, [0, 2, 3, 9, 11])
            number(slot(patch, 0), id, 8)
            number(slot(patch, 11), kind, 2)
            let label = string(prototype)
            link(slot(patch, 2), label)
            let top = table(3, [1])
            link(slot(patch, 3), top)
            let sublayers = vector(layers.count)
            link(slot(top, 1), sublayers)
            for (index, layer) in layers.enumerated() {
                let entry = table(3, [0])
                place(entry, in: sublayers, at: index)
                number(slot(entry, 0), layer, 8)
            }
            let subpatches = vector(count)
            link(slot(patch, 9), subpatches)
            return (patch, subpatches)
        }

        /// The Card definition's patches: its root layer and a Pop Animation on 0.5.
        mutating func card(_ list: Int, from index: Int) {
            let body = patch(1001, builtin: 7000, prototype: "builtin.layer.layer", name: "Card")
            place(body, in: list, at: index)
            let pop = patch(1002, builtin: 4004, prototype: "builtin.popAnimation", name: "Pop",
                            inputs: [(1003, "Number", 0, 0.5)], outputs: [(1004, "Progress", 0, nil)])
            place(pop, in: list, at: index + 1)
        }
    }

    private static func data() -> Data {
        var b = Builder()
        let file = b.table(15, [0, 1, 4, 11, 14])
        b.number(0, UInt64(file), 4)
        b.number(b.slot(file, 0), 130, 4)
        b.number(b.slot(file, 1), 132, 4)
        let root = b.container(0, prototype: "", kind: 1, layers: [10, 20, 30], count: 5)
        b.link(b.slot(file, 4), root.patch)
        for (index, id) in [UInt64(10), 20].enumerated() {
            let card = b.patch(id, builtin: 7000, prototype: "test.Card", name: "Card \(index + 1)", instance: true)
            b.place(card, in: root.subpatches, at: index)
        }
        let screen = b.patch(30, builtin: 7000, prototype: "ios.Screen", name: "Screen", instance: true)
        b.place(screen, in: root.subpatches, at: 2)
        let missing = b.patch(40, builtin: 0, prototype: "test.Missing", name: "Missing", instance: true)
        b.place(missing, in: root.subpatches, at: 3)
        let group = b.container(50, prototype: "", kind: 5, layers: [], count: 1)
        b.place(group.patch, in: root.subpatches, at: 4)
        let grouped = b.patch(51, builtin: 4004, prototype: "builtin.popAnimation", name: "Grouped",
                              inputs: [(52, "Number", 0, 0.25)], outputs: [(53, "Progress", 0, nil)])
        b.place(grouped, in: group.subpatches, at: 0)

        let components = b.table(1, [0])
        b.link(b.slot(file, 11), components)
        let entries = b.vector(1)
        b.link(b.slot(components, 0), entries)
        let entry = b.table(2, [0, 1])
        b.place(entry, in: entries, at: 0)
        let key = b.string("test.Card")
        b.link(b.slot(entry, 0), key)
        let values = b.table(3, [0])
        b.link(b.slot(entry, 1), values)
        let definition = b.container(1000, prototype: "test.Card", kind: 2, layers: [1001], count: 2)
        b.link(b.slot(values, 0), definition.patch)
        b.card(definition.subpatches, from: 0)

        let externals = b.vector(1)
        b.link(b.slot(file, 14), externals)
        let external = b.table(3, [0])
        b.place(external, in: externals, at: 0)
        let container = b.table(3, [0])
        b.link(b.slot(external, 0), container)
        let body = b.container(2000, prototype: "ios.Screen", kind: 2, layers: [2001], count: 4)
        b.link(b.slot(container, 0), body.patch)
        let layer = b.patch(2001, builtin: 7000, prototype: "builtin.layer.layer", name: "Content")
        b.place(layer, in: body.subpatches, at: 0)
        let touch = b.patch(2002, builtin: 7500, prototype: "builtin.interaction", name: "Edge",
                            outputs: [(2003, "Down", 5, nil)])
        b.place(touch, in: body.subpatches, at: 1)
        let push = b.patch(2004, builtin: 4004, prototype: "builtin.popAnimation", name: "Push",
                           outputs: [(2005, "Progress", 0, nil)])
        b.place(push, in: body.subpatches, at: 2)
        let nested = b.patch(2006, builtin: 7000, prototype: "test.Card", name: "Nested", instance: true)
        b.place(nested, in: body.subpatches, at: 3)
        return b.data
    }

    private func load() throws -> (document: PaperModel.Document, graph: OrigamiGraph, trace: OrigamiGraph.SourceTrace) {
        var traced: OrigamiGraph?
        let result = try OrigamiImport.load(Self.data(), sourceProfile: .displayP3, preview: nil) { traced = $0 }
        let graph = try #require(traced)
        let trace = try #require(graph.trace)
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        return (document, graph, trace)
    }

    @Test func repeatedInstancesKeepDistinctPathsAndBindTheirCopiesAfterReopening() throws {
        let (document, graph, trace) = try load()
        let copies = trace.paths.filter { graph.patches[$0.key]?.builtin == 4004 && $0.value.last == 1002 }
        #expect(Set(copies.values) == [[10, 1002], [20, 1002]])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        for (id, path) in copies {
            #expect(trace.enclosing[id] == [path[0]])
            let output = try #require(graph.patches[id]?.outputs.first)
            #expect(output.id != 1004)
            #expect(trace.ports[output.id] == 1004)
            let node = try #require(graph.nodes[id])
            let port = try #require(graph.ports[id]?[output.id])
            #expect(document.graph.node(node.id) != nil)
            #expect(runtime.outputValues(PortRef(node: node.id, port: port)) == [.number(0.5)])
        }
    }

    @Test func nativeAdapterBodiesAreListedFromTheirEmbeddedDefinition() throws {
        let (_, graph, trace) = try load()
        // The screen keeps its native adapter; its body is only listed, nested Card included.
        #expect(graph.componentChildren[30] == nil)
        #expect(graph.layers[30]?.isPage == true)
        let skipped = Dictionary(uniqueKeysWithValues: trace.skipped.map { ($0.path, $0) })
        #expect(skipped[[30, 2002]]?.builtin == 7500)
        #expect(skipped[[30, 2002]]?.outputs == [2003])
        #expect(skipped[[30, 2004]]?.outputs == [2005])
        #expect(skipped[[30, 2006, 1002]]?.outputs == [1004])
        #expect(!trace.skipped.contains { $0.path.first != 30 })
        // Nothing here names the missing definition's body.
        #expect(trace.opaque == [[40]])
    }

    @Test func groupMembersAreNestedUnderTheirGroupNotTheRoot() throws {
        let (_, graph, trace) = try load()
        #expect(trace.paths[51] == [50, 51])
        #expect(trace.enclosing[51] == nil)
        #expect(graph.rootPatches[50] != nil)
        #expect(graph.rootPatches[51] == nil)
    }

    @Test func importsWithoutAnObserverKeepNoTraceAndTheSameGraph() throws {
        var plain = OrigamiGraph(data: Self.data(), assets: [:])
        let document = try plain.load()
        #expect(plain.trace == nil)
        var traced = OrigamiGraph(data: Self.data(), assets: [:])
        let observed = try traced.load(retainSource: true)
        #expect(plain.warnings == traced.warnings)
        #expect(document.graph.nodes.map(\.kind).sorted() == observed.graph.nodes.map(\.kind).sorted())
        #expect(document.graph.connections.count == observed.graph.connections.count)
    }
}
