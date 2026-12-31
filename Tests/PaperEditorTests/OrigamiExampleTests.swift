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

    @Test func allExamplesKeepTheirConnectionsAfterReopening() throws {
        let files = try FileManager.default.contentsOfDirectory(at: examples(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "origami" }
        try #require(files.count == 69)
        let registry = PatchRegistry.standard
        for file in files {
            let name = file.lastPathComponent
            let result = try OrigamiImport.load(Data(contentsOf: file))
            let losses = result.warnings.filter { $0.contains("connection") || $0.contains("no supported target") }
            #expect(losses.isEmpty, "\(name): \(losses)")
            let original = result.package.document
            let document = try PaperModel.Document.decode(from: original.encoded())
            let graph = document.graph
            #expect(graph.connections == original.graph.connections, "\(name)")
            let runtime = Runtime(document: document)
            runtime.advance(seconds: 0.1)
            let page = try #require(document.screen.pages.first, "\(name)")
            #expect(runtime.resolved.find(page.id)?.size == runtime.resolved.size, "\(name)")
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
    @Test func everySourceRouteReachesItsDestination() throws {
        let files = try FileManager.default.contentsOfDirectory(at: examples(), includingPropertiesForKeys: nil)
        var count = 0
        for file in files where file.pathExtension == "origami" {
            let archive = try OrigamiArchive(data: Data(contentsOf: file)).read()
            let data = try #require(archive.first { $0.key.hasSuffix(".diamond/graph") }?.value)
            var source = OrigamiGraph(data: data, assets: [:])
            let document = try PaperModel.Document.decode(from: source.load().encoded())
            try checkRoutes(source, in: document.graph, name: file.lastPathComponent)
            count += source.connections.count
        }
        // Includes the internal cables of every instantiated layer component.
        #expect(count == 3_264)
    }

    private func checkRoutes(_ source: OrigamiGraph, in graph: Graph, name: String) throws {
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
            case "pulse": return through("value")
            case "split3D": return through("vector")
            case "splitPoint": return through("point")
            case "makePoint": return through("x") && through("y")
            case "vector3D": return through("z") || (through("x") && through("y"))
            default: return false
            }
        }

        var gestures: [UInt64: PortRef] = [:]
        for (from, output, to, _) in source.connections {
            guard let kind = source.patches[to]?.prototype,
                  kind == "origami.DoubleTap" || kind == "origami.LongPress" else { continue }
            let interaction = try #require(port(from, output))
            let gesture = PortRef(node: interaction.node, port: kind == "origami.DoubleTap" ? "doubleTap" : "longPress")
            #expect(inputs.values.contains(gesture), "\(name): \(gesture)")
            gestures[to] = gesture
        }
        var destinations = Set<PortRef>()
        for (from, output, to, input) in source.connections where gestures[to] == nil {
            let start = try #require(gestures[from] ?? source.routedOutputs[from]?[output] ?? port(from, output), "\(name): \(output)")
            let end = try #require(source.routedInputs[to]?[input] ?? port(to, input), "\(name): \(input)")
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

    @Test(arguments: ["Layers_Layout", "Loop_Transform", "Animation_Time"])
    func screenInteractionsReachTheFrontPage(_ name: String) throws {
        let runtime = try open(name)
        let node = try #require(runtime.document.graph.nodes.first { $0.kind == "interaction" })
        let point = Point2(x: 120, y: 180)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: node.id, port: "down")) == .bool(true))
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: node.id, port: "tap")) == .pulse(true))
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
        tap(.init(x: 190, y: 374))
        #expect(runtime.isEditingText)
        runtime.send(.text("Hello"))
        runtime.tick(dt: 1 / 60)
        let field = try #require(runtime.document.graph.nodes.first { $0.kind == "textInput" })
        #expect(runtime.outputValue(.init(node: field.id, port: "text")) == .text("Hello"))
        tap(.init(x: 190, y: 750))
        #expect(!runtime.isEditingText)
    }

    @Test func hoveringRowsRequestsTheirCursors() throws {
        let runtime = try open("Interaction_Hover")
        for (row, cursor) in [2, 10, 18].enumerated() {
            runtime.send(.hover(.init(x: 300, y: Double(160 + row * 290))))
            runtime.advance(seconds: 0.1)
            #expect(runtime.takeEffects().contains {
                if case let .mouseCursor(index, _, _) = $0 { return index == cursor }
                return false
            })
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

    @Test func loopSelectionTurnsOnTheTappedRowWhileClearingTheOthers() throws {
        let runtime = try open("Loop_Choose")
        let choice = try #require(runtime.document.graph.nodes.first { $0.kind == "origamiSwitch" })
        let point = Point2(x: 120, y: 386)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(point))
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValues(.init(node: choice.id, port: "on")) == [false, false, true, false, false].map(Value.bool))
    }

    @Test func aLoopOnAnIconRepeatsItsWholeCard() throws {
        let runtime = try open("Loop_Index")
        let page = try #require(runtime.resolved.children.first)
        let layout = try #require(page.children.first)
        let cards = layout.children.filter { $0.name == "Card" }
        #expect(cards.map(\.instance) == Array(0..<6))
        #expect(Set(cards.map { $0.origin }).count == 6)
    }

    @Test func nestedSwitchesAreIndependentAndResetTogether() throws {
        let runtime = try open("Layer_List")
        let nodes = runtime.document.graph.nodes
        let switches = nodes.filter { $0.kind == "origamiSwitch" }
        func countOn() -> Int {
            switches.count { runtime.outputValue(.init(node: $0.id, port: "on")) == .bool(true) }
        }
        func tap(_ node: PatchNode) throws {
            let id = try #require(node.layerID)
            let point = try #require(ViewerSnapshot.center(of: id, in: runtime.resolved))
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 0.1)
        }
        let targets = nodes.filter { $0.kind == "interaction" }
        let reset = try #require(targets.first { $0.layerID.flatMap { runtime.document.layer($0)?.name } == "Reset" })
        let rows = targets.filter { $0.id != reset.id }
        try #require(rows.count == 6)
        #expect(countOn() == 0)
        for (index, row) in rows.enumerated() {
            try tap(row)
            #expect(countOn() == index + 1)
        }
        try tap(reset)
        #expect(countOn() == 0)
    }
}
