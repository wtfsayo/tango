import Testing
import PaperModel
@testable import PaperEngine

@Suite struct MotionPhysicsTests {
    func output(_ runtime: Runtime, _ node: NodeID, _ port: String) -> Double {
        runtime.outputValue(PortRef(node: node, port: port))!.numberValue
    }

    @Test func decayCoastsAndSleeps() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let decay = graph.add(PatchNode(kind: "motionDecay", inputs: ["velocity": .number(100), "rate": .number(4)]))
        graph.connect(from: PortRef(node: key, port: "pressed"), to: PortRef(node: decay, port: "start"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(!runtime.needsAnotherFrame)
        runtime.send(.keyDown("a"))
        runtime.tick(dt: 0.1)
        let first = output(runtime, decay, "value")
        #expect(first > 0 && first < 10)
        #expect(output(runtime, decay, "velocity") < 100)
        #expect(runtime.settle(within: 4))
        #expect(abs(output(runtime, decay, "value") - 25) < 0.01)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func momentumCanBeCaughtAndReversed() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let device = graph.add(PatchNode(kind: "deviceMotion"))
        let motion = graph.add(PatchNode(kind: "momentum"))
        graph.connect(from: PortRef(node: key, port: "down"), to: PortRef(node: motion, port: "hold"))
        graph.connect(from: PortRef(node: device, port: "roll"), to: PortRef(node: motion, port: "drag"))
        graph.connect(from: PortRef(node: device, port: "yaw"), to: PortRef(node: motion, port: "releaseVelocity"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(!runtime.needsAnotherFrame)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0.01)
        runtime.setDevice("motion.roll", .number(30)); runtime.setDevice("motion.yaw", .number(100))
        runtime.tick(dt: 0.01)
        #expect(output(runtime, motion, "value") == 30)
        runtime.send(.keyUp("a")); runtime.tick(dt: 0.05)
        let released = output(runtime, motion, "value")
        #expect(released > 30)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0)
        #expect(output(runtime, motion, "value") == released)
        runtime.setDevice("motion.roll", .number(20)); runtime.setDevice("motion.yaw", .number(-100))
        runtime.tick(dt: 0.01)
        #expect(output(runtime, motion, "value") == released - 10)
        runtime.send(.keyUp("a")); runtime.tick(dt: 0.05)
        #expect(output(runtime, motion, "value") < released - 10)
        #expect(runtime.settle(within: 4))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func momentumRegrabsMidSnapAndUsesReleaseFrameVelocity() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let device = graph.add(PatchNode(kind: "deviceMotion"))
        let motion = graph.add(PatchNode(kind: "momentum", inputs: [
            "initial": .number(40), "detents": .array([.number(0), .number(100)]),
        ]))
        graph.connect(from: .init(node: key, port: "down"), to: .init(node: motion, port: "hold"))
        graph.connect(from: .init(node: device, port: "roll"), to: .init(node: motion, port: "drag"))
        graph.connect(from: .init(node: device, port: "yaw"), to: .init(node: motion, port: "releaseVelocity"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0)
        runtime.setDevice("motion.yaw", .number(200))
        runtime.send(.keyUp("a")); runtime.tick(dt: 0)
        #expect(output(runtime, motion, "velocity") == 200)
        runtime.tick(dt: 0.02)
        let caught = output(runtime, motion, "value")
        #expect(caught > 40 && caught < 50)
        runtime.setDevice("motion.roll", .number(1000))
        runtime.send(.keyDown("a")); runtime.tick(dt: 0.01)
        #expect(output(runtime, motion, "value") == caught)
        runtime.setDevice("motion.roll", .number(995)); runtime.tick(dt: 0.01)
        #expect(abs(output(runtime, motion, "value") - (caught - 5)) < 1e-10)
        runtime.setDevice("motion.yaw", .number(0))
        runtime.send(.keyUp("a")); runtime.tick(dt: 0)
        #expect(output(runtime, motion, "velocity") == 0)
        runtime.tick(dt: 0.02)
        #expect(output(runtime, motion, "value") < caught - 5)
        #expect(runtime.settle(within: 3))
        #expect(output(runtime, motion, "value") == 0)
    }

    @Test func subthresholdMomentumReleaseSleeps() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let motion = graph.add(PatchNode(kind: "momentum", inputs: ["releaseVelocity": .number(0.001)]))
        graph.connect(from: .init(node: key, port: "down"), to: .init(node: motion, port: "hold"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0)
        runtime.send(.keyUp("a")); runtime.tick(dt: 0.01)
        #expect(output(runtime, motion, "velocity") == 0)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func springSwitchCanDragTowardANegativeStopAndReset() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let reset = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("b")]))
        let device = graph.add(PatchNode(kind: "deviceMotion"))
        let toggle = graph.add(PatchNode(kind: "springSwitch", inputs: ["start": .number(10), "end": .number(-90)]))
        graph.connect(from: .init(node: key, port: "down"), to: .init(node: toggle, port: "hold"))
        graph.connect(from: .init(node: reset, port: "pressed"), to: .init(node: toggle, port: "turnOff"))
        graph.connect(from: .init(node: device, port: "roll"), to: .init(node: toggle, port: "drag"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0.01)
        runtime.setDevice("motion.roll", .number(-35)); runtime.tick(dt: 0.1)
        #expect(output(runtime, toggle, "value") == -25)
        #expect(output(runtime, toggle, "progress") == 0.35)
        runtime.send(.keyUp("a")); runtime.tick(dt: 0.01)
        #expect(runtime.settle(within: 3))
        #expect(output(runtime, toggle, "value") == -90)
        runtime.send(.keyDown("b")); runtime.tick(dt: 0.01)
        #expect(runtime.settle(within: 3))
        #expect(output(runtime, toggle, "value") == 10)
    }

    @Test func springUsesExplicitReleaseVelocity() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let spring = graph.add(PatchNode(kind: "spring", inputs: [
            "useReleaseVelocity": .bool(true), "releaseVelocity": .number(100),
        ]))
        graph.connect(from: PortRef(node: key, port: "down"), to: PortRef(node: spring, port: "hold"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0.01)
        runtime.send(.keyUp("a")); runtime.tick(dt: 0.01)
        #expect(output(runtime, spring, "value") > 0)
        #expect(runtime.settle(within: 3))
        #expect(output(runtime, spring, "value") == 0)
    }

    @Test func releasedMomentumSnapsToProjectedDetent() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let motion = graph.add(PatchNode(kind: "momentum", inputs: [
            "initial": .number(40), "releaseVelocity": .number(150),
            "detents": .array([.number(0), .number(100)]),
        ]))
        graph.connect(from: PortRef(node: key, port: "down"), to: PortRef(node: motion, port: "hold"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0.01)
        runtime.send(.keyUp("a")); runtime.tick(dt: 0.01)
        #expect(runtime.settle(within: 3))
        #expect(output(runtime, motion, "value") == 100)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func detentProjectionAndRubberBoundaries() {
        var graph = Graph()
        let snap = graph.add(PatchNode(kind: "detentSnap", inputs: ["value": .number(40), "velocity": .number(150), "projection": .number(0.2), "points": .array([.number(0), .number(100)])]))
        let band = graph.add(PatchNode(kind: "rubberBand", inputs: ["value": .number(150), "minimum": .number(0), "maximum": .number(100), "dimension": .number(100)]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(output(runtime, snap, "target") == 100)
        let value = output(runtime, band, "value")
        #expect(value > 100 && value < 150)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func velocityAndSmoothingHandleZeroTimeAndReversal() {
        var graph = Graph()
        let device = graph.add(PatchNode(kind: "deviceMotion"))
        let velocity = graph.add(PatchNode(kind: "motionVelocity"))
        let smooth = graph.add(PatchNode(kind: "smoothValue", inputs: ["time": .number(0.1)]))
        graph.connect(from: PortRef(node: device, port: "roll"), to: PortRef(node: velocity, port: "value"))
        graph.connect(from: PortRef(node: device, port: "roll"), to: PortRef(node: smooth, port: "value"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.setDevice("motion.roll", .number(10)); runtime.tick(dt: 0)
        #expect(output(runtime, velocity, "velocity") == 0)
        #expect(output(runtime, smooth, "value") == 0)
        runtime.tick(dt: 0.1)
        #expect(output(runtime, smooth, "value") > 0)
        runtime.setDevice("motion.roll", .number(-10)); runtime.tick(dt: 0.1)
        #expect(output(runtime, velocity, "velocity") < 0)
        #expect(runtime.settle(within: 2))
        #expect(output(runtime, smooth, "value") == -10)
        #expect(!runtime.needsAnotherFrame)
    }
}
