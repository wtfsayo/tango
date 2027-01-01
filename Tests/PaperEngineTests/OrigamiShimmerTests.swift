import Testing
import PaperModel
@testable import PaperEngine

/// Shimmer Animation and Shimmer timing from Origami's engine: a frame-counted sweep that
/// finishes its current pass, a Pop Animation fade for the base, and the source's edge cases.
@Suite struct OrigamiShimmerTests {
    struct Driver {
        let definition: PatchDefinition
        var outputs: [Value]
        var state: (any Sendable)?
        var last: [Value]?
        var wants = false
        var time = 0.0

        init() throws {
            definition = try #require(StandardPatches.origamiPresentation.first { $0.kind == "shimmerProgress" })
            let ports = PatchRegistry.standard.ports(for: PatchNode(kind: "shimmerProgress"))
            outputs = ports.outputs.map(\.defaultValue)
        }

        @discardableResult
        mutating func frame(_ inputs: [Value], dt: Double = 1.0 / 60.0) -> [Value] {
            time += dt
            defer { last = inputs }
            guard last == nil || wants || inputs.contains(where: \.pulseValue) || last! != inputs else { return outputs }
            var context = EvalContext(inputs: inputs, outputs: outputs, state: state, dt: dt, time: time, valueType: .number)
            definition.evaluate(&context)
            outputs = context.outputs
            state = context.state
            wants = context.wantsNextFrame
            return outputs
        }
    }

    private func inputs(_ shimmer: Bool, speed: Double = 400, width: Double = 380, length: Double = 0.5) -> [Value] {
        [.bool(shimmer), .number(speed), .number(width), .number(length)]
    }

    @Test func idleIsSolidBlackWithTheBandOffTheLeftEdge() throws {
        var driver = try Driver()
        let out = driver.frame(inputs(false), dt: 0)
        #expect(out[0] == .number(0))
        #expect(out[1] == .bool(false))
        #expect(out[2] == .color(ColorValue(white: 0, alpha: 1)))
        #expect(out[3] == .number(190))
    }

    @Test func firstFrameTakesTheFadeImmediately() throws {
        var driver = try Driver()
        let out = driver.frame(inputs(true), dt: 1.0 / 60.0)
        #expect(abs(out[0].numberValue - 1.0 / 57.0) < 1e-12)
        #expect(out[1] == .bool(true))
        #expect(out[2] == .color(ColorValue(white: 0, alpha: 0.5)))
    }

    /// Rate follows the switch in the same frame (the Component_Shimmer reference puts Up Slope
    /// at -360, one step from -380, on the frame the tap turns Shimmer on).
    @Test func sweepAdvancesOncePerFrameAndWrapsAfter57Frames() throws {
        var driver = try Driver()
        driver.frame(inputs(false))
        let turnedOn = driver.frame(inputs(true))
        let rate = 1.0 / 57.0
        #expect(abs(turnedOn[0].numberValue - rate) < 1e-12 && turnedOn[1] == .bool(true))
        for frame in 2...56 {
            let out = driver.frame(inputs(true))
            #expect(abs(out[0].numberValue - Double(frame) * rate) < 1e-9, "frame \(frame)")
        }
        let wrapped = driver.frame(inputs(true))
        #expect(wrapped[0] == .number(0))
        #expect(wrapped[1] == .bool(true))
    }

    @Test func turningOffFinishesTheCurrentSweepThenStops() throws {
        var driver = try Driver()
        driver.frame(inputs(false))
        driver.frame(inputs(true))
        for _ in 0..<10 { driver.frame(inputs(true)) }
        let off = driver.frame(inputs(false))
        #expect(off[1] == .bool(true))
        var wrapped = false
        for _ in 0..<60 {
            let out = driver.frame(inputs(false))
            #expect(out[1] == .bool(true))
            if out[0] == .number(0) {
                wrapped = true
                break
            }
        }
        #expect(wrapped)
        // And reads Greater Than across a backwards edge, so the stop lands the frame after the
        // wrap, and the base starts back toward opaque on that frame.
        let wrapAlpha = driver.outputs[2].colorValue.alpha
        let stopped = driver.frame(inputs(false))
        #expect(stopped[0] == .number(0))
        #expect(stopped[1] == .bool(false))
        #expect(stopped[2].colorValue.alpha > wrapAlpha)
        while driver.wants { driver.frame(inputs(false)) }
        #expect(driver.outputs[2].colorValue.alpha == 1)
    }

    @Test func baseFadeSpringsPastItsEndsAndSettles() throws {
        var driver = try Driver()
        driver.frame(inputs(false))
        driver.frame(inputs(true))
        var minimum = 1.0
        for _ in 0..<100 {
            let out = driver.frame(inputs(true))
            minimum = min(minimum, out[2].colorValue.alpha)
        }
        #expect(minimum < 0.5)
        #expect(abs(driver.outputs[2].colorValue.alpha - 0.5) < 1e-6)
    }

    @Test func zeroSpeedDimsButNeverFinishesTheSweep() throws {
        var driver = try Driver()
        driver.frame(inputs(false, speed: 0))
        let on = driver.frame(inputs(true, speed: 0))
        #expect(on[1] == .bool(true))
        for _ in 0..<100 {
            let out = driver.frame(inputs(false, speed: 0))
            #expect(out[0] == .number(0))
            #expect(out[1] == .bool(true))
        }
        #expect(abs(driver.outputs[2].colorValue.alpha - 0.5) < 1e-6)
        #expect(driver.wants)
    }

    @Test func negativeSpeedRunsLeftAndNeverStops() throws {
        var driver = try Driver()
        driver.frame(inputs(false, speed: -400))
        driver.frame(inputs(true, speed: -400))
        var progress = 0.0
        for _ in 0..<5 {
            let out = driver.frame(inputs(false, speed: -400))
            #expect(out[1] == .bool(true))
            progress = out[0].numberValue
        }
        #expect(progress < 0)
    }

    @Test func veryShortSweepStaysAtTheStartAndStopsOnTheOffFrame() throws {
        var driver = try Driver()
        driver.frame(inputs(false, speed: 4000, width: 10))
        driver.frame(inputs(true, speed: 4000, width: 10))
        let whileOn = driver.frame(inputs(true, speed: 4000, width: 10))
        #expect(whileOn[0] == .number(0) && whileOn[1] == .bool(true))
        let off = driver.frame(inputs(false, speed: 4000, width: 10))
        #expect(off[0] == .number(0) && off[1] == .bool(false))
    }

    @Test func changingLengthAndSpeedMidSweepCarriesOnFromTheCurrentPosition() throws {
        var driver = try Driver()
        driver.frame(inputs(false))
        driver.frame(inputs(true))
        let first = driver.frame(inputs(true))[0].numberValue
        let changed = driver.frame(inputs(true, speed: 800, width: 380, length: 0.25))
        #expect(changed[3] == .number(95))
        let expected = first + 1.0 / (60.0 * (380.0 / 800.0))
        #expect(abs(changed[0].numberValue - expected) < 1e-9)
    }
}
