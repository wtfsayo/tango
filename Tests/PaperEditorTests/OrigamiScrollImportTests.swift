import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

// Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
struct OrigamiScrollImportTests {
    private func load(_ name: String) throws -> PaperModel.Document {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name + ".origami")
        return try OrigamiImport.load(Data(contentsOf: file)).package.document
    }

    private func nodes(_ document: PaperModel.Document, _ kind: String) -> [PatchNode] {
        document.graph.nodes.filter { $0.kind == kind }
    }

    @Test func draggingThePressedSquareMovesItAfterReopening() throws {
        let document = try PaperModel.Document.decode(from: load("Interaction_Drag").encoded())
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        let drag = try #require(nodes(document, "origamiDragPosition").first)
        let press = try #require(nodes(document, "interaction").first { $0.name == "Interaction" })
        let square = try #require(press.layerID)
        let start = try #require(runtime.resolved.find(square)).origin
        runtime.send(.touchDown(Point2(x: 158, y: 333)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: press.id, port: "down")) == .bool(true))
        runtime.send(.touchMoved(Point2(x: 188, y: 213)))
        runtime.tick(dt: 1 / 60)
        let travel = Point2(x: 30, y: -120)
        #expect(runtime.outputValue(.init(node: drag.id, port: "position")) == .point(travel))
        #expect(runtime.resolved.find(square)?.origin == start + travel)
        runtime.send(.touchUp(Point2(x: 188, y: 213)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: press.id, port: "down")) == .bool(false))
    }

    @Test func draggingAcrossTheFrameClipsAndHoldsOnRelease() throws {
        let document = try PaperModel.Document.decode(from: load("Interaction_Drag").encoded())
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        let drag = try #require(nodes(document, "origamiDragPosition").first)
        let touch = try #require(nodes(document, "interaction").first { $0.name == "Drag" })
        let press = try #require(nodes(document, "interaction").first { $0.name == "Interaction" })
        let square = try #require(press.layerID)
        let start = try #require(runtime.resolved.find(square)).origin
        runtime.send(.touchDown(Point2(x: 80, y: 300)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "down")) == .bool(true))
        for (x, moved) in [(110.0, 30.0), (150.0, 70.0), (200.0, 120.0), (250.0, 157.5), (290.0, 157.5)] {
            runtime.send(.touchMoved(Point2(x: x, y: 300)))
            runtime.tick(dt: 1 / 60)
            let travel = Point2(x: moved, y: 0)
            #expect(runtime.outputValue(.init(node: drag.id, port: "position")) == .point(travel), "move to \(x)")
            #expect(runtime.resolved.find(square)?.origin == start + travel, "move to \(x)")
        }
        runtime.tick(dt: 1 / 30)
        runtime.send(.touchUp(Point2(x: 290, y: 300)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "down")) == .bool(false))
        for dt in [1.0 / 60.0, 1.0 / 30.0, 1.0 / 60.0] {
            runtime.tick(dt: dt)
            #expect(runtime.outputValue(.init(node: drag.id, port: "position")) == .point(Point2(x: 157.5, y: 0)))
            #expect(runtime.resolved.find(square)?.origin == start + Point2(x: 157.5, y: 0))
        }
    }

    @Test func disablingTheImportedDragLeavesTheSquareStill() throws {
        var document = try PaperModel.Document.decode(from: load("Interaction_Drag").encoded())
        let touch = try #require(nodes(document, "interaction").first { $0.name == "Drag" })
        let drag = try #require(nodes(document, "origamiDragPosition").first)
        for id in [touch.id, drag.id] {
            let index = try #require(document.graph.nodes.firstIndex { $0.id == id })
            document.graph.nodes[index].inputs["enabled"] = .bool(false)
        }
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        let press = try #require(nodes(document, "interaction").first { $0.name == "Interaction" })
        let square = try #require(press.layerID)
        let start = try #require(runtime.resolved.find(square)).origin
        runtime.send(.touchDown(Point2(x: 80, y: 300)))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchMoved(Point2(x: 110, y: 300)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "down")) == .bool(false))
        #expect(runtime.outputValue(.init(node: drag.id, port: "position")) == .point(.zero))
        #expect(runtime.resolved.find(square)?.origin == start)
    }

    @Test func aPagingScrollKeepsThePaddingOfTheLayerItScrollsAndItsPagePadding() throws {
        // Navigation_Vertical Page: Scroll Y pages, the scrolled layer has 20 above and below
        // it, and Scroll Settings puts 24 between pages.
        let document = try load("Navigation_Vertical Page")
        let scroll = try #require(nodes(document, "scroll").first)
        #expect(scroll.inputs["modeX"] == .number(0))
        #expect(scroll.inputs["modeY"] == .number(2))
        let settings = try #require(nodes(document, "origamiScrollSettings").first)
        #expect(settings.inputs["contentPadding"] == .size(Size2(width: 0, height: 40)))
        #expect(settings.inputs["pagePadding"] == .size(Size2(width: 0, height: 24)))
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: settings.id, port: "settings") && $0.to == PortRef(node: scroll.id, port: "settings")
        })
    }

    @Test func aWiredPagingModeKeepsTheLastCardsTrailingInset() throws {
        let document = try load("Interaction_Scroll")
        let carousel = try #require(nodes(document, "scroll").first { $0.inputs["axis"] == .text("Horizontal") })
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.5)
        let content = try #require(carousel.layerID)
        let row = try #require(document.screen.parent(of: content))
        let y = try #require(runtime.resolved.find(row.id)).frame.midY
        #expect(runtime.resolved.hitTest(Point2(x: 300, y: y)).contains(content))
        for page in 1...2 {
            runtime.send(.touchDown(Point2(x: 300, y: y)))
            runtime.tick(dt: 1 / 60)
            for step in 1...8 {
                runtime.send(.touchMoved(Point2(x: 300 - Double(step) * 16, y: y)))
                runtime.tick(dt: 1 / 60)
            }
            runtime.send(.touchUp(Point2(x: 172, y: y)))
            runtime.advance(seconds: 3)
            #expect(runtime.outputValue(PortRef(node: carousel.id, port: "pageX")) == .number(Double(page)))
        }
        // Three 220 pt cards, two 24 pt gaps and two 36 pt insets in a 375 pt viewport.
        #expect(runtime.outputValue(PortRef(node: carousel.id, port: "offsetX")) == .number(-405))
    }

    @Test func aScrollOnBothAxesKeepsBothModesAndItsAnimatedJumps() throws {
        let document = try load("Navigation_Jumping")
        let scroll = try #require(nodes(document, "scroll").first)
        #expect(scroll.inputs["modeX"] == .number(1))
        #expect(scroll.inputs["modeY"] == .number(1))
        let settings = try #require(nodes(document, "origamiScrollSettings").first)
        // Jump style 0 is Origami's animated jump.
        #expect(settings.inputs["jumpStyleY"] == .number(0))
    }

    @Test func aFreeScrollNeedsNoExtraSettingsPatch() throws {
        let document = try load("Navigation_Sticky Header")
        #expect(nodes(document, "scroll").count == 1)
        #expect(nodes(document, "origamiScrollSettings").isEmpty)
    }

    @Test func everyScrollInTheExamplesComesToRestWithinItsBounds() throws {
        let names = [
            "Interaction_Scroll", "Layer_Full", "Layer_Pivot", "Loop_Delay", "Loop_Pile", "Navigation_Collapse",
            "Navigation_Jumping", "Navigation_Pull to Refresh", "Navigation_Scrollaway", "Navigation_Sticky Header",
            "Navigation_Swipeable", "Navigation_Vertical Page",
        ]
        for name in names {
            let document = try load(name)
            let runtime = Runtime(document: document)
            runtime.advance(seconds: 0.5)
            let size = runtime.resolved.size
            for (from, to) in [
                (Point2(x: size.width * 0.5, y: size.height * 0.8), Point2(x: size.width * 0.5, y: size.height * 0.2)),
                (Point2(x: size.width * 0.8, y: size.height * 0.5), Point2(x: size.width * 0.2, y: size.height * 0.5)),
            ] {
                runtime.send(.touchDown(from))
                runtime.tick(dt: 1 / 60)
                for step in 1...12 {
                    let t = Double(step) / 12
                    runtime.send(.touchMoved(Point2(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)))
                    runtime.tick(dt: 1 / 60)
                }
                runtime.send(.touchUp(to))
                runtime.tick(dt: 1 / 60)
                runtime.advance(seconds: 8)
                for node in nodes(document, "scroll") {
                    let ports = ["offset", "offsetX", "offsetY", "velocity", "pageX", "pageY"]
                    let values = ports.compactMap { runtime.outputValue(PortRef(node: node.id, port: $0)) }
                    #expect(values.count == ports.count, "\(name) is missing a scroll output")
                    let finite = values.allSatisfy { value in
                        if case let .number(number) = value { return number.isFinite }
                        return false
                    }
                    #expect(finite, "\(name) has a non-finite scroll output")
                    #expect(runtime.outputValue(PortRef(node: node.id, port: "velocity")) == .number(0), "\(name) is still moving")
                }
            }
        }
    }
}
