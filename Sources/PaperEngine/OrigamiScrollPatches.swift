import Foundation
import PaperModel

private struct OrigamiScrollawayState: Sendable {
    var previous: Double
    var distance: Double = 0
}

private struct OrigamiDragState: Sendable {
    var position: Point2
    var lastTranslation = Point2.zero
    var wasDown = false
    var velocity = Point2.zero
}

extension StandardPatches {
    static let origamiScroll: [PatchDefinition] = [
        PatchDefinition(
            kind: "origamiScrollaway", name: "Scrollaway", category: .input,
            summary: "Tracks scroll direction to hide and reveal a bar within its bounds.",
            inputs: [
                PortSpec("position", "Scroll Position", .number),
                PortSpec("offset", "Scrollaway Offset", .number),
                PortSpec("bottom", "Bottom Bound", .number),
                PortSpec("top", "Top Bound", .number, .number(1)),
            ],
            outputs: [PortSpec("progress", "Progress", .number)]
        ) { ctx in
            let position = ctx.number(0).clampedFinite
            var state = ctx.state(as: OrigamiScrollawayState.self) ?? OrigamiScrollawayState(previous: position)
            let bottom = ctx.number(2), top = ctx.number(3)
            let old = min(max(state.previous, bottom), top)
            let current = min(max(position, bottom), top)
            let extent = max(0, ctx.number(1) * 2)
            state.distance = min(max(state.distance + current - old, 0), extent)
            state.previous = position
            ctx.state = state
            ctx.outputs[0] = .number(extent > 0 ? 1 - state.distance / extent : 1)
        },
        PatchDefinition(
            kind: "origamiDragPosition", name: "Origami Drag Position", category: .input,
            summary: "Accumulates a drag from its start position, with clipping and momentum.",
            inputs: [
                PortSpec("enabled", "Enable", .bool, .bool(true)), PortSpec("start", "Start", .point),
                PortSpec("reset", "Reset", .pulse), PortSpec("settings", "Settings", .json),
                PortSpec("down", "Down", .bool), PortSpec("translation", "Translation", .point),
                PortSpec("velocity", "Velocity", .point),
            ],
            outputs: [PortSpec("position", "Position", .point), PortSpec("enabled", "Enabled", .bool)]
        ) { ctx in
            var state = ctx.state(as: OrigamiDragState.self) ?? OrigamiDragState(position: ctx.point(1))
            let options: [String: Value]
            if case let .object(value) = ctx.inputs[3] { options = value } else { options = [:] }
            let down = ctx.bool(0) && ctx.bool(4)
            let translation = ctx.point(5)
            if ctx.pulse(2) {
                state.position = ctx.point(1)
                state.velocity = .zero
            } else if down {
                if state.wasDown {
                    state.position = state.position + (translation - state.lastTranslation)
                }
                state.velocity = ctx.point(6)
            } else if ctx.bool(0), options["Momentum"]?.boolValue == true {
                let dt = max(0, min(ctx.dt, 0.1))
                state.position = state.position + state.velocity * dt
                let friction = max(0, options["Rubber Band Friction"]?.numberValue ?? 8)
                state.velocity = state.velocity * exp(-friction * dt)
                ctx.wantsNextFrame = state.velocity.length > 0.1
            } else {
                state.velocity = .zero
            }
            if options["Clip"]?.boolValue == true {
                let minX = options["Min X"]?.numberValue ?? 0, maxX = options["Max X"]?.numberValue ?? 0
                let minY = options["Min Y"]?.numberValue ?? 0, maxY = options["Max Y"]?.numberValue ?? 0
                state.position.x = Swift.min(Swift.max(state.position.x, minX), maxX)
                state.position.y = Swift.min(Swift.max(state.position.y, minY), maxY)
            }
            state.lastTranslation = translation
            state.wasDown = down
            ctx.state = state
            ctx.outputs[0] = .point(state.position)
            ctx.outputs[1] = .bool(ctx.bool(0))
        },
        PatchDefinition(
            kind: "origamiScrollSettings", name: "Origami Scroll Settings", category: .input,
            summary: "Sets paging, deceleration and programmatic jumps for an Origami scroll.",
            inputs: [
                PortSpec("contentSize", "Content Size", .size),
                PortSpec("directionLocking", "Direction Locking", .bool, .bool(true)),
                PortSpec("pageSize", "Page Size", .size),
                PortSpec("pagePadding", "Page Padding", .size),
                PortSpec("jumpStyleX", "Jump Style X", .number, .number(1)),
                PortSpec("jumpX", "Jump to X", .pulse),
                PortSpec("jumpPositionX", "Jump Position X", .number),
                PortSpec("jumpStyleY", "Jump Style Y", .number, .number(1)),
                PortSpec("jumpY", "Jump to Y", .pulse),
                PortSpec("jumpPositionY", "Jump Position Y", .number),
                PortSpec("deceleration", "Deceleration Rate", .number),
            ],
            outputs: [PortSpec("settings", "Settings", .json)]
        ) { ctx in
            ctx.wantsNextFrame = ctx.pulse(5) || ctx.pulse(8)
            ctx.outputs[0] = .object([
                "ContentSize": ctx.inputs[0], "DirectionalLockEnabled": ctx.inputs[1],
                "PageSize": ctx.inputs[2], "PagePadding": ctx.inputs[3],
                "JumpStyleX": ctx.inputs[4], "JumpX": .bool(ctx.pulse(5)), "JumpPositionX": ctx.inputs[6],
                "JumpStyleY": ctx.inputs[7], "JumpY": .bool(ctx.pulse(8)), "JumpPositionY": ctx.inputs[9],
                "DecelerationRate": ctx.inputs[10],
            ])
        },
        PatchDefinition(
            kind: "origamiDragSettings", name: "Origami Drag Settings", category: .input,
            summary: "Bundles clipping and momentum options for an Origami drag.",
            inputs: [PortSpec("clip", "Clip", .bool), PortSpec("min", "Min", .point),
                     PortSpec("max", "Max", .point), PortSpec("momentum", "Momentum", .bool),
                     PortSpec("friction", "Momentum Friction", .number, .number(8))],
            outputs: [PortSpec("settings", "Settings", .json)]
        ) { ctx in
            let min = ctx.inputs[1].pointValue, max = ctx.inputs[2].pointValue
            ctx.outputs[0] = .object([
                "Clip": .number(ctx.bool(0) ? 1 : 0), "Min X": .number(min.x), "Min Y": .number(min.y),
                "Max X": .number(max.x), "Max Y": .number(max.y),
                "Momentum": .number(ctx.bool(3) ? 1 : 0), "Rubber Band Friction": ctx.inputs[4],
            ])
        },
    ]
}
