import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph {
    func handlesOpenURL(_ source: SourcePatch) -> Bool {
        source.builtin == 11006 || (source.builtin == 0 && source.prototype == "builtin.open.url")
    }

    mutating func prepareOpenURL() {
        for id in patchOrder {
            guard let source = patches[id], handlesOpenURL(source) else { continue }
            var node = PatchNode(kind: OrigamiOpenURL.kind, position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
            var mapped: [UInt64: String] = [:]
            for (index, port) in source.inputs.enumerated() {
                if port.tag == 100 || (port.tag == 0 && (port.name == "Open" || (port.name.isEmpty && index == 0))) {
                    // Open is an event, never a stored trigger or an authorization.
                    mapped[port.id] = "open"
                } else if port.tag == 101 || (port.tag == 0 && (port.name == "URL" || (port.name.isEmpty && index == 1))) {
                    mapped[port.id] = "url"
                    node.inputs["url"] = (values[port.id] ?? port.defaultValue)?.coerced(to: .text)
                }
            }
            for (index, port) in source.outputs.enumerated() {
                if port.tag == 200 || (port.tag == 0 && (port.name == "Result" || (port.name.isEmpty && index == 0))) {
                    mapped[port.id] = "result"
                }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}

extension PatchGuide {
    static let origamiOpenURL = [
        OrigamiOpenURL.kind: PatchGuide(
            "The Mac Viewer asks you to review the full link before it opens. Only a pulse on the frame of your click or key can ask. If several links fire together, the last nonempty address wins. Further pulses are ignored while you decide. Replays, recordings, snapshots and shared players can’t open links.",
            tip: "Cable an Interaction’s Tap to Open, then click the view in the Mac Viewer.",
            inputs: [
                "open": "Requests a review of this row’s URL.",
                "url": "A public HTTPS domain on port 443, without credentials. Use an ASCII address of up to 4,096 characters and percent-encode spaces and non-ASCII text.",
            ],
            outputs: ["result": "Pulses for one frame on matching rows after you approve and macOS accepts the link. It doesn’t wait for the page to load."],
            tags: ["origami", "browser", "website", "https", "link"]
        ),
    ]
}
