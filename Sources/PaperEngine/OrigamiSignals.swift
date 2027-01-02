import Foundation
import PaperModel

private struct TapWindow: Sendable {
    let multiple: Bool
    var released: Double?
}

private struct RepeatingPulseWindow: Sendable {
    var lastPulseTime = 0.0
}

// SwitchPatch.cpp: simultaneous pulses are exclusive, in port order.
private func prioritySwitch(_ current: Bool, flip: Bool = false, turnOn: Bool, turnOff: Bool) -> Bool {
    if flip { return !current }
    if turnOn { return true }
    if turnOff { return false }
    return current
}

// ProgressPatch::evaluate treats even a nonzero span below epsilon as empty.
private func sourceProgress(_ value: Double, from start: Double, to end: Double) -> Double {
    let span = end - start
    return abs(span) < .ulpOfOne ? 0 : ((value - start) / span).clampedFinite
}

extension LoopContext {
    mutating func sampleWhileOn(type: PortType, project: (Value) -> [Value]) {
        // SampleHoldPatch resizes its retained output, even when a filter returns
        // no values between taps. Sample takes precedence over a simultaneous reset.
        let count = min(1_000, inputs.reduce(1) { max($0, $1.count) })
        outputs.removeLast(max(0, outputs.count - count))
        if outputs.count < count {
            let initial = project(.defaultValue(for: type))
            while outputs.count < count { outputs.append(initial) }
        }
        for row in 0..<count {
            if OrigamiComparison.value(self, 1, row: row, type: .bool).boolValue {
                outputs[row] = project(OrigamiComparison.value(self, 0, row: row, type: type))
            } else if OrigamiComparison.value(self, 2, row: row, type: .pulse).pulseValue {
                outputs[row] = project(.defaultValue(for: type))
            }
        }
    }

    /// OptionPickerPatch.h: one option forwards an entire input, several select one
    /// item per row. Project only after choosing, so every output has the same rows.
    func optionRows(type: PortType, project: (Value) -> [Value]) -> [[Value]] {
        let options = inputs.first ?? []
        let values = inputs.dropFirst()
        guard !values.isEmpty else { return [] }
        func selected(_ index: Int) -> [Value] {
            let slot = min(max(index, 0), values.count - 1)
            return values[values.startIndex + slot]
        }
        if options.count <= 1 {
            let index = options.first.map { OrigamiAnimation.integer($0.numberValue) } ?? 0
            return selected(index).map(project)
        }
        let fallback = Value.defaultValue(for: type)
        return options.enumerated().map { row, option in
            let loop = selected(OrigamiAnimation.integer(option.numberValue))
            return project(loop.isEmpty ? fallback : loop[row % loop.count])
        }
    }
}

private struct PeekPopSignals: Sendable {
    var peek = false
    var release = false
    var pop = false
    var reset = false
}

extension PatchDefinition {
    package static func origamiRandom(unitSample: @escaping @Sendable () -> Double) -> PatchDefinition {
        PatchDefinition(kind: "origamiRandom", name: "Random", category: .math,
            summary: "Samples a random value in the given range when Randomize pulses.",
            inputs: [PortSpec("randomize", "Randomize", .pulse), PortSpec("start", "Start Value", .number), PortSpec("end", "End Value", .number, .number(1))],
            outputs: [PortSpec("value", "Value", .number)]
        ) { ctx in
            guard ctx.pulse(0) else { return }
            let a = ctx.number(1), b = ctx.number(2)
            let t = unitSample()
            let distance = b - a
            let value = distance.isFinite ? a + distance * t : a * (1 - t) + b * t
            ctx.outputs[0] = .number(value.clampedFinite)
        }
    }
}

// Origami compatibility patches (product spec 7.2 and 7.9).
extension StandardPatches {
    // origami.PeekPop.diamond/graph: the published ports (tags 10–14, 20–23) feed
    // two Switches and two Progress → Clip paths, with no delay or feedback.
    private static let origamiPeekPop = PatchDefinition(kind: "origamiPeekPop", name: "Peek Pop", category: .input,
        summary: "Turns pressure into a preview and a deeper press, with progress for each stage.",
        inputs: [
            PortSpec("enablePop", "Enable Pop", .bool, .bool(true)),
            PortSpec("force", "Force", .number),
            PortSpec("reset", "Reset", .bool),
            PortSpec("peekForce", "Peek Force", .number, .number(3)),
            PortSpec("popForce", "Pop Force", .number, .number(6.65)),
        ],
        outputs: [
            PortSpec("peekProgress", "Peek Progress", .number),
            PortSpec("poppedProgress", "Popped Progress", .number),
            PortSpec("peeking", "Peeking", .bool),
            PortSpec("popped", "Popped", .bool),
        ]
    ) { ctx in
        let force = ctx.number(1), reset = ctx.bool(2)
        let peekForce = ctx.number(3), popForce = ctx.number(4)
        // Detect edges *after* the And gates. Enabling Pop under a held press
        // can pop, and releasing Reset at zero force can end a peek.
        let previous = ctx.state(as: PeekPopSignals.self) ?? PeekPopSignals()
        let now = PeekPopSignals(peek: force > peekForce, release: force <= 0 && !reset,
                                 pop: force > popForce && ctx.bool(0), reset: reset)
        let peeking = prioritySwitch(ctx.outputs[2].boolValue, turnOn: now.peek && !previous.peek,
                                     turnOff: now.release && !previous.release)
        let popped = prioritySwitch(ctx.outputs[3].boolValue, turnOn: now.pop && !previous.pop,
                                    turnOff: now.reset && !previous.reset)
        ctx.state = now

        // The stock graph starts Peek at 1, and only Peek passes through Max with its switch.
        ctx.outputs[0] = .number(peeking ? 1 : sourceProgress(force, from: 1, to: peekForce).clampedFinite(0...1))
        ctx.outputs[1] = .number(sourceProgress(force, from: peekForce, to: popForce).clampedFinite(0...1))
        ctx.outputs[2] = .bool(peeking)
        ctx.outputs[3] = .bool(popped)
    }

    static let origamiSignals: [PatchDefinition] = [
        PatchDefinition(kind: "origamiDoubleTap", name: "Tap Sequence", category: .input,
            summary: "Reports one or more taps after the last tap’s delay expires.",
            inputs: [PortSpec("tap", "Tap", .pulse), PortSpec("delay", "Delay", .number, .number(0.3))],
            outputs: [PortSpec("doubleTap", "Double Tap", .pulse), PortSpec("singleTap", "Single Tap", .pulse)]
        ) { ctx in
            var state = ctx.state(as: TapWindow.self)
            // Origami delays the falling edge of Tap, not the rising edge of the second tap.
            if ctx.pulse(0) {
                state = TapWindow(multiple: state != nil)
            } else if state != nil, state?.released == nil {
                state?.released = ctx.time
            }
            let expired = state?.released.map { $0 + max(0, ctx.number(1)) <= ctx.time } ?? false
            ctx.outputs[0] = .pulse(expired && state?.multiple == true)
            ctx.outputs[1] = .pulse(expired && state?.multiple == false)
            ctx.state = expired ? nil : state
            ctx.wantsNextFrame = ctx.state != nil
        },
        PatchDefinition(kind: "origamiLongPress", name: "Delayed Hold", category: .input,
            summary: "Turns on after Down stays on for the delay. Releasing turns it off immediately.",
            inputs: [PortSpec("down", "Down", .bool), PortSpec("delay", "Delay", .number, .number(0.5))],
            outputs: [PortSpec("held", "Long Press", .bool)]
        ) { ctx in
            let start = ctx.state(as: Double.self) ?? ctx.time
            // DelayPatch (When Increasing) consumes the pending rise once it fires.
            // Changing Delay afterward cannot turn a held press off.
            let held = ctx.bool(0) && (ctx.outputs[0].boolValue || start + max(0, ctx.number(1)) <= ctx.time)
            ctx.state = ctx.bool(0) ? start : nil
            ctx.outputs[0] = .bool(held)
            ctx.wantsNextFrame = ctx.bool(0) && !held
        },
        origamiPeekPop,
        PatchDefinition(kind: "origamiSample", name: "Sample While On", category: .state,
            summary: "Tracks the input while Sample is on and holds the last value on release.",
            inputs: [.generic("value", "Value"), PortSpec("sample", "Sample", .bool), PortSpec("reset", "Reset", .pulse)],
            outputs: [.generic("value", "Value")], genericTypes: loopValue + [.array]
        ).wholeLoop { ctx in
            ctx.sampleWhileOn(type: ctx.valueType) { [$0] }
        },
        PatchDefinition(kind: "origamiDelta", name: "Frame Delta", category: .animation,
            summary: "Measures the change since the previous evaluation, in units per frame.",
            inputs: [PortSpec("value", "Value", .number)], outputs: [PortSpec("velocity", "Velocity", .number)]
        ) { ctx in
            let value = ctx.number(0)
            let delta = (value - (ctx.state(as: Double.self) ?? value)).clampedFinite
            ctx.outputs[0] = .number(delta)
            ctx.state = value
            ctx.wantsNextFrame = delta != 0
        },
        PatchDefinition(kind: "origamiSwitch", name: "Priority Switch", category: .state,
            summary: "Handles simultaneous pulses in order: Flip, Turn On, then Turn Off.",
            inputs: [PortSpec("flip", "Flip", .pulse), PortSpec("turnOn", "Turn On", .pulse), PortSpec("turnOff", "Turn Off", .pulse)],
            outputs: [PortSpec("on", "On / Off", .bool)]
        ) { ctx in
            ctx.outputs[0] = .bool(prioritySwitch(ctx.outputs[0].boolValue, flip: ctx.pulse(0),
                                                  turnOn: ctx.pulse(1), turnOff: ctx.pulse(2)))
        },
        PatchDefinition(kind: "origamiOptionSwitch", name: "Priority Option Switch", category: .state,
            summary: "Remembers the selected option. When several inputs pulse together, the first wins.",
            inputs: [PortSpec("set", "Set to", .pulse)],
            outputs: [PortSpec("option", "Option", .number)],
            variableInputs: VariableInputs(standard: 3, range: 2...100)
        ) { ctx in
            for index in ctx.inputs.indices where ctx.pulse(index) {
                ctx.outputs[0] = .number(Double(index))
                break
            }
        },
        PatchDefinition(kind: "origamiOptionPicker", name: "Option Picker", category: .state,
            summary: "Chooses a value by option, keeping the selected loop’s length as Origami does.",
            inputs: [PortSpec("option", "Option", .number), .generic("value", "Value")],
            outputs: [.generic("value", "Value")],
            genericTypes: anyValue + [.array, .pulse, .json],
            variableInputs: VariableInputs(standard: 3, range: 1...100)
        ).wholeLoop { ctx in
            ctx.outputs = ctx.optionRows(type: ctx.valueType) { [$0] }
        },
        PatchDefinition(kind: "origamiHover", name: "Origami Hover", category: .input,
            summary: "Reports the pointer position from the prototype center while over the selected view.",
            inputs: [PortSpec("enabled", "Enable", .bool, .bool(true)),
                     PortSpec(OrigamiLayerTarget.port, "Layer", .text, .text(""))],
            outputs: [PortSpec("hovering", "Hover", .bool), PortSpec("position", "Position", .point)]),
        PatchDefinition(kind: "origamiKeyboard", name: "Origami Keyboard", category: .input,
            summary: "Reports whether each key in a loop is held, matching the exact character.",
            inputs: [PortSpec("key", "Key", .text, .text(" "))],
            outputs: [PortSpec("down", "Down", .bool)]),
        PatchDefinition(kind: "origamiMouse", name: "Mouse", category: .input,
            summary: "Reports which mouse button is held, the pointer position measured from the center of the prototype, and this frame’s scroll.",
            outputs: [
                PortSpec("left", "Left", .bool),
                PortSpec("right", "Right", .bool),
                PortSpec("middle", "Middle", .bool),
                PortSpec("position", "Position", .point),
                PortSpec("scrollVelocity", "Scroll Velocity", .point),
            ]),
        PatchDefinition(kind: "origamiSingleTouch", name: "Single Touch", category: .input,
            summary: "Reports the first active touch relative to the prototype center, or zero when no finger is down.",
            outputs: [PortSpec("down", "Down", .bool), PortSpec("location", "Location", .point)]),
        PatchDefinition(kind: "origamiTwoFinger", name: "Two Finger", category: .input,
            summary: "Reports two fingers anywhere on the screen, or a trackpad pinch, from the moment they touch down.",
            outputs: [
                PortSpec("active", "Active", .bool),
                PortSpec("scale", "Scale", .number, .number(1)),
                PortSpec("rotation", "Rotation", .number),
                PortSpec("x", "Pan X", .number),
                PortSpec("y", "Pan Y", .number),
            ]),
        PatchDefinition(kind: "origamiMouseCursor", name: "Mouse Cursor", category: .device,
            summary: "Sets the pointer cursor when Set pulses.",
            inputs: [PortSpec("cursor", "Cursor", .number, .number(2)), PortSpec("image", "Image", .text),
                     PortSpec("set", "Set", .pulse), PortSpec("size", "Size", .size, .size(Size2(width: 16, height: 16)))]
        ) { ctx in
            if ctx.pulse(2) {
                let index = OrigamiAnimation.integer(ctx.number(0))
                guard (0...19).contains(index) else { return }
                ctx.effects.append(.mouseCursor(index: index, image: ctx.text(1), size: ctx.inputs[3].sizeValue))
            }
        },
        .origamiRandom { Double.random(in: 0..<1) },
        PatchDefinition(kind: "origamiRound", name: "Round", category: .math,
            summary: "Rounds a number to a chosen number of decimal places.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("places", "Places", .number)],
            outputs: [PortSpec("rounded", "Rounded", .number), PortSpec("down", "Rounded Down", .number), PortSpec("up", "Rounded Up", .number)]
        ) { ctx in
            let factor = pow(10.0, Double(OrigamiAnimation.integer(ctx.number(1))))
            let scaled = ctx.number(0) * factor
            ctx.outputs[0] = .number((scaled.rounded() / factor).clampedFinite)
            ctx.outputs[1] = .number((floor(scaled) / factor).clampedFinite)
            ctx.outputs[2] = .number((ceil(scaled) / factor).clampedFinite)
        },
        PatchDefinition(kind: "origamiCombiner", name: "Property Combiner", category: .math,
            summary: "Moves a property toward a target or adds an offset as progress changes.",
            inputs: [PortSpec("progress", "Progress", .number), .generic("value", "Value"),
                     PortSpec("type", "Type", .number), .generic("start", "Start Value"), colorSpacePort],
            outputs: [.generic("value", "Value")], genericTypes: blendable + [.array]
        ) { ctx in
            let progress = ctx.number(0), offset = OrigamiAnimation.integer(ctx.number(2)) == 1
            // Combiner evaluates even at progress 1. Only scalar arithmetic fuses the product.
            if ctx.valueType == .number {
                let start = ctx.number(3), value = ctx.number(1)
                ctx.outputs[0] = .number(start.addingProduct(offset ? value : value - start, progress).clampedFinite)
                return
            }
            func blend(_ start: Double, _ value: Double) -> Double {
                (start + (offset ? value : value - start) * progress).clampedFinite
            }
            if ctx.valueType == .color {
                let space = OrigamiColorSpace(ctx.inputs[4])
                let start = space.sourceComponents(of: ctx.inputs[3].colorValue)
                let value = space.sourceComponents(of: ctx.inputs[1].colorValue)
                let mixed = ScalarMath.components(.color(start), .color(value), blend)
                ctx.outputs[0] = .color(space.color(fromSource: mixed.colorValue))
            } else {
                ctx.outputs[0] = ScalarMath.components(ctx.inputs[3], ctx.inputs[1], blend)
            }
        },
        PatchDefinition(kind: "origamiProgress", name: "Origami Progress", category: .math,
            summary: "Measures progress through a range using Origami’s cutoff for nearly equal endpoints.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("start", "Start Value", .number),
                     PortSpec("end", "End Value", .number, .number(1))],
            outputs: [PortSpec("progress", "Progress", .number)]
        ) { ctx in
            ctx.outputs[0] = .number(sourceProgress(ctx.number(0), from: ctx.number(1), to: ctx.number(2)))
        },
        PatchDefinition(kind: "origamiReverseProgress", name: "Reverse Progress", category: .math,
            summary: "Subtracts progress from one.", inputs: [PortSpec("progress", "Progress", .number)],
            outputs: [PortSpec("progress", "Progress", .number, .number(1))]
        ) { ctx in ctx.outputs[0] = .number((1 - ctx.number(0)).clampedFinite) },
        PatchDefinition(kind: "origamiArctangent", name: "Arctangent", category: .math,
            summary: "Returns the angle of X and Y in degrees.",
            inputs: [PortSpec("y", "Y", .number), PortSpec("x", "X", .number, .number(1))],
            outputs: [PortSpec("angle", "Angle", .number)]
        ) { ctx in ctx.outputs[0] = .number(atan2(ctx.number(0), ctx.number(1)) * 180 / .pi) },
        PatchDefinition(kind: "origamiPulse", name: "Pulse", category: .state,
            summary: "Turns changes in state into events, including a first value that starts on as Origami does.",
            inputs: [PortSpec("value", "On / Off", .bool)],
            outputs: [
                PortSpec("turnedOn", "Turned On", .pulse),
                PortSpec("turnedOff", "Turned Off", .pulse),
            ]
        ) { ctx in
            let previous = ctx.state(as: Bool.self) ?? false
            let current = ctx.bool(0)
            ctx.outputs[0] = .pulse(!previous && current)
            ctx.outputs[1] = .pulse(previous && !current)
            ctx.state = current
        },
        PatchDefinition(kind: "origamiPulseOnChange", name: "Pulse on Change", category: .state,
            summary: "Pulses when its value changes after the first evaluation.",
            inputs: [.generic("value", "Value")], outputs: [PortSpec("changed", "Changed", .pulse)],
            genericTypes: loopValue + [.array]
        ) { ctx in
            if let previous = ctx.state(as: Value.self), previous != ctx.inputs[0] { ctx.outputs[0] = .pulse(true) }
            ctx.state = ctx.inputs[0]
        },
        PatchDefinition(kind: "origamiCurve", name: "Curve", category: .animation,
            summary: "Applies an Origami easing curve to progress.",
            inputs: [PortSpec("progress", "Progress", .number), PortSpec("curve", "Curve", .number)],
            outputs: [PortSpec("progress", "Progress", .number)]
        ) { ctx in
            let mode = min(12, max(0, OrigamiAnimation.integer(ctx.number(1))))
            ctx.outputs[0] = .number(OrigamiAnimation.ease(mode, 0, 1, ctx.number(0)).clampedFinite)
        },
        PatchDefinition(kind: "origamiRepeatingPulse", name: "Repeating Pulse", category: .state,
            summary: "Pulses on the prototype clock with Origami’s tolerance, remembering its last pulse while off.",
            inputs: [PortSpec("interval", "Frequency", .number, .number(1))],
            outputs: [PortSpec("pulse", "Pulse", .pulse)]
        ) { ctx in
            let tolerance = 0.00001
            let now = ctx.time
            let frequency = ctx.number(0)
            var state = ctx.state(as: RepeatingPulseWindow.self) ?? RepeatingPulseWindow()
            let shouldPulse = frequency > 0
                && (OrigamiAnimation.isZero(state.lastPulseTime) || state.lastPulseTime + frequency <= now + tolerance)
            var needsTurnOff = false
            if shouldPulse {
                ctx.outputs[0] = .pulse(true)
                needsTurnOff = true
                state.lastPulseTime = now
            } else {
                ctx.outputs[0] = .pulse(false)
            }
            ctx.state = state
            ctx.wantsNextFrame = needsTurnOff || frequency > 0
        },
        PatchDefinition(kind: "origamiUnpackDPad", name: "Unpack D-Pad", category: .math,
            summary: "Splits a directional pad into four directions.",
            inputs: [PortSpec("dpad", "D-Pad", .point)],
            outputs: [PortSpec("up", "Up", .bool), PortSpec("right", "Right", .bool), PortSpec("left", "Left", .bool), PortSpec("down", "Down", .bool)]
        ) { ctx in
            let p = ctx.point(0)
            ctx.outputs[0] = .bool(p.y > 0)
            ctx.outputs[1] = .bool(p.x > 0)
            ctx.outputs[2] = .bool(p.x < 0)
            ctx.outputs[3] = .bool(p.y < 0)
        },
    ] + origamiScalarSignals
}
