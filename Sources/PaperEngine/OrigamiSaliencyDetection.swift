import PaperModel

extension StandardPatches {
    static let origamiSaliencyDetection = PatchDefinition(
        kind: "origamiSaliencyDetection", name: "Object Detection", category: .media,
        summary: "Find prominent objects or areas that draw attention in a picture or video frame.",
        inputs: [PortSpec("enable", "Enable", .bool, .bool(true)),
                 PortSpec(OrigamiLayerTarget.port, "Layer", .text),
                 PortSpec("type", "Type", .number, options: ["Object Based", "Attention Based"])],
        outputs: [PortSpec("detected", "Region Detected", .bool), PortSpec("position", "Position", .point),
                  PortSpec("size", "Size", .point), PortSpec("error", "Error", .bool),
                  PortSpec("errorDescription", "Error Description", .text)])
}

/// SaliencyDetectionPatch (7117). Vision returns either a list of regions or one request error.
package enum OrigamiSaliencyDetection {
    package struct Feature: Sendable {
        package let position, size: Point2
        package let error: String

        package init(position: Point2, size: Point2) {
            self.position = position
            self.size = size
            error = ""
        }

        package init(error: String) {
            position = .zero
            size = .zero
            self.error = error
        }
    }

    static func settings(_ inputs: [[Value]]) -> Int {
        OrigamiAnimation.integer(inputs[2].first?.numberValue ?? 0)
    }

    private static let empty: [[Value]] = [[.bool(false)], [.point(.zero)], [.point(.zero)], [.bool(false)], [.text("")]]

    // Only Position and Size repeat. Repeating a flag would multiply downstream components.
    static func columns(_ features: [Feature], projection: OrigamiImageProjection) -> [[Value]] {
        guard let first = features.first else { return empty }
        if !first.error.isEmpty {
            return [[.bool(false)], [.point(.zero)], [.point(.zero)], [.bool(true)], [.text(first.error)]]
        }
        let regions = features.prefix(StandardPatches.origamiLoopLimit)
        return [[.bool(true)], regions.map { .point(projection.point($0.position)) },
                regions.map { .point(projection.size($0.size)) }, [.bool(false)], [.text("")]]
    }
}
