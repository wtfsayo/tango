import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Expected numbers come from Origami's own code compiled as C++ with clang's defaults:
/// `BezierCurve` (foundation/bezier_functions.h), `easeLinear` (foundation/easing_functions.h),
/// `epsilonRound` (utils/math.h) and the two `evaluate` loops of Engine/builtins/bezier_curve.cpp,
/// run frame by frame at 60 frames a second with the runtime's clock (`time += dt`, then evaluate).
@Suite struct OrigamiBezierTests {
    private static let frame = 1.0 / 60
    private static let handle = Double(Float(0.17))

    private func curve(_ progress: Double, _ handles: [Double] = [OrigamiBezierTests.handle, OrigamiBezierTests.handle, 0, 1]) throws -> [Value] {
        let evaluate = try #require(PatchRegistry.standard.definition("origamiCubicBezier")?.evaluateLoop)
        var context = LoopContext(inputs: ([progress] + handles).map { [.number($0)] }, outputs: [], state: nil,
                                  dt: 0, time: 0, valueType: .number)
        evaluate(&context)
        return try #require(context.outputs.first)
    }

    private func point(_ x: Double, _ y: Double) -> Value { .point(Point2(x: x, y: y)) }

    @Test func curveSearchesXAndRoundsAsOrigamiDoes() throws {
        // Default handles (0.17f, 0.17f, 0, 1): 0 and 1 land a millionth inside the ends,
        // outside 0…1 Progress clamps while 2D Progress extrapolates.
        #expect(try curve(0) == [.number(9.7275501615385052e-07), point(0, 0)])
        #expect(try curve(0.25) == [.number(0.6752722031975581), point(0.087343750754371285, 0.22796875075437129)])
        #expect(try curve(0.5) == [.number(0.8985630016900028), point(0.18875000067055225, 0.56375000067055225)])
        #expect(try curve(1) == [.number(0.99999999999985845), point(1, 1)])
        #expect(try curve(0.9999999) == [.number(0.99999999999985845), point(0.99999970000003524, 0.99999999999997513)])
        #expect(try curve(-0.5) == [.number(0), point(-0.69875000603497028, 0.42624999396502972)])
        #expect(try curve(2) == [.number(1), point(9.0200000107288361, -2.9799999892711639)])
        // CSS's cubic-bezier(0.4, 0, 0.2, 1), an overshoot, and handles past 0…1 that fold X.
        #expect(try curve(0.3, [0.4, 0, 0.2, 1]) == [.number(0.36729399162143128), point(0.24119999999999997, 0.21599999999999997)])
        #expect(try curve(0.6, [0.34, 1.56, 0.64, 1]) == [.number(1.0965748030928268), point(0.59040000000000004, 1.09728)])
        #expect(try curve(0.5, [1.5, 0, -0.5, 1]) == [.number(0.5), point(0.5, 0.5)])
    }

    @Test func curveFusesEachSumIntoTheProductAfterIt() throws {
        // Rounding `3(1−t)t²·y2` before adding it gives 1.0978446051992246, one ULP higher.
        #expect(try curve(0.5, [0.17, 0.17, 0, 1.5]) == [.number(1.0978446051992243), point(0.18875, 0.75124999999999997)])
    }

    @Test func curveStopsWhereOrigamisSearchWouldNeverEnd() throws {
        // Two neighbouring parameters straddle Progress by more than a millionth: Origami's
        // loop spins on that fixed point. The search stops there with its height.
        #expect(try curve(0.5, [1e12, 0.25, -1e12, 0.75]) == [.number(0.99999999999987488), point(0.125, 0.5)])
    }

    @Test func curveReadsNotANumberAsOrigamiDoes() throws {
        // A comparison with NaN is false: the search ends at once on the middle of the curve.
        let nanProgress = try curve(.nan)
        #expect(nanProgress[0] == .number(0.56375000067055225))
        #expect(nanProgress[1].pointValue.x.isNaN && nanProgress[1].pointValue.y.isNaN)
        let nanHandle = try curve(0.5, [.nan, Self.handle, 0, 1])
        #expect(nanHandle[0] == .number(0.56375000067055225))
        #expect(nanHandle[1].pointValue.x.isNaN && nanHandle[1].pointValue.y == 0.56375000067055225)
    }

    @Test func curveLoopsRepeatShorterInputsAndReadAnEmptyLoopAsZero() throws {
        var graph = Graph()
        let progress = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0.25), "value1": .number(0.5), "value2": .number(0.75)]))
        let ends = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(1), "value1": .number(1.5)], inputCount: 2))
        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        let looped = graph.add(PatchNode(kind: "origamiCubicBezier"))
        let single = graph.add(PatchNode(kind: "origamiCubicBezier"))
        graph.connect(from: .init(node: progress, port: "loop"), to: .init(node: looped, port: "progress"))
        graph.connect(from: .init(node: ends, port: "loop"), to: .init(node: looped, port: "y2"))
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: single, port: "progress"))
        let runtime = Runtime(document: try Document.decode(from: Document(graph: graph).encoded()))
        runtime.tick(dt: Self.frame)
        #expect(runtime.outputValues(.init(node: looped, port: "progress"))
                == [.number(0.6752722031975581), .number(1.0978446053959503), .number(0.97963679617616883)])
        #expect(runtime.outputValues(.init(node: looped, port: "point"))
                == [point(0.087343750754371285, 0.22796875075437129), point(0.18875000067055225, 0.75125000067055225),
                    point(0.4457812502514571, 0.8676562502514571)])
        // Origami runs a patch at least once: an empty loop is one row that reads 0.
        #expect(runtime.outputValues(.init(node: single, port: "progress")) == [.number(9.7275501615385052e-07)])
        #expect(runtime.outputValues(.init(node: single, port: "point")) == [point(0, 0)])
    }

    // MARK: Cubic Bezier Animation

    /// One Cubic Bezier Animation run by the runtime, its literals edited between frames.
    private struct Animation {
        let runtime: Runtime
        var document: Document
        let id: NodeID

        init(_ inputs: [String: Value]) throws {
            let node = PatchNode(kind: "origamiCubicBezierAnimation", inputs: inputs)
            id = node.id
            document = try Document.decode(from: Document(graph: Graph(nodes: [node])).encoded())
            runtime = Runtime(document: document)
        }

        mutating func set(_ port: String, _ value: Value) {
            document.graph.update(id) { $0.inputs[port] = value }
            runtime.update(document: document)
        }

        /// Ticks `frames` frames and returns the last one's outputs and whether it asked for more.
        @discardableResult
        func tick(_ frames: Int = 1) -> (value: Value?, path: Value?, active: Bool) {
            var active = false
            for _ in 0..<frames { active = runtime.tick(dt: OrigamiBezierTests.frame) }
            return (runtime.outputValue(.init(node: id, port: "value")), runtime.outputValue(.init(node: id, port: "path")), active)
        }
    }

    @Test func animationJumpsFirstThenEasesOverItsDurationAndStops() throws {
        var animation = try Animation(["value": .number(0)])
        let first = animation.tick()
        #expect(first.value == .number(0) && first.path == point(0, 0))
        animation.set("value", .number(1))
        // The frame the number changes starts the ease at percent 0, a millionth along.
        let start = animation.tick()
        #expect(start.value == .number(9.7275501615385052e-07) && start.path == point(0, 0) && start.active)
        let next = animation.tick()
        #expect(next.value == .number(0.067743284614972366) && next.path == point(0.019588397196019763, 0.024579716640464207))
        let middle = animation.tick(11)
        #expect(middle.value == .number(0.8985630016900028) && middle.path == point(0.1887500006705522, 0.56375000067055214))
        let last = animation.tick(12)
        #expect(last.value == .number(0.99999999999985845) && last.path == point(0.99999999999999967, 1) && last.active)
        let done = animation.tick()
        #expect(done.value == .number(1) && done.path == point(1, 1) && !done.active)
    }

    @Test func animationInterruptedMidwayStartsAgainFromWhereItIs() throws {
        var animation = try Animation(["value": .number(10), "duration": .number(0.25)])
        animation.tick()
        animation.set("value", .number(110))
        #expect(animation.tick().value == .number(10.000097275501615))
        // Rounding the product before adding the start gives 24.395941999278882.
        #expect(animation.tick().value == .number(24.395941999278879))
        let before = animation.tick(4)
        #expect(before.value == .number(87.777626635805703) && before.path == point(21.259259338732118, 43.481481560954329))
        animation.set("value", .number(-40))
        let turn = animation.tick()
        #expect(turn.value == .number(87.777502339478445) && turn.path == point(87.777626635805703, 87.777626635805703))
        let after = animation.tick()
        #expect(after.value == .number(69.38283361725999) && after.path == point(83.955277207805807, 82.365155631893558))
        let last = animation.tick(14)
        #expect(last.value == .number(-39.99999999998191) && last.path == point(-39.999999999999957, -40))
        let done = animation.tick()
        #expect(done.value == .number(-40) && done.path == point(-40, -40) && !done.active)
    }

    @Test func animationRestartsWhenItsDurationOrCurveChanges() throws {
        var animation = try Animation(["value": .number(0), "duration": .number(0.5), "x1": .number(0.4), "y1": .number(0),
                                       "x2": .number(0.2), "y2": .number(1)])
        animation.tick()
        animation.set("value", .number(1))
        #expect(animation.tick().value == .number(6.8212080948926168e-13))
        let moving = animation.tick(2)
        #expect(moving.value == .number(0.010640597829272777) && moving.path == point(0.07247407407407408, 0.01274074074074074))
        animation.set("duration", .number(0.1))
        let restarted = animation.tick()
        #expect(restarted.value == .number(0.01064059782994764) && restarted.path == point(0.010640597829272777, 0.010640597829272777))
        #expect(animation.tick().value == .number(0.094839342950292602))
        let last = animation.tick(5)
        #expect(last.value == .number(0.99999999999983136) && last.path == point(0.99999999999999978, 1) && last.active)
        let done = animation.tick()
        #expect(done.value == .number(1) && !done.active)
    }

    @Test func animationLoopRestartsEveryMovingRowWhenAnyInputChangesAndANewRowJumps() throws {
        var graph = Graph()
        let numbers = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(0)], inputCount: 2))
        let animation = graph.add(PatchNode(kind: "origamiCubicBezierAnimation"))
        graph.connect(from: .init(node: numbers, port: "loop"), to: .init(node: animation, port: "value"))
        var document = try Document.decode(from: Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        func edit(_ change: (inout PatchNode) -> Void) {
            document.graph.update(numbers, change)
            runtime.update(document: document)
        }
        func tick(_ frames: Int = 1) -> (values: [Value], paths: [Value]) {
            for _ in 0..<frames { runtime.tick(dt: Self.frame) }
            return (runtime.outputValues(.init(node: animation, port: "value")), runtime.outputValues(.init(node: animation, port: "path")))
        }
        #expect(tick().values == [.number(0), .number(0)])
        edit { $0.inputs["value0"] = .number(1); $0.inputs["value1"] = .number(1) }
        #expect(tick().values == [.number(9.7275501615385052e-07), .number(9.7275501615385052e-07)])
        #expect(tick(2).values == [.number(0.21077960985962879), .number(0.21077960985962879)])
        // Only the second row's number changes; the first row starts again from where it is too.
        edit { $0.inputs["value1"] = .number(2) }
        let restart = tick()
        #expect(restart.values == [.number(0.21078037757772214), .number(0.21078135033273832)])
        #expect(restart.paths == [point(0.21077960985962879, 0.21077960985962879), point(0.21077960985962879, 0.21077960985962879)])
        let moving = tick()
        #expect(moving.values == [.number(0.26424399137284749), .number(0.33198727598781985)])
        #expect(moving.paths == [point(0.22623917233689605, 0.23017842341615571), point(0.24582756953291582, 0.2547581400566199)])
        // A third row jumps to its number; the longer loop is a change that restarts the others.
        edit { $0.inputCount = 3; $0.inputs["value2"] = .number(5) }
        let grown = tick()
        #expect(grown.values == [.number(0.26424470708319553), .number(0.33198889855556413), .number(5)])
        #expect(grown.paths[2] == point(5, 5))
        let after = tick()
        #expect(after.values == [.number(0.31408652007245275), .number(0.44498393669197234), .number(5)])
        #expect(after.paths == [point(0.27865627230919432, 0.28232866558142183), point(0.36466097175378531, 0.37298655609672809), point(5, 5)])
    }
}
