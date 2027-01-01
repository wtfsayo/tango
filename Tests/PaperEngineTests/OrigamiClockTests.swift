import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiClockTests {
    @Test func aRestartInAnyRowFinishesThisFrameThenClearsStateAndQueuedControls() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([])], valueType: .bool))
        let restart = graph.add(PatchNode(kind: "restartPrototype", valueType: .bool))
        let button = graph.add(PatchNode(kind: PatchKind.button))
        let counter = graph.add(PatchNode(kind: "counter"))
        let start = graph.add(PatchNode(kind: "startPulse"))
        graph.connect(from: .init(node: source, port: "value"), to: .init(node: restart, port: "restart"))
        graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: counter, port: "increase"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        let count = PortRef(node: counter, port: "value")
        runtime.tick(dt: 0)
        runtime.press(control: button)
        runtime.tick(dt: 0.25)
        #expect(runtime.outputValue(count) == .number(1))
        #expect(!runtime.tick(dt: 0.25))
        document.graph.update(source) { $0.inputs["array"] = .array([.bool(false), .bool(true)]) }
        runtime.update(document: document)
        #expect(runtime.tick(dt: 0.25))
        #expect(runtime.time == 0.75 && runtime.outputValue(count) == .number(1))
        runtime.press(control: button)
        runtime.tick(dt: 0.125)
        #expect(runtime.frameCount == 1 && runtime.time == 0.125)
        #expect(runtime.outputValue(count) == .number(0))
        #expect(runtime.outputValue(.init(node: start, port: "pulse")) == .pulse(true))
        runtime.tick(dt: 0.125)
        runtime.tick(dt: 0.125)
        #expect(runtime.frameCount == 3)
    }

    @Test func delayKeepsThePreviousLoopEvenAcrossEmptyFrames() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.text("a"), .text("b")])], valueType: .text))
        let delay = graph.add(PatchNode(kind: "origamiDelayOne", valueType: .text))
        graph.connect(from: .init(node: source, port: "value"), to: .init(node: delay, port: "value"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        let value = PortRef(node: delay, port: "value")
        func set(_ items: [String]) {
            document.graph.update(source) { $0.inputs["array"] = .array(items.map(Value.text)) }
            runtime.update(document: document)
        }
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValues(value) == [.text(""), .text("")])
        set(["c"])
        #expect(runtime.tick(dt: 2))
        #expect(runtime.outputValues(value) == [.text("a"), .text("b")])
        set([])
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValues(value) == [.text("c")])
        set(["new"])
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValues(value).isEmpty)
        #expect(!runtime.tick(dt: 0))
        #expect(runtime.outputValues(value) == [.text("new")])
        runtime.restart()
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValues(value) == [.text("")])
    }

    @Test func delayKeepsTheLevelButNotThePreviousFramesForceDirtyMarker() {
        var graph = Graph()
        let button = graph.add(PatchNode(kind: PatchKind.button))
        let delay = graph.add(PatchNode(kind: "origamiDelayOne", valueType: .pulse))
        let wait = graph.add(PatchNode(kind: "origamiWait"))
        let pulse = PortRef(node: delay, port: "value")
        let fired = PortRef(node: wait, port: "fired")
        graph.connect(from: .init(node: button, port: "pressed"), to: pulse)
        graph.connect(from: pulse, to: .init(node: wait, port: "start"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        runtime.press(control: button)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(pulse) == .pulse(false))
        runtime.press(control: button)
        runtime.tick(dt: 0.5)
        #expect(runtime.outputValue(pulse) == .pulse(true))
        runtime.tick(dt: 0.5)
        #expect(runtime.outputValue(pulse) == .pulse(true))
        #expect(runtime.outputValue(fired) == .bool(false))
        #expect(!runtime.tick(dt: 0.5))
        #expect(runtime.outputValue(pulse) == .pulse(false))
        #expect(runtime.outputValue(fired) == .bool(true))
        document.graph.update(wait) { $0.inputs["duration"] = .number(2) }
        runtime.update(document: document)
        runtime.press(control: button)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(fired) == .bool(true))
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValue(fired) == .bool(false))
        runtime.restart()
        runtime.tick(dt: 3)
        #expect(!runtime.tick(dt: 3))
        #expect(runtime.outputValue(fired) == .bool(false))
    }

    @Test func consecutiveStartEventsRestartWaitAndDurationIsLive() {
        var graph = Graph()
        let button = graph.add(PatchNode(kind: PatchKind.button))
        let wait = graph.add(PatchNode(kind: "origamiWait"))
        graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: wait, port: "start"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        let fired = PortRef(node: wait, port: "fired")
        runtime.press(control: button)
        runtime.tick(dt: 0)
        runtime.press(control: button)
        runtime.tick(dt: 0.5)
        #expect(runtime.tick(dt: 0.5))
        #expect(runtime.outputValue(fired) == .bool(false))
        document.graph.update(wait) { $0.inputs["duration"] = .number(0.5) }
        runtime.update(document: document)
        #expect(!runtime.tick(dt: 0))
        #expect(runtime.outputValue(fired) == .bool(true))
    }

    @Test func heldStartsRestartOnlyForDirtyPortsOrNewRows() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.bool(true), .bool(false)])], valueType: .bool))
        let wait = graph.add(PatchNode(kind: "origamiWait", valueType: .bool))
        graph.connect(from: .init(node: source, port: "value"), to: .init(node: wait, port: "start"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        let fired = PortRef(node: wait, port: "fired")
        runtime.tick(dt: 0)
        document.graph.update(source) { $0.inputs["array"] = .array([.bool(true), .bool(true)]) }
        runtime.update(document: document)
        runtime.tick(dt: 0.5)
        #expect(runtime.tick(dt: 0.5))
        #expect(runtime.outputValues(fired) == [.bool(false), .bool(false)])
        #expect(!runtime.tick(dt: 0.5))
        #expect(runtime.outputValues(fired) == [.bool(true), .bool(true)])
    }

    @Test func aNewRowUnderAHeldStartGetsItsOwnClock() {
        var graph = Graph()
        let durations = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.number(1)])], valueType: .number))
        let wait = graph.add(PatchNode(kind: "origamiWait", inputs: ["start": .bool(true)], valueType: .bool))
        graph.connect(from: .init(node: durations, port: "value"), to: .init(node: wait, port: "duration"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        let fired = PortRef(node: wait, port: "fired")
        runtime.tick(dt: 0)
        document.graph.update(durations) { $0.inputs["array"] = .array([.number(1), .number(1)]) }
        runtime.update(document: document)
        #expect(runtime.tick(dt: 1))
        #expect(runtime.outputValues(fired) == [.bool(true), .bool(false)])
        #expect(!runtime.tick(dt: 1))
        #expect(runtime.outputValues(fired) == [.bool(true), .bool(true)])
    }

    @Test func waitReadsAnEmptyDurationLoopAsZeroAndAnEmptyStartAsOff() {
        var graph = Graph()
        let start = graph.add(PatchNode(kind: "startPulse"))
        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        let immediate = graph.add(PatchNode(kind: "origamiWait"))
        let inactive = graph.add(PatchNode(kind: "origamiWait", inputs: ["duration": .number(0)], valueType: .number))
        graph.connect(from: .init(node: start, port: "pulse"), to: .init(node: immediate, port: "start"))
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: immediate, port: "duration"))
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: inactive, port: "start"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: immediate, port: "fired")) == [.bool(true)])
        #expect(runtime.outputValues(.init(node: inactive, port: "fired")) == [.bool(false)])
        #expect(!runtime.tick(dt: 0))
    }

    @Test func waitWrapsStartsAndForgetsRemovedRows() {
        var graph = Graph()
        let start = graph.add(PatchNode(kind: "startPulse"))
        let durations = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.number(-1), .number(1), .number(2)])], valueType: .number))
        let wait = graph.add(PatchNode(kind: "origamiWait"))
        graph.connect(from: .init(node: start, port: "pulse"), to: .init(node: wait, port: "start"))
        graph.connect(from: .init(node: durations, port: "value"), to: .init(node: wait, port: "duration"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        let fired = PortRef(node: wait, port: "fired")
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(fired) == [.bool(true), .bool(false), .bool(false)])
        document.graph.update(durations) { $0.inputs["array"] = .array([.number(3), .number(1)]) }
        runtime.update(document: document)
        #expect(runtime.tick(dt: 0.5))
        #expect(runtime.outputValues(fired) == [.bool(true), .bool(false)])
        document.graph.update(durations) { $0.inputs["array"] = .array([.number(3), .number(1), .number(0)]) }
        runtime.update(document: document)
        #expect(!runtime.tick(dt: 0.5))
        #expect(runtime.outputValues(fired) == [.bool(true), .bool(true), .bool(false)])
    }

    @Test func feedbackPropagatesOnlyInImportedGraphsAndStopsAtEquality() throws {
        var graph = Graph()
        let add = graph.add(PatchNode(kind: "add", inputs: ["b": .number(1)]))
        let cap = graph.add(PatchNode(kind: "min", inputs: ["b": .number(2)]))
        let result = PortRef(node: add, port: "result")
        graph.connect(from: result, to: .init(node: cap, port: "a"))
        graph.connect(from: .init(node: cap, port: "result"), to: .init(node: add, port: "a"))
        let native = Runtime(document: Document(graph: graph))
        #expect(!native.tick(dt: 0))
        #expect(native.outputValue(result) == .number(1))
        graph.origamiFeedback = true
        let document = try Document.decode(from: Document(graph: graph).encoded())
        let imported = Runtime(document: document)
        #expect(imported.tick(dt: 0))
        #expect(imported.tick(dt: 0))
        #expect(imported.tick(dt: 0))
        #expect(!imported.tick(dt: 0))
        #expect(imported.outputValue(result) == .number(3))

        let component = ComponentDefinition(name: "Counter", root: Layer(kind: .view), graph: graph)
        let instance = component.instance()
        var host = Document(screen: Layer(kind: .screen, children: [instance]))
        host.components = [component]
        host.normalize()
        let nested = Runtime(document: host)
        #expect(nested.tick(dt: 0))
        #expect(nested.settle(within: 1))
        #expect(nested.outputValue(.init(node: ComponentExpansion.derive(instance.id, add), port: "result")) == .number(3))
    }
}
