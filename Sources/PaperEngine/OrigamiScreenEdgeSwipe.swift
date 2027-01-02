import Foundation
import PaperModel

extension StandardPatches {
    /// An imported ios.Screen (1aed3f0f) that sits inside another view: its Presented Switch
    /// 18175113068238415166 and its ios.EdgeSwipe 6780755398096477137, with the
    /// ios.EdgeSwipeDetection inside it. One patch, because the stock body is a cycle: Will
    /// Dismiss turns Presented off on the next frame, and Presented enables the swipe. The
    /// rest of the body (Dismissed by Dragging, Push Progress) stays in the imported graph.
    /// A screen on the device's stack is dragged by `Navigation` instead, with the same steps.
    static let origamiScreenEdgeSwipe = PatchDefinition(
        kind: "origamiScreenEdgeSwipe", name: "Screen Edge Swipe", category: .input,
        summary: "Presents an imported iOS screen and drags it away from the left edge, as Origami's ios.Screen does.",
        inputs: [
            PortSpec("flip", "Flip", .pulse), PortSpec("present", "Present", .pulse), PortSpec("dismiss", "Dismiss", .pulse),
            PortSpec("enabled", "Enable", .bool, .bool(true)), PortSpec("width", "Width", .number),
            PortSpec("touch", "Container Touch", .bool), PortSpec("pointerDown", "Pointer Down", .bool),
            PortSpec("pointerX", "Pointer X", .number),
        ],
        outputs: [
            PortSpec("presented", "Presented", .bool), PortSpec("dragging", "Dragging", .bool),
            PortSpec("progress", "Dragging Progress", .number, .number(1)),
        ]
    ) { ctx in
        let before = ctx.state(as: ScreenEdgeSwipe.self) ?? ScreenEdgeSwipe()
        var state = before
        let present = ctx.pulse(1)
        // The Switch takes Flip, then Turn On, then Turn Off: Dismiss, or last frame's Will Dismiss.
        if ctx.pulse(0) {
            state.presented.toggle()
        } else if present {
            state.presented = true
        } else if ctx.pulse(2) || state.edge.willDismiss {
            state.presented = false
        }
        state.pointer.sample(down: ctx.bool(6), x: ctx.number(7).clampedFinite, width: ctx.number(4).clampedFinite)
        let wasDragging = state.edge.dragging
        // Enable: Transition Push and Edge Swipe on (the input), and Presented.
        _ = state.edge.swipe(ctx.bool(3) && state.presented && ctx.bool(5), pointer: state.pointer,
                             present: present, clock: ctx.time)
        ctx.outputs[0] = .bool(state.presented)
        // Dragging is the And of Delayed Down: on from the second dragged frame.
        ctx.outputs[1] = .bool(wasDragging && state.edge.dragging)
        ctx.outputs[2] = .number(state.edge.progress.clampedFinite)
        ctx.state = state
        // Still pointer frames read zero Velocity, and the Reset Delay and Smooth Value move on their own.
        ctx.wantsNextFrame = state != before || state.edge.resetFall != nil
    }

    private struct ScreenEdgeSwipe: Sendable, Equatable {
        var presented = false
        var pointer = Navigation.EdgePointer()
        var edge = Navigation.EdgeDrag()
    }
}
