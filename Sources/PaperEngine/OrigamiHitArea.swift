import PaperModel

/// The stock component publishes no touch signals. Its only layer is a rectangle;
/// the native patch exposes the bindings so the view stays editable and targetable.
package enum OrigamiHitArea {
    package static let kind = "origamiHitArea"
    package static let size = Size2(width: 50, height: 50)
    package static let setupColor = ColorValue(red: 0.803838, green: 0.237746, blue: 0.145987, alpha: 0.5)
    package static let bindings: [LayerProperty] = [.visible, .position, .absolute, .size, .anchor, .fill]
}

extension StandardPatches {
    static let origamiHitArea = PatchDefinition(
        kind: OrigamiHitArea.kind, name: "Hit Area", category: .input,
        summary: "Adds a view for touches. Attach an Interaction to it, then turn off Setup Mode to hide the red fill.",
        inputs: [PortSpec("enable", "Enable", .bool, .bool(true)),
                 PortSpec("position", "Position", .point, .point(.zero)),
                 PortSpec("positionType", "Position Type", .number, .number(1), options: ["Relative", "Absolute"]),
                 PortSpec("size", "Size", .size, .size(OrigamiHitArea.size)),
                 PortSpec("anchor", "Anchor", .point, .point(.zero)),
                 PortSpec("setupMode", "Setup Mode", .bool, .bool(true))],
        outputs: OrigamiHitArea.bindings.map { PortSpec($0.rawValue, $0.displayName, $0.type) }
    ) { context in
        // A clear fill still takes touches. Only Enable removes the view from layout and hit testing.
        context.outputs[0] = context.inputs[0]
        context.outputs[1] = context.inputs[1]
        context.outputs[2] = .bool(OrigamiAnimation.integer(context.number(2)) != 0)
        context.outputs[3] = context.inputs[3]
        context.outputs[4] = context.inputs[4]
        context.outputs[5] = .color(context.bool(5) ? OrigamiHitArea.setupColor : .clear)
    }
}
