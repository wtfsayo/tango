import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Interface Orientation (builtin 5013) runs as an editable patch: its settings and
/// cables decide which ways the screen turns, and the device's reading turns it.
@MainActor
@Suite struct OrigamiInterfaceOrientationTests {
    private typealias Port = OrigamiGraph.SourcePort
    private typealias Orientation = OrigamiInterfaceOrientation

    /// DeviceOrientationPatch's inputs in its visible order; the tags are InterfaceOrientation's.
    private static let ports = [
        Port(id: 11, name: "Start In", type: 6, tag: 101), Port(id: 12, name: "Portrait", type: 5, tag: 102),
        Port(id: 14, name: "Landscape Left", type: 5, tag: 104), Port(id: 13, name: "Landscape Right", type: 5, tag: 103),
        Port(id: 15, name: "Upside Down", type: 5, tag: 105),
    ]

    private func imported(values: [UInt64: Value]) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: .init(builtin: 5013, prototype: "builtin.deviceOrientation", name: "Interface Orientation",
                                  inputs: Self.ports, outputs: [])]
        graph.patchOrder = [1]
        graph.values = values
        try graph.createNodes()
        return graph
    }

    @Test func startInSnapsJustBelowAnOrientationBoundary() throws {
        let graph = try imported(values: [11: .number(0.999999)])
        let patch = try #require(graph.nodes[1])
        let runtime = Runtime(document: PaperModel.Document(graph: Graph(nodes: [patch])))
        runtime.tick(dt: 0)
        #expect(runtime.interfaceOrientation == .landscapeRight)
    }

    @Test func importedPatchKeepsItsSettingsAndCabledInputsTurnTheScreenThroughRestartAndReopen() throws {
        let graph = try imported(values: [11: .number(0), 14: .bool(false)])
        let orientation = try #require(graph.nodes[1])
        #expect(orientation.kind == Orientation.kind)
        #expect(orientation.inputs["startIn"] == .number(0) && orientation.inputs["landscapeLeft"] == .bool(false))
        #expect(graph.ports[1]?[13] == "landscapeRight" && graph.ports[1]?[15] == "upsideDown")
        #expect(!graph.warnings.contains { $0.contains("Interface Orientation") })

        var screen = Layer(name: "Screen", kind: .screen)
        screen.set(.size, .size(Size2(width: 390, height: 844)))
        var panel = Layer(name: "Panel", kind: .view)
        panel.set(.widthMode, .text("Percent"))
        panel.set(.heightMode, .text("Percent"))
        panel.set(.size, .size(Size2(width: 1, height: 0.5)))
        screen.children = [panel]
        var document = PaperModel.Document(screen: screen, graph: Graph(nodes: [orientation]))
        let allow = document.graph.add(PatchNode(kind: "value", inputs: ["value": .bool(false)], valueType: .bool))
        let info = document.graph.add(PatchNode(kind: "origamiDeviceInfo"))
        document.graph.connect(from: .init(node: allow, port: "value"), to: .init(node: orientation.id, port: "landscapeRight"))

        let runtime = Runtime(document: document)
        func expectScreen(_ turned: Orientation, _ width: Double, _ height: Double) {
            #expect(runtime.interfaceOrientation == turned)
            #expect(runtime.resolved.size == Size2(width: width, height: height))
            #expect(runtime.resolved.find(panel.id)?.size == Size2(width: width, height: height / 2))
            #expect(runtime.outputValue(.init(node: info, port: "size")) == .size(Size2(width: width, height: height)))
        }
        runtime.tick(dt: 0)
        expectScreen(.portrait, 390, 844)
        // The phone turned to its landscape left asks for the interface's landscape right, not yet allowed.
        runtime.setDevice("device.orientation", .number(270))
        runtime.tick(dt: 0)
        expectScreen(.portrait, 390, 844)
        // The cable allows it: the screen turns to the way the phone is held.
        document.graph.update(allow) { $0.inputs["value"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        expectScreen(.landscapeRight, 844, 390)
        #expect(document.screen.value(.size) == .size(Size2(width: 390, height: 844)))
        // Landscape left is still off; upright is allowed again.
        runtime.setDevice("device.orientation", .number(90))
        runtime.tick(dt: 0)
        expectScreen(.landscapeRight, 844, 390)
        runtime.setDevice("device.orientation", .number(0))
        runtime.tick(dt: 0)
        expectScreen(.portrait, 390, 844)
        runtime.setDevice("device.orientation", .number(270))
        runtime.tick(dt: 0)
        expectScreen(.landscapeRight, 844, 390)
        // Disallowing the way the screen is in turns it back to Start In.
        document.graph.update(allow) { $0.inputs["value"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        expectScreen(.portrait, 390, 844)

        document.graph.update(allow) { $0.inputs["value"] = .bool(true) }
        runtime.update(document: document)
        runtime.restart()
        runtime.tick(dt: 0)
        expectScreen(.landscapeRight, 844, 390)

        let reopened = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        reopened.tick(dt: 0)
        #expect(reopened.interfaceOrientation == .portrait && reopened.resolved.size == Size2(width: 390, height: 844))
        reopened.setDevice("device.orientation", .number(270))
        reopened.tick(dt: 0)
        #expect(reopened.interfaceOrientation == .landscapeRight && reopened.resolved.size == Size2(width: 844, height: 390))
        #expect(reopened.resolved.find(panel.id)?.size == Size2(width: 844, height: 195))

        // Removing the patch gives the screen back its own size.
        document.graph.remove(orientation.id)
        reopened.update(document: document)
        reopened.tick(dt: 0)
        #expect(reopened.interfaceOrientation == nil && reopened.resolved.size == Size2(width: 390, height: 844))
    }

    @Test func startInDecidesTheFirstScreenAndEachRestartWithoutAReading() throws {
        var screen = Layer(name: "Screen", kind: .screen)
        screen.set(.size, .size(Size2(width: 375, height: 667)))
        let unclaimed = PatchNode(kind: Orientation.kind, inputs: ["startIn": .number(-1)])
        let orientation = PatchNode(kind: Orientation.kind, inputs: ["startIn": .number(2), "portrait": .bool(false)])
        var document = PaperModel.Document(screen: screen, graph: Graph(nodes: [unclaimed, orientation]))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        // A Start In of -1 claims nothing, so the second patch decides.
        #expect(runtime.interfaceOrientation == .landscapeLeft && runtime.resolved.size == Size2(width: 667, height: 375))

        // A new Start In takes effect at the next start; the screen stays where it is meanwhile.
        document.graph.update(orientation.id) { $0.inputs["startIn"] = .number(3); $0.inputs["upsideDown"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.interfaceOrientation == .landscapeLeft)
        runtime.restart()
        runtime.tick(dt: 0)
        #expect(runtime.interfaceOrientation == .upsideDown && runtime.resolved.size == Size2(width: 375, height: 667))

        // A screen that follows the Mac window is never turned.
        document.resizable = true
        document.graph.update(orientation.id) { $0.inputs["startIn"] = .number(1) }
        let resizable = Runtime(document: document)
        resizable.tick(dt: 0)
        #expect(resizable.interfaceOrientation == .landscapeRight && resizable.resolved.size == Size2(width: 375, height: 667))
    }

    @Test func supportedWaysFallBackAsTheViewersDo() throws {
        let all: Set<Orientation> = [.portrait, .landscapeLeft, .landscapeRight]
        #expect(Orientation.Settings(start: 1, allowed: all).initial == .landscapeRight)
        #expect(Orientation.Settings(start: 1, allowed: [.portrait, .upsideDown]).initial == .portrait)
        // Without Start In or portrait, the next allowed way turning clockwise from portrait.
        #expect(Orientation.Settings(start: 0, allowed: [.upsideDown, .landscapeRight]).initial == .upsideDown)
        #expect(Orientation.Settings(start: 7, allowed: [.landscapeRight]).initial == .landscapeRight)
        // Nothing allowed leaves the device's default.
        #expect(Orientation.Settings(start: 3, allowed: []).initial == .portrait)

        var state = Orientation.State()
        state.step(Orientation.Settings(start: 0, allowed: all), device: .upsideDown)
        #expect(state.current == .portrait)
        state.step(Orientation.Settings(start: 0, allowed: all.union([.upsideDown])), device: .upsideDown)
        #expect(state.current == .upsideDown)
        state.step(Orientation.Settings(start: 0, allowed: [.landscapeLeft]), device: nil)
        #expect(state.current == .landscapeLeft)

        #expect(Orientation(deviceDegrees: 90) == .landscapeLeft && Orientation(deviceDegrees: 270) == .landscapeRight)
        #expect(Orientation(deviceDegrees: 45) == nil)
        #expect(Orientation.landscapeLeft.screenSize(Size2(width: 390, height: 844)) == Size2(width: 844, height: 390))
        #expect(Orientation.upsideDown.screenSize(Size2(width: 844, height: 390)) == Size2(width: 390, height: 844))
        #expect(Orientation.landscapeRight.screenSize(Size2(width: 500, height: 500)) == Size2(width: 500, height: 500))

        // The importer opens the screen at the size the patch starts in.
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 5013, prototype: "", name: "", inputs: Self.ports, outputs: [])
        graph.values = [11: .number(0), 12: .bool(false), 14: .bool(false), 15: .bool(true)]
        #expect(graph.viewportSize(device: "iPhone6", selected: nil) == Size2(width: 375, height: 667))
        graph.values[15] = .bool(false)
        #expect(graph.viewportSize(device: "iPhone6", selected: nil) == Size2(width: 667, height: 375))
    }
}
