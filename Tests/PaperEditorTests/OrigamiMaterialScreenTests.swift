import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiMaterialScreenTests {
    private typealias Port = OrigamiGraph.SourcePort

    private func makeGraph(transition: Double = 1, startState: Bool = true) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: .init(
            builtin: 7000,
            prototype: "material.Screen",
            name: "Artboard 1",
            inputs: [
                Port(id: 11, name: "Present"),
                Port(id: 12, name: "Dismiss"),
                Port(id: 13, name: "Transition", defaultValue: .number(transition)),
                Port(id: 14, name: "Background", defaultValue: .color(.white)),
                Port(id: 15, name: "Start State", defaultValue: .bool(startState)),
                Port(id: 16, name: "Scale", defaultValue: .number(1)),
                Port(id: 17, name: "Layout", defaultValue: .bool(false)),
                Port(id: 18, name: "Direction", defaultValue: .number(0)),
                Port(id: 19, name: "Alignment", defaultValue: .point(.zero)),
                Port(id: 20, name: "Padding", defaultValue: .color(ColorValue(red: 0, green: 0, blue: 0, alpha: 0))),
            ],
            outputs: [
                Port(id: 21, name: "Progress", tag: 1001),
                Port(id: 22, name: "Presented", tag: 1002),
                Port(id: 23, name: "Previous Screen Scale", tag: 1003),
            ],
            position: Point2(x: 400, y: 300)
        )]
        graph.patchOrder = [1]
        try graph.createNodes()
        return graph
    }

    @Test func materialScreenBecomesPageWithPushBackgroundAndSublayer() throws {
        let graph = try makeGraph()
        let page = try #require(graph.layers[1])
        #expect(page.isPage)
        #expect(page.value(.fill) == .color(.clear))

        let chrome = try #require(graph.screenContainers[1])
        let push = try #require(chrome.pushBackground)
        #expect(push.name == "Push Background")
        #expect(push.value(.fill) == .color(.black))
        #expect(push.value(.opacity) == .number(0.8))
        #expect(push.value(.widthMode) == .text("Grow"))
        #expect(push.value(.heightMode) == .text("Grow"))
        #expect(chrome.sublayer.name == "Sublayer Placeholder")
        #expect(chrome.sublayer.value(.fill) == .color(.white))
        #expect(chrome.sublayer.value(.widthMode) == .text("Grow"))
        #expect(chrome.sublayer.value(.heightMode) == .text("Grow"))
        #expect(graph.screenContainerViews[1]?.pushBackground != nil)

        let modalGraph = try makeGraph(transition: 0, startState: true)
        let modal = try #require(modalGraph.screenContainers[1]?.pushBackground)
        #expect(modal.value(.opacity) == .number(0))

        let dismissedGraph = try makeGraph(transition: 1, startState: false)
        let dismissed = try #require(dismissedGraph.screenContainers[1]?.pushBackground)
        #expect(dismissed.value(.opacity) == .number(0))
    }

    @Test func materialScreenNavigationOutputsAndBackdropFollowTransitionAndStartState() throws {
        let cases: [(Double, Navigation.Style, Double, Double)] = [
            (0, .modal, 1, 0),
            (1, .push, 0.85, 0.8),
            (2, .replace, 1, 0),
        ]
        for (transition, expectedStyle, expectedScale, expectedBackdrop) in cases {
            for start in [true, false] {
                var graph = try makeGraph(transition: transition, startState: start)
                graph.connections = [(2, 21, 1, 11), (2, 22, 1, 12)]
                let page = try #require(graph.layers[1])
                let chrome = try #require(graph.screenContainers[1])
                let pushBackground = try #require(chrome.pushBackground)
                var sublayer = chrome.sublayer
                sublayer.children = []
                var pageWithChildren = page
                pageWithChildren.children = [pushBackground, sublayer]
                var children = [pageWithChildren]
                if !start { children.insert(Layer.newPage(name: "Home"), at: 0) }
                let screen = Layer(name: "Screen", kind: .screen,
                                   properties: [.size: .size(Size2(width: 360, height: 640))],
                                   children: children)
                var cables: [Connection] = []
                graph.attachNavigation(to: screen, cables: &cables)

                let show = try #require(graph.generated.first { $0.kind == PatchKind.navigate })
                let back = try #require(graph.generated.first { $0.kind == PatchKind.navigateBack })
                #expect(show.inputs["style"] == .text(expectedStyle.rawValue))
                #expect(show.inputs["origamiTiming"] == .bool(true))
                #expect(show.inputs["material"] == .bool(true))
                #expect(show.inputs["edgeSwipe"] == .bool(false))
                #expect(graph.routedInputs[1]?[11]?.node == show.id)
                #expect(graph.routedInputs[1]?[12]?.node == back.id)

                let progress = try #require(graph.routedOutputs[1]?[21])
                let presented = try #require(graph.routedOutputs[1]?[22])
                let scale = try #require(graph.routedOutputs[1]?[23])
                #expect(progress == PortRef(node: show.id, port: "progress"))
                #expect(presented == PortRef(node: show.id, port: "showing"))
                let scaleNode = try #require(graph.generated.first { $0.id == scale.node })
                #expect(scaleNode.kind == "transition")
                #expect(scaleNode.inputs["start"] == .number(1))
                #expect(scaleNode.inputs["end"] == .number(expectedStyle == .push ? 0.85 : 1))
                #expect(cables.contains {
                    $0.from == PortRef(node: show.id, port: "progress")
                        && $0.to == PortRef(node: scale.node, port: "progress")
                })

                let document = Document(screen: screen, graph: Graph(
                    nodes: Array(graph.nodes.values) + graph.generated,
                    connections: cables))
                let runtime = Runtime(document: document)
                runtime.tick(dt: 1.0 / 60)
                #expect(runtime.outputValue(progress)?.numberValue == (start ? 1.0 : 0.0))
                #expect(runtime.outputValue(presented)?.boolValue == start)
                #expect(abs((runtime.outputValue(scale)?.numberValue ?? .nan) - (start ? expectedScale : 1.0)) < 1e-9)
                let backdropView = try #require(graph.screenContainerViews[1]?.pushBackground)
                let opacity = PortRef(node: backdropView, port: LayerProperty.opacity.rawValue)
                #expect(runtime.inputValue(opacity) == .number(start ? expectedBackdrop : 0))
                let resolvedBackdrop = runtime.resolved.find(pushBackground.id)
                if start {
                    #expect(resolvedBackdrop?.opacity == expectedBackdrop)
                } else {
                    #expect(resolvedBackdrop == nil)
                }
            }
        }
    }
}
