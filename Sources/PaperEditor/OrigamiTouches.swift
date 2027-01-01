import Foundation
import PaperModel
import PaperEngine

/// Touches and Trackpad both have one JSON output called Touches. Its tag and the
/// device that supplies it differ (`TouchesPatch.h` and `TrackpadPatch.h`).
nonisolated extension OrigamiGraph {
    /// Builtin wins: old files saved Touches (5005) with Trackpad's prototype.
    private func touchSource(_ source: SourcePatch) -> (kind: String, tag: UInt64)? {
        switch (source.builtin, source.prototype) {
        case (5005, _), (0, "builtin.touches"): ("origamiTouches", 1000)
        case (5003, _), (0, "builtin.trackpad"): ("origamiTrackpad", 1)
        default: nil
        }
    }

    func handlesTouches(_ source: SourcePatch) -> Bool { touchSource(source) != nil }

    mutating func prepareTouches() {
        for id in patchOrder {
            guard let source = patches[id], let reader = touchSource(source) else { continue }
            let node = PatchNode(kind: reader.kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            var mapped: [UInt64: String] = [:]
            for port in source.outputs {
                // By its tag; a file without tags by its name, or as the patch's one output.
                let untagged = port.tag == 0 && (port.name.lowercased() == "touches" || source.outputs.count == 1)
                if port.tag == reader.tag || untagged { mapped[port.id] = "touches" }
            }
            // Its only input, the Layer ID (tag 100) old files have, was always hidden and is
            // never read (`TouchesPatch::evaluate`): a cable into it changes nothing.
            let unread = Set(source.inputs.map(\.id))
            if !unread.isEmpty { connections.removeAll { $0.2 == id && unread.contains($0.3) } }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
