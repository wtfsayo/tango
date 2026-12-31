import Foundation
import PaperModel
import Testing
@testable import PaperEngine

@Suite struct MotionCompositionTests {
    private func runtime(_ doc: PaperModel.Document) -> Runtime {
        var registry = PatchRegistry.standard
        for patch in StandardPatches.motionComposition { registry.register(patch) }
        return Runtime(document: doc, registry: registry)
    }

    private func value(_ runtime: Runtime, _ node: NodeID, _ port: String) -> Value? {
        runtime.outputValue(.init(node: node, port: port))
    }

    @Test func staggerAndSequenceFollowProgressInBothDirections() {
        var doc = PaperModel.Document()
        let stagger = doc.graph.add(PatchNode(kind: "stagger", inputs: ["progress": .number(0), "index": .number(1), "count": .number(3), "delay": .number(0.5)]))
        let sequence = doc.graph.add(PatchNode(kind: "sequence", inputs: ["progress": .number(0), "index": .number(1), "count": .number(3)]))
        let engine = runtime(doc)
        for progress in [0.0, 0.5, 1.0, 0.5, 0.0] {
            doc.graph.update(stagger) { $0.inputs["progress"] = .number(progress) }
            doc.graph.update(sequence) { $0.inputs["progress"] = .number(progress) }
            engine.update(document: doc)
            engine.tick(dt: 0)
            #expect(value(engine, stagger, "progress") == .number(progress == 0.5 ? 0.5 : progress))
            #expect(value(engine, sequence, "progress") == .number(progress == 0.5 ? 0.5 : progress))
            #expect(!engine.needsAnotherFrame)
        }
    }

    @Test func timelineScrubsReversesResetsAndRests() {
        var doc = PaperModel.Document()
        let timeline = doc.graph.add(PatchNode(kind: "timeline", inputs: ["playing": .bool(true), "duration": .number(1)]))
        let reset = doc.graph.add(PatchNode(kind: PatchKind.button))
        doc.graph.connect(from: .init(node: reset, port: "pressed"), to: .init(node: timeline, port: "reset"))
        let engine = runtime(doc)
        engine.tick(dt: 0.25)
        #expect(value(engine, timeline, "progress") == .number(0.25))
        doc.graph.update(timeline) { $0.inputs["speed"] = .number(-1) }
        engine.update(document: doc)
        engine.tick(dt: 0.25)
        #expect(value(engine, timeline, "progress") == .number(0))
        #expect(value(engine, timeline, "ended") == .pulse(true))
        engine.tick(dt: 0)
        #expect(value(engine, timeline, "ended") == .pulse(false))
        #expect(!engine.needsAnotherFrame)
        doc.graph.update(timeline) { $0.inputs["scrubbing"] = .bool(true); $0.inputs["seek"] = .number(0.75) }
        engine.update(document: doc)
        engine.tick(dt: 0)
        #expect(value(engine, timeline, "progress") == .number(0.75))
        #expect(!engine.needsAnotherFrame)
        engine.press(control: reset)
        engine.tick(dt: 0)
        #expect(value(engine, timeline, "progress") == .number(0))
    }

    @Test func repeatPulsesOnConsecutiveCyclesAndStops() {
        var doc = PaperModel.Document()
        let repeatNode = doc.graph.add(PatchNode(kind: "repeatAnimation", inputs: ["running": .bool(true), "duration": .number(1)]))
        let reset = doc.graph.add(PatchNode(kind: PatchKind.button))
        doc.graph.connect(from: .init(node: reset, port: "pressed"), to: .init(node: repeatNode, port: "reset"))
        let engine = runtime(doc)
        engine.tick(dt: 0.5)
        #expect(value(engine, repeatNode, "progress") == .number(0.5))
        engine.tick(dt: 1)
        #expect(value(engine, repeatNode, "cycle") == .pulse(true))
        engine.tick(dt: 1)
        #expect(value(engine, repeatNode, "cycle") == .pulse(true))
        engine.press(control: reset)
        engine.tick(dt: 0.1)
        #expect(value(engine, repeatNode, "progress") == .number(0))
        #expect(value(engine, repeatNode, "cycle") == .pulse(false))
        doc.graph.update(repeatNode) { $0.inputs["running"] = .bool(false) }
        engine.update(document: doc)
        engine.tick(dt: 0)
        #expect(!engine.needsAnotherFrame)
    }

    @Test func oversizedInputsStayFinite() {
        var doc = PaperModel.Document()
        let path = doc.graph.add(PatchNode(kind: "path2D", inputs: [
            "progress": .number(0.5), "start": .point(Point2(x: 1e308, y: -1e308)),
            "end": .point(Point2(x: -1e308, y: 1e308))
        ]))
        let stagger = doc.graph.add(PatchNode(kind: "stagger", inputs: [
            "progress": .number(0.5), "count": .number(1e308), "index": .number(1e308)
        ]))
        let engine = runtime(doc)
        engine.tick(dt: 0)
        let point = value(engine, path, "position")?.pointValue ?? .zero
        let tangent = value(engine, path, "tangent")?.pointValue ?? .zero
        #expect(point.x.isFinite && point.y.isFinite)
        #expect(tangent.x.isFinite && tangent.y.isFinite)
        #expect(value(engine, stagger, "progress")?.numberValue.isFinite == true)
        #expect(!engine.needsAnotherFrame)
    }

    @Test func bezierAndSharedFramesReachExactEndpoints() {
        var doc = PaperModel.Document()
        let path = doc.graph.add(PatchNode(kind: "path2D", inputs: ["start": .point(Point2(x: 1, y: 2)), "control1": .point(Point2(x: 2, y: 2)), "control2": .point(Point2(x: 5, y: 6)), "end": .point(Point2(x: 5, y: 8))]))
        let geometry = doc.graph.add(PatchNode(kind: "sharedGeometry", inputs: ["fromPosition": .point(Point2(x: 1, y: 2)), "fromSize": .size(Size2(width: 20, height: 40)), "toPosition": .point(Point2(x: 5, y: 8)), "toSize": .size(Size2(width: 60, height: 80))]))
        let engine = runtime(doc)
        for progress in [0.0, 1.0, 0.0] {
            doc.graph.update(path) { $0.inputs["progress"] = .number(progress) }
            doc.graph.update(geometry) { $0.inputs["progress"] = .number(progress) }
            engine.update(document: doc)
            engine.tick(dt: 0)
            let end = progress == 1
            #expect(value(engine, path, "position") == .point(end ? Point2(x: 5, y: 8) : Point2(x: 1, y: 2)))
            #expect(value(engine, path, "tangent") == .point(end ? Point2(x: 0, y: 1) : Point2(x: 1, y: 0)))
            #expect(value(engine, geometry, "position") == .point(end ? Point2(x: 5, y: 8) : Point2(x: 1, y: 2)))
            #expect(value(engine, geometry, "size") == .size(end ? Size2(width: 60, height: 80) : Size2(width: 20, height: 40)))
            #expect(!engine.needsAnotherFrame)
        }
    }
}
