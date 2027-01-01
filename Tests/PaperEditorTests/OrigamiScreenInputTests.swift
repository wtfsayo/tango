import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// The Screen inputs the import used to drop when cabled (Start State, Stack, Layout, Cap &
/// Baseline, and Transition on ios.Screen and material.Screen), in the pinned stock
/// components: each lands on a Tango port that reads it, keeps an edit through save and
/// reopen, and changes what the prototype does.
///
///     TANGO_ORIGAMI_SYSTEM_PATCHES=<Origami>/Apps/Diamond/Patches swift test --filter OrigamiScreenInputTests
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiScreenInputTests {
    static let screens = ["desktop.Screen", "ios.Screen", "material.Screen"]

    /// One stock Screen with a root Value patch cabled into every published input.
    struct Stock {
        let name: String
        let source: OrigamiGraph
        var document: PaperModel.Document
        /// Published input name → its port id on the instance and the driver's output.
        let inputs: [String: (port: UInt64, driver: PortRef)]

        init(_ name: String) throws {
            self.name = name
            let folder = try #require(try OrigamiFixture.stockFolders()[name])
            let declared = try OrigamiStockInputTests.declared(in: folder)
            let (source, document) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
            self.source = source
            self.document = document
            var inputs: [String: (port: UInt64, driver: PortRef)] = [:]
            for (index, input) in declared.enumerated() {
                let driver = OrigamiFixture.stockDriver(index)
                let node = try #require(source.nodes[driver.patch], "\(name): \(input.name) has no driver")
                let port = try #require(source.ports[driver.patch]?[driver.output])
                inputs[input.name] = (port: input.id,
                                      driver: source.routedOutputs[driver.patch]?[driver.output] ?? PortRef(node: node.id, port: port))
            }
            self.inputs = inputs
        }

        /// Where the import lands a cable into the instance's input.
        func target(_ input: String) throws -> PortRef {
            let port = try #require(inputs[input], "\(name) has no \(input)").port
            return try #require(source.routedInputs[42]?[port], "\(name): \(input) is not routed")
        }

        func driver(_ input: String) throws -> PortRef { try #require(inputs[input], "\(name) has no \(input)").driver }

        mutating func set(_ input: String, _ value: Value) throws {
            let node = try driver(input).node
            let slot = try #require(document.graph.nodes.firstIndex { $0.id == node })
            document.graph.nodes[slot].inputs["value"] = value
        }

        /// The imported Screen, whichever screens are added beside it.
        var page: Layer {
            get throws { try #require(document.screen.pages.first { $0.children.contains { $0.screenContent == true } }) }
        }
        var content: Layer { get throws { try #require(try page.children.first { $0.screenContent == true }) } }

        /// Adds views to the Screen's content, as layers nested under the instance are.
        mutating func nest(_ layers: [Layer]) throws {
            let content = try self.content.id
            for layer in layers {
                let inserted = document.screen.insert(layer, into: content)
                #expect(inserted)
            }
        }

        func reopen() throws -> (PaperModel.Document, Runtime) {
            let reopened = try PaperModel.Document.decode(from: document.encoded())
            let runtime = Runtime(document: reopened)
            runtime.tick(dt: 1 / 60)
            return (reopened, runtime)
        }
    }

    @Test func everyLostScreenInputLandsOnAPortThatReadsItAfterReopening() throws {
        for name in Self.screens {
            var stock = try Stock(name)
            var expected: [(input: String, kind: String, port: String, value: Value, received: Value)] = [
                ("Start State", PatchKind.navigate, "startsPresented", .number(1), .bool(true)),
                ("Stack", PatchKind.view, LayerProperty.sublayerStacking.rawValue, .number(1), .number(1)),
                ("Layout", "origamiOptionPicker", "option", .bool(true), .number(1)),
                ("Cap & Baseline", PatchKind.view, LayerProperty.capBaseline.rawValue, .bool(true), .bool(true)),
            ]
            if name != "desktop.Screen" { expected.append(("Transition", "value", "value", .number(2), .number(2))) }
            for entry in expected { try stock.set(entry.input, entry.value) }
            let (reopened, runtime) = try stock.reopen()
            for entry in expected {
                let target = try stock.target(entry.input)
                let node = try #require(reopened.graph.node(target.node), "\(name): \(entry.input)")
                #expect(node.kind == entry.kind && target.port == entry.port, "\(name): \(entry.input) → \(node.kind).\(target.port)")
                #expect(reopened.graph.connections.contains(Connection(from: try stock.driver(entry.input), to: target)),
                        "\(name): \(entry.input) keeps its cable")
                #expect(runtime.inputValues(target) == [entry.received], "\(name): \(entry.input) arrives edited")
            }
            // Stack and Cap & Baseline reach the content the Screen's layers are nested in.
            let content = try stock.content.id
            for input in ["Stack", "Cap & Baseline"] {
                #expect(reopened.graph.node(try stock.target(input).node)?.layerID == content, "\(name): \(input)")
            }
        }
    }

    @Test func transitionPicksTheStyleEachScreenPresentsWith() throws {
        for (name, choices) in [
            ("ios.Screen", [(0.0, "Push"), (1, "Modal"), (2, "Instant")]),
            ("material.Screen", [(0.0, "Modal"), (1, "Push"), (2, "Instant")]),
        ] {
            for (transition, style) in choices {
                var stock = try Stock(name)
                try stock.set("Transition", .number(transition))
                let (reopened, runtime) = try stock.reopen()
                let page = try stock.page.id
                let navigate = try #require(reopened.graph.nodes.first { $0.kind == PatchKind.navigate && $0.layerID == page })
                #expect(runtime.inputValues(PortRef(node: navigate.id, port: "style")) == [.text(style)], "\(name) \(transition)")
                guard name == "material.Screen" else { continue }
                // Only Push shrinks the screen beneath and darkens the Push Background.
                for (title, push, other) in [("Previous Screen Scale", 0.85, 1.0), ("Push Background", 0.8, 0.0)] {
                    let node = try #require(reopened.graph.nodes.first { $0.kind == "transition" && $0.name == title })
                    #expect(runtime.inputValues(PortRef(node: node.id, port: "end")) == [.number(style == "Push" ? push : other)],
                            "\(name) \(transition): \(title)")
                }
            }
        }
    }

    @Test func startStatePresentsTheScreenAtRestWhenThePrototypeStarts() throws {
        for name in Self.screens {
            for presented in [false, true] {
                var stock = try Stock(name)
                // A screen of Tango's own first, so the Screen has one to open over.
                stock.document.screen.children.insert(Layer.newPage(name: "Base"), at: 0)
                try stock.set("Start State", .number(presented ? 1 : 0))
                let (_, runtime) = try stock.reopen()
                let page = try stock.page.id
                #expect(stock.document.screen.pages.count == 2)
                #expect(runtime.navigation.presented(of: page) == presented, "\(name) \(presented)")
                // In place on the first frame, with no transition.
                #expect(runtime.navigation.importedPresence(of: page) == (presented ? 1 : 0), "\(name) \(presented)")
                #expect(runtime.navigation.move == nil, "\(name) \(presented)")
                if presented { #expect(runtime.navigation.current == page) }
            }
        }
    }

    @Test func onlyMaterialScreenFollowsStartStateAfterTheFirstFrame() throws {
        for name in Self.screens {
            var stock = try Stock(name)
            stock.document.screen.children.insert(Layer.newPage(name: "Base"), at: 0)
            let page = try stock.page.id
            let (reopened, runtime) = try stock.reopen()
            #expect(!runtime.navigation.presented(of: page))
            var later = reopened
            let driver = try stock.driver("Start State").node
            later.graph.update(driver) { $0.inputs["value"] = .number(1) }
            runtime.update(document: later)
            runtime.tick(dt: 1 / 60)
            // material.Screen's Start State picks between its switches until one is pulsed;
            // ios.Screen and desktop.Screen read it once, as the prototype starts.
            let follows = name == "material.Screen"
            #expect(runtime.navigation.presented(of: page) == follows, "\(name)")
            guard follows else { continue }
            #expect(runtime.navigation.importedPresence(of: page) == 1 && runtime.navigation.move == nil)
            later.graph.update(driver) { $0.inputs["value"] = .number(0) }
            runtime.update(document: later)
            runtime.tick(dt: 1 / 60)
            #expect(!runtime.navigation.presented(of: page) && runtime.navigation.current != page)
        }
    }

    @Test func stackLastOnTopDrawsAndHitsTheNestedLayersInReverse() throws {
        for name in Self.screens {
            for stack in [0.0, 1] {
                var stock = try Stock(name)
                func square(_ name: String) -> Layer {
                    var layer = Layer(name: name, kind: .view)
                    layer.origamiTransform = true
                    layer.set(.size, .size(Size2(width: 100, height: 100)))
                    layer.set(.fill, .color(.black))
                    return layer
                }
                let first = square("First"), second = square("Second")
                try stock.nest([first, second])
                try stock.set("Stack", .number(stack))
                let (_, runtime) = try stock.reopen()
                let content = try #require(runtime.resolved.find(try stock.content.id))
                let drawn = content.paintOrder.map(\.id).filter { $0 == first.id || $0 == second.id }
                #expect(drawn == (stack == 0 ? [first.id, second.id] : [second.id, first.id]), "\(name) \(stack)")
                let hits = runtime.resolved.hitTest(Point2(x: 50, y: 50))
                let top = try #require(hits.first { $0 == first.id || $0 == second.id })
                #expect(top == (stack == 0 ? second.id : first.id), "\(name) \(stack): the front one is hit")
                // Layout keeps the order either way.
                #expect(content.children.map(\.id).filter { $0 == first.id || $0 == second.id } == [first.id, second.id])
            }
        }
    }

    @Test func layoutTurnsTheContentLayoutOnAndOffWithDirectionStillChoosing() throws {
        for name in Self.screens {
            for (layout, direction, arranged) in [(false, 0.0, "None"), (true, 0, "Stack"), (true, 2, "Wrap"), (false, 2, "None")] {
                var stock = try Stock(name)
                try stock.set("Layout", .bool(layout))
                try stock.set("Direction", .number(direction))
                let (_, runtime) = try stock.reopen()
                let content = try #require(runtime.resolved.find(try stock.content.id))
                #expect(content.value(.layout) == .text(arranged), "\(name) \(layout) \(direction)")
            }
        }
    }

    @Test func capAndBaselineLaysTextOutFromCapHeightToBaseline() throws {
        func text(_ name: String) -> Layer {
            var layer = Layer(name: name, kind: .text)
            layer.origamiTransform = true
            layer.set(.text, .text("Hxg"))
            layer.set(.fontSize, .number(24))
            layer.set(.widthMode, .text("Auto"))
            layer.set(.heightMode, .text("Auto"))
            return layer
        }
        for name in Self.screens {
            var frames: [Bool: (first: ResolvedLayer, second: ResolvedLayer)] = [:]
            for capBaseline in [false, true] {
                var stock = try Stock(name)
                let first = text("First"), second = text("Second")
                try stock.nest([first, second])
                try stock.set("Layout", .bool(true))
                try stock.set("Cap & Baseline", .bool(capBaseline))
                let (_, runtime) = try stock.reopen()
                frames[capBaseline] = (try #require(runtime.resolved.find(first.id)), try #require(runtime.resolved.find(second.id)))
            }
            let plain = try #require(frames[false]), caps = try #require(frames[true])
            let measured = TextMeasurer.capBaseline("Hxg", fontSize: 24, weight: 400, maxWidth: nil)
            #expect(measured.above > 0 && measured.below > 0 && measured.height > 0)
            // Each text is drawn whole, as tall as without Cap & Baseline…
            #expect(abs(caps.first.size.height - plain.first.size.height) < 0.01, "\(name)")
            #expect(abs(caps.first.size.height - (measured.height + measured.above + measured.below)) < 0.01, "\(name)")
            // Imported stacks lay out the last child first, independently of paint order.
            let step = caps.first.origin.y - caps.second.origin.y
            #expect(abs(step - measured.height) < 0.01, "\(name): \(step)")
            #expect(abs((plain.first.origin.y - plain.second.origin.y) - plain.second.size.height) < 0.01, "\(name)")
            #expect(abs(caps.second.origin.y - (plain.second.origin.y - measured.above)) < 0.01, "\(name)")
        }
    }
}

/// What the Screen inputs reach, without the stock files: Navigate's Starts Presented, and a
/// Screen content's Stack and Cap & Baseline.
@MainActor
@Suite struct OrigamiScreenContentInputTests {
    private typealias Port = OrigamiGraph.SourcePort

    @Test func storedStackAndCapBaselineMoveToTheScreenContent() throws {
        for prototype in ["ios.Screen", "desktop.Screen", "material.Screen"] {
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.patches = [1: .init(builtin: 7000, prototype: prototype, name: "Home", inputs: [
                Port(id: 11, name: "Stack", defaultValue: .number(1), tag: 41),
                Port(id: 12, name: "Cap & Baseline", defaultValue: .bool(true), tag: 417),
            ], outputs: [], position: .zero)]
            graph.patchOrder = [1]
            try graph.createNodes()
            let page = try #require(graph.layers[1])
            let content = try #require(graph.screenContainers[1]).sublayer
            #expect(page.properties[.sublayerStacking] == nil && page.properties[.capBaseline] == nil)
            #expect(content.value(.sublayerStacking) == .number(1), "\(prototype)")
            #expect(content.value(.capBaseline) == .bool(true), "\(prototype)")
            #expect(Array(content.applicable.suffix(2)) == [.sublayerStacking, .capBaseline])
            #expect(!graph.warnings.contains { $0.contains("Stack") || $0.contains("Cap & Baseline") }, "\(graph.warnings)")
            let views = try #require(graph.screenContainerViews[1])
            #expect(graph.routedInputs[1]?[11] == PortRef(node: views.sublayer, port: LayerProperty.sublayerStacking.rawValue))
            #expect(graph.routedInputs[1]?[12] == PortRef(node: views.sublayer, port: LayerProperty.capBaseline.rawValue))
        }
    }

    @Test func aNativeViewKeepsItsOrderWhateverItsStackOrder() {
        var parent = Layer(name: "Group", kind: .view)
        parent.set(.sublayerStacking, .number(1))
        parent.children = [Layer(name: "A", kind: .view), Layer(name: "B", kind: .view)]
        #expect(ResolvedLayer(parent).paintOrder.map(\.id) == parent.children.map(\.id))
        parent.screenContent = true
        #expect(ResolvedLayer(parent).paintOrder.map(\.id) == parent.children.reversed().map(\.id))
    }

    @Test func startsPresentedCabledOnTheFirstFrameOpensTheScreenAtRest() {
        for (starts, material) in [(true, false), (false, false), (true, true)] {
            let base = Layer.newPage(name: "Base"), top = Layer.newPage(name: "Top")
            var document = PaperModel.Document(screen: Layer(kind: .screen, children: [base, top]))
            let value = document.graph.add(PatchNode(kind: "value", inputs: ["value": .bool(starts)], valueType: .bool))
            let navigate = document.graph.add(PatchNode(kind: PatchKind.navigate, inputs: [
                "style": .text("Push"), "origamiTiming": .bool(true), "material": .bool(material),
            ], layerID: top.id))
            document.graph.connect(from: .init(node: value, port: "value"), to: .init(node: navigate, port: "startsPresented"))
            let runtime = Runtime(document: document)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.navigation.current == (starts ? top.id : base.id))
            #expect(runtime.navigation.move == nil && runtime.navigation.event == nil)
            if starts {
                #expect(runtime.navigation.importedPresence(of: top.id) == 1)
                #expect(runtime.navigation.placement(of: top.id, in: Size2(width: 390, height: 844)).offset == .zero)
            }
        }
    }
}
