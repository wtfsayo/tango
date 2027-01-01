import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph.SourcePort {
    var keyframes1Input: String? {
        switch (tag, name) {
        case (1, _), (0, "Enable"): "enabled"
        case (501, _), (0, "Vector Data"): "vectorData"
        case (141, _), (0, "Play"): "play"
        case (26, _), (0, "Fill Style"): "fillStyle"
        case (145, _), (0, "Loop"): "loop"
        case (142, _), (0, "Scrub"): "scrub"
        case (143, _), (0, "Scrub Time"): "scrubTime"
        default: nil
        }
    }
}

nonisolated extension OrigamiGraph {
    /// Like DRKeyframes1Layer, the view remains transparent. Its ordinary
    /// geometry, transforms and opacity stay on the view, separate from the
    /// unstructured document (not a Bodymovin animation or a video URL).
    mutating func connectKeyframes1(
        _ id: UInt64, source: SourcePatch, node: PatchNode, cables: inout [Connection]
    ) throws {
        var player = PatchNode(kind: "origamiKeyframes1", position: .init(x: node.position.x - 300, y: node.position.y))
        for input in source.inputs {
            guard let port = input.keyframes1Input else { continue }
            routedInputs[id, default: [:]][input.id] = .init(node: player.id, port: port)
            if port == "vectorData" {
                player.inputs[port] = try jsonLiteral(input)
            } else {
                player.inputs[port] = values[input.id] ?? input.defaultValue
            }
        }
        for output in source.outputs {
            let port: String
            switch (output.tag, output.name) {
            case (1001, _), (0, "Current Time"): port = "time"
            case (1002, _), (0, "Duration"): port = "duration"
            case (1004, _), (0, "Natural Size"): port = "size"
            default: continue
            }
            routedOutputs[id, default: [:]][output.id] = .init(node: player.id, port: port)
        }
        generated.append(player)
        cables.append(Connection(from: .init(node: player.id, port: "enabled"),
                                 to: .init(node: node.id, port: LayerProperty.visible.rawValue)))
        let name = source.name.isEmpty ? "Video Keyframes" : source.name
        warnings.append("“\(name)” keeps its Vector Data, but Tango can’t draw legacy Keyframes artwork or apply Fill Style. As in open-source Origami, Current Time stays at zero. Turn on Simulate Playback to run the clock without artwork.")
    }
}
