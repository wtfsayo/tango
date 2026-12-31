import Foundation
import PaperModel

// Origami compatibility patches (product spec 7.2 and 7.9).
extension StandardPatches {
    static let origamiSignals: [PatchDefinition] = [
        PatchDefinition(kind: "origamiSample", name: "Sample While On", category: .state,
            summary: "Tracks the input while Sample is on and holds the last value on release.",
            inputs: [.generic("value", "Value"), PortSpec("sample", "Sample", .bool), PortSpec("reset", "Reset", .pulse)],
            outputs: [.generic("value", "Value")], genericTypes: loopValue + [.array]
        ) { ctx in
            if ctx.bool(1) { ctx.outputs[0] = ctx.inputs[0] }
            else if ctx.pulse(2) { ctx.outputs[0] = Value.defaultValue(for: ctx.valueType) }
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
            if ctx.pulse(0) { ctx.outputs[0] = .bool(!ctx.outputs[0].boolValue) }
            else if ctx.pulse(1) { ctx.outputs[0] = .bool(true) }
            else if ctx.pulse(2) { ctx.outputs[0] = .bool(false) }
        },
        PatchDefinition(kind: "origamiMouse", name: "Mouse", category: .input,
            summary: "Reports the current pointer position.",
            outputs: [PortSpec("position", "Position", .point)]),
        PatchDefinition(kind: "origamiSingleTouch", name: "Single Touch", category: .input,
            summary: "Reports the first active touch and its location.",
            outputs: [PortSpec("down", "Down", .bool), PortSpec("location", "Location", .point)]),
        PatchDefinition(kind: "origamiMouseCursor", name: "Mouse Cursor", category: .device,
            summary: "Sets the pointer cursor when Set pulses.",
            inputs: [PortSpec("cursor", "Cursor", .number, .number(2)), PortSpec("image", "Image", .text),
                     PortSpec("set", "Set", .pulse), PortSpec("size", "Size", .size, .size(Size2(width: 16, height: 16)))]
        ) { ctx in
            if ctx.pulse(2) {
                ctx.effects.append(.mouseCursor(index: ctx.number(0).whole, image: ctx.text(1), size: ctx.inputs[3].sizeValue))
            }
        },
        PatchDefinition(kind: "origamiRandom", name: "Random", category: .math,
            summary: "Samples a random value in the given range when Randomize pulses.",
            inputs: [PortSpec("randomize", "Randomize", .pulse), PortSpec("start", "Start Value", .number), PortSpec("end", "End Value", .number, .number(1))],
            outputs: [PortSpec("value", "Value", .number)]
        ) { ctx in
            if ctx.pulse(0) {
                let a = ctx.number(1), b = ctx.number(2)
                let t = Double.random(in: 0..<1)
                ctx.outputs[0] = .number((a * (1 - t) + b * t).clampedFinite)
            }
        },
        PatchDefinition(kind: "origamiRound", name: "Round", category: .math,
            summary: "Rounds a number to a chosen number of decimal places.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("places", "Places", .number)],
            outputs: [PortSpec("rounded", "Rounded", .number), PortSpec("down", "Rounded Down", .number), PortSpec("up", "Rounded Up", .number)]
        ) { ctx in
            let factor = pow(10.0, Double(min(308, max(-308, ctx.number(1).whole))))
            let scaled = ctx.number(0) * factor
            ctx.outputs[0] = .number((scaled.rounded() / factor).clampedFinite)
            ctx.outputs[1] = .number((floor(scaled) / factor).clampedFinite)
            ctx.outputs[2] = .number((ceil(scaled) / factor).clampedFinite)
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
            let p = ctx.number(0)
            let mode = min(12, max(0, ctx.number(1).whole))
            let expIn: (Double) -> Double = { (pow(2, 10 * ($0 - 1)) - 1 / 1024) / (1 - 1 / 1024) }
            let expOut: (Double) -> Double = { (1 - pow(2, -10 * $0)) / (1 - 1 / 1024) }
            let result: Double
            switch mode {
            case 1: result = p * p
            case 2: result = p * (2 - p)
            case 3: result = p < 0.5 ? 2 * p * p : 1 - 2 * (p - 1) * (p - 1)
            case 4: result = p * p * p
            case 5: result = 1 + pow(p - 1, 3)
            case 6: result = p < 0.5 ? 4 * p * p * p : 1 + 4 * pow(p - 1, 3)
            case 7: result = expIn(p)
            case 8: result = expOut(p)
            case 9: result = p < 0.5 ? expIn(2 * p) / 2 : (1 + expOut(2 * p - 1)) / 2
            case 10: result = 1 - cos(p * .pi / 2)
            case 11: result = sin(p * .pi / 2)
            case 12: result = (1 - cos(p * .pi)) / 2
            default: result = p
            }
            ctx.outputs[0] = .number(result.clampedFinite)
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
    ]
}
