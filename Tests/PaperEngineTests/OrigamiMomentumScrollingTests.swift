import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Expected numbers come from `MomentumScrollingPatch::evaluate` (Engine/builtins/MomentumScrollingPatch.cpp)
/// compiled as C++ with clang's defaults (`-O2`, `-ffp-contract=on`, arm64), its engine context
/// replaced by plain loops: an empty loop reads as 0 and off, and the loop count is the longest
/// input's, one at least. Frames are 1/60 s unless a test says otherwise.
@Suite struct OrigamiMomentumScrollingTests {
    fileprivate static let frame = 1.0 / 60

    /// The patch's whole-loop evaluation, fed one frame at a time, as Origami schedules it.
    private struct Engine {
        let evaluate: @Sendable (inout LoopContext) -> Void
        var state: (any Sendable)?
        var outputs: [[Value]] = []
        private(set) var running = false
        var rows: [OrigamiMomentumScroller] { state as? [OrigamiMomentumScroller] ?? [] }

        init() throws {
            evaluate = try #require(PatchRegistry.standard.definition("origamiMomentumScrolling")?.evaluateLoop)
        }

        @discardableResult
        mutating func run(_ inputs: [[Value]], dt: Double = OrigamiMomentumScrollingTests.frame) -> [Double] {
            var context = LoopContext(inputs: inputs, outputs: outputs, state: state, dt: dt, time: 0, valueType: .number)
            evaluate(&context)
            state = context.state
            outputs = context.outputs
            running = context.wantsNextFrame
            return outputs.map { $0[0].numberValue }
        }

        /// Evaluates until nothing asks for another frame: how many evaluations that took, and the last output.
        mutating func settle(_ inputs: [[Value]]) -> (frames: Int, value: Double) {
            var frames = 0
            repeat {
                run(inputs)
                frames += 1
            } while running && frames < 100_000
            return (frames, outputs[0][0].numberValue)
        }
    }

    /// One row's inputs in declaration order: Sample Value, Value, Scrolling Friction, Rubber Band
    /// Friction, Start Boundary, End Boundary, Rubber Band Tension, Stick To Boundaries.
    private func row(sample: Bool = false, _ value: Double, start: Double, end: Double, stick: Bool = false,
                     friction: Double = 4, tension: Double = 100) -> [[Value]] {
        [[.bool(sample)], [.number(value)], [.number(friction)], [.number(8)], [.number(start)], [.number(end)],
         [.number(tension)], [.bool(stick)]]
    }

    @Test func definitionIsOrigamisBuiltinNotTangosMomentum() throws {
        let definition = try #require(PatchRegistry.standard.definition("origamiMomentumScrolling"))
        #expect(definition.name == "Momentum Scrolling Engine")
        #expect(definition.inputs.map(\.id) == ["sample", "value", "scrollingFriction", "rubberBandFriction", "start", "end", "tension", "stick"])
        #expect(definition.inputs.map(\.defaultValue) == [.bool(false), .number(0), .number(4), .number(8), .number(-1), .number(-1), .number(100), .bool(false)])
        #expect(definition.outputs.map(\.id) == ["value"])
        #expect(PatchRegistry.standard.definition("momentum")?.name == "Momentum")
    }

    @Test func flingMeasuresItsSpeedThenCoastsUnderScrollingFriction() throws {
        var engine = try Engine()
        // The first frame starts at End Boundary and, not sampling, asks for nothing more.
        #expect(engine.run(row(-40, start: -1000, end: 0)) == [0])
        #expect(!engine.running)
        // Touching down stops; the next frame takes the speed; later ones average half and half.
        for value in [-10.0, -30, -60, -100] {
            #expect(engine.run(row(sample: true, value, start: -1000, end: 0)) == [value])
            #expect(engine.running)
        }
        #expect(engine.rows.first?.velocity == -1950)
        let coast = row(-100, start: -1000, end: 0)
        let expected = [-131.56771846814399, -161.09129160442336, -188.70308659723662,
                        -214.52689929110994, -238.67850921802059, -261.26619868805915]
        for value in expected { #expect(engine.run(coast) == [value]) }
        // It stops about velocity ÷ friction past the release, still inside the range, not snapped.
        let rest = engine.settle(coast)
        #expect(rest.frames == 245 && rest.value == -587.49997543419545)
    }

    @Test func eachFrameMeasuresAndIntegratesWithItsOwnTime() throws {
        var engine = try Engine()
        engine.run(row(0, start: -1000, end: 0))
        #expect(engine.run(row(sample: true, -5, start: -1000, end: 0), dt: 1.0 / 120) == [-5])
        #expect(engine.run(row(sample: true, -20, start: -1000, end: 0), dt: 1.0 / 30) == [-20])
        #expect(engine.run(row(sample: true, -22, start: -1000, end: 0), dt: 1.0 / 240) == [-22])
        #expect(engine.rows.first?.velocity == -465)
        let coast = row(-22, start: -1000, end: 0)
        #expect(engine.run(coast) == [-29.527686711634335])
        #expect(engine.run(coast, dt: 1.0 / 20) == [-49.461726754722676])
        #expect(engine.run(coast, dt: 0.1) == [-79.346045470207002])
    }

    @Test func touchingDownStopsACoastAndATapDoesNotFling() throws {
        var engine = try Engine()
        engine.run(row(0, start: -1000, end: 0))
        for value in [-10.0, -30, -60, -100] { engine.run(row(sample: true, value, start: -1000, end: 0)) }
        for _ in 0..<3 { engine.run(row(-100, start: -1000, end: 0)) }
        #expect(engine.outputs == [[.number(-188.70308659723662)]])
        // A finger lands elsewhere: the output jumps to it and the old speed is gone.
        #expect(engine.run(row(sample: true, -180, start: -1000, end: 0)) == [-180])
        #expect(engine.run(row(-180, start: -1000, end: 0)) == [-180])
        #expect(!engine.running)
        // A new drag measures only its own movement.
        engine.run(row(sample: true, -180, start: -1000, end: 0))
        engine.run(row(sample: true, -190, start: -1000, end: 0))
        engine.run(row(sample: true, -195, start: -1000, end: 0))
        #expect(engine.rows.first?.velocity == -450)
        #expect(engine.run(row(-195, start: -1000, end: 0)) == [-202.28485810803326])
    }

    @Test func rubberBandLetsGoInsideTheRangeWithoutStick() throws {
        var engine = try Engine()
        engine.run(row(0, start: -500, end: 0))
        // Sampling never resists past a boundary.
        for value in [0.0, 20, 50] { #expect(engine.run(row(sample: true, value, start: -500, end: 0)) == [value]) }
        let release = row(50, start: -500, end: 0)
        // The release frame coasts with Scrolling Friction; the spring takes over from the next.
        var outputs: [Double] = []
        for _ in 0..<19 { outputs += engine.run(release) }
        #expect(outputs[0] == 74.28286036011076 && outputs[5] == 131.52600508234073 && outputs[6] == 130.1683243137239)
        #expect(outputs[17] == 9.317133869694679 && outputs[18] == -0.71548878440116048)
        // Back inside, the spring lets go and it coasts on toward Start with Scrolling Friction.
        #expect(engine.run(release) == [-9.7930954951184876])
        let rest = engine.settle(release)
        #expect(rest.frames == 232 && rest.value == -140.90086619223021)
    }

    @Test func stickKeepsTheSpringAndShowsTheBoundaryOneEvaluationLater() throws {
        var engine = try Engine()
        engine.run(row(0, start: -500, end: 0, stick: true))
        for value in [0.0, 20, 50] { engine.run(row(sample: true, value, start: -500, end: 0, stick: true)) }
        let release = row(50, start: -500, end: 0, stick: true)
        for _ in 0..<19 { engine.run(release) }
        #expect(engine.outputs == [[.number(-0.71548878440116048)]])
        // Inside the range, it stays on the End spring.
        #expect(engine.run(release) == [-9.4981908930722057])
        #expect(engine.run(release) == [-16.95434478164044])
        // The settling frame shows where it stopped; the stored position is the boundary.
        let rest = engine.settle(release)
        #expect(rest.frames == 236 && rest.value == 9.0351353156519795e-06)
        #expect(!engine.running)
        #expect(engine.rows.first?.value == 0)
        // Any input change evaluates again, and now it is exactly on the boundary.
        #expect(engine.run(row(50, start: -500, end: 0, stick: true, friction: 5)) == [0])
        #expect(!engine.running)
    }

    @Test func crossedBoundariesSpringToTheEndAndNeverSettle() throws {
        var engine = try Engine()
        #expect(engine.run(row(0, start: 10, end: -10)) == [-10])
        #expect(engine.run(row(sample: true, 0, start: 10, end: -10)) == [0])
        let release = row(0, start: 10, end: -10)
        #expect(engine.run(release) == [0])
        #expect(engine.run(release) == [-0.11743175945816504])
        for _ in 0..<12 { engine.run(release) }
        #expect(engine.outputs == [[.number(-10.092746319718525)]])
        // Past End only Start holds, so its spring throws it back above End, over and over.
        let below = try #require(engine.rows.first)
        #expect(below.bouncingStart && below.target == 10)
        for _ in 0..<(6000 - 15) { engine.run(release) }
        #expect(engine.outputs == [[.number(-9.9676954383522851)]])
        #expect(engine.running)
    }

    @Test func defaultBoundariesStartAndSpringBackToMinusOne() throws {
        var engine = try Engine()
        let defaults = try #require(PatchRegistry.standard.definition("origamiMomentumScrolling")).inputs.map { [$0.defaultValue!] }
        #expect(engine.run(defaults) == [-1])
        var sampling = defaults
        sampling[0] = [.bool(true)]
        engine.run(sampling)
        sampling[1] = [.number(3)]
        #expect(engine.run(sampling) == [3])
        var released = defaults
        released[1] = [.number(3)]
        #expect(engine.run(released) == [5.9139432432132919])
        let rest = engine.settle(released)
        #expect(rest.frames == 223 && rest.value == -1.0000010358557516)
    }

    @Test func notANumberValueReadsAsZero() throws {
        var engine = try Engine()
        #expect(engine.run(row(.nan, start: -100, end: 0)) == [0])
        #expect(engine.run(row(sample: true, .nan, start: -100, end: 0)) == [0])
        #expect(engine.run(row(sample: true, .nan, start: -100, end: 0)) == [0])
        #expect(engine.rows.first?.velocity == 0)
    }

    @Test func loopRowsKeepTheirOwnStateAndANewRowStartsAtItsEnd() throws {
        var engine = try Engine()
        var inputs: [[Value]] = [[.bool(true), .bool(false)], [.number(-10), .number(-20), .number(-30)], [.number(4)], [.number(8)],
                                 [.number(-100)], [.number(0), .number(5)], [.number(100)], [.bool(false)]]
        #expect(engine.run(inputs) == [0, 5, 0])
        #expect(engine.running)
        // Shorter loops repeat: rows 0 and 2 sample, row 1 rests on its End.
        #expect(engine.run(inputs) == [-10, 5, -30])
        inputs[1] = [.number(-15), .number(-25), .number(-45)]
        #expect(engine.run(inputs) == [-15, 5, -45])
        inputs[0] = [.bool(false)]
        #expect(engine.run(inputs) == [-19.85657207202215, 5, -59.569716216066446])
        inputs[1] = [.number(-15), .number(-25), .number(-45), .number(-40)]
        #expect(engine.run(inputs) == [-24.398660246834361, 5, -73.195980740503089, 5])
        // A row that leaves the loop forgets its state; coming back, it starts at its End.
        inputs[1] = [.number(-15), .number(-25)]
        #expect(engine.run(inputs) == [-28.646628707267169, 5])
        inputs[1] = [.number(-15), .number(-25), .number(-45)]
        #expect(engine.run(inputs) == [-32.619522967863055, 5, 0])
    }

    @Test func anEmptyLoopIsOneRowThatReadsZero() throws {
        var engine = try Engine()
        let inputs: [[Value]] = [[.bool(true)], [], [.number(4)], [.number(8)], [.number(-100)], [.number(7)], [.number(100)], [.bool(false)]]
        #expect(engine.run(inputs) == [7])
        #expect(engine.run(inputs) == [0])
    }

    // MARK: Where Tango differs

    @Test func aFrameWithNoTimeMeasuresNoSpeed() throws {
        // Tango redraws with a frame of zero seconds; Origami would divide by it.
        var engine = try Engine()
        engine.run(row(0, start: -1000, end: 0))
        engine.run(row(sample: true, -10, start: -1000, end: 0))
        engine.run(row(sample: true, -30, start: -1000, end: 0))
        #expect(engine.run(row(sample: true, -30, start: -1000, end: 0), dt: 0) == [-30])
        engine.run(row(sample: true, -60, start: -1000, end: 0))
        engine.run(row(sample: true, -100, start: -1000, end: 0))
        let coast = row(-100, start: -1000, end: 0)
        #expect(engine.run(coast) == [-131.56771846814399])
        #expect(engine.run(coast, dt: 0) == [-131.56771846814399])
        #expect(engine.run(coast) == [-161.09129160442336])
    }

    @Test func anOverflowRestsWhereItWasInsteadOfRunningOnAsNotANumber() throws {
        // Origami's spring overflows to NaN here and asks for frames forever.
        var engine = try Engine()
        engine.run(row(10, start: -100, end: 0, tension: 1e308))
        engine.run(row(sample: true, 10, start: -100, end: 0, tension: 1e308))
        #expect(engine.run(row(10, start: -100, end: 0, tension: 1e308)) == [10])
        #expect(engine.run(row(10, start: -100, end: 0, tension: 1e308)) == [10])
        #expect(!engine.running)
    }

    // MARK: In the runtime

    @Test func runtimeRunsEveryLoopRowAndStopsWhenSettled() throws {
        var graph = Graph()
        let values = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(-10), "value1": .number(-20), "value2": .number(-30)]))
        let ends = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(5)], inputCount: 2))
        let scroll = graph.add(PatchNode(kind: "origamiMomentumScrolling", inputs: ["start": .number(-100)]))
        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        let single = graph.add(PatchNode(kind: "origamiMomentumScrolling", inputs: ["sample": .bool(true), "end": .number(7)]))
        graph.connect(from: .init(node: values, port: "loop"), to: .init(node: scroll, port: "value"))
        graph.connect(from: .init(node: ends, port: "loop"), to: .init(node: scroll, port: "end"))
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: single, port: "value"))
        var document = try Document.decode(from: Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        func read() -> [Value] { runtime.outputValues(.init(node: scroll, port: "value")) }
        func set(_ node: NodeID, _ change: (inout PatchNode) -> Void) {
            document.graph.update(node, change)
            runtime.update(document: document)
        }
        runtime.tick(dt: Self.frame)
        #expect(read() == [.number(0), .number(5), .number(0)])
        #expect(runtime.outputValues(.init(node: single, port: "value")) == [.number(7)])
        set(scroll) { $0.inputs["sample"] = .bool(true) }
        runtime.tick(dt: Self.frame)
        #expect(read() == [.number(-10), .number(-20), .number(-30)])
        #expect(runtime.outputValues(.init(node: single, port: "value")) == [.number(0)])
        set(values) { $0.inputs = ["value0": .number(-15), "value1": .number(-25), "value2": .number(-45)] }
        runtime.tick(dt: Self.frame)
        set(scroll) { $0.inputs["sample"] = .bool(false) }
        runtime.tick(dt: Self.frame)
        #expect(read() == [.number(-19.85657207202215), .number(-29.85657207202215), .number(-59.569716216066446)])
        set(values) { $0.inputCount = 2 }
        runtime.tick(dt: Self.frame)
        #expect(read() == [.number(-24.398660246834361), .number(-34.398660246834361)])
        set(values) { $0.inputCount = 3 }
        runtime.tick(dt: Self.frame)
        #expect(read() == [.number(-28.646628707267169), .number(-38.646628707267176), .number(0)])
        set(single) { $0.inputs["sample"] = .bool(false) }
        #expect(runtime.settle(within: 10))
        #expect(read() == [.number(-89.999975368126982), .number(-99.999975368126982), .number(0)])
    }
}
