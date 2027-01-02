import Foundation
import PaperModel
import PaperEngine

/// Scroll X and Scroll Y on Origami's Scroll (7502). Negative modes are reserved for
/// Tango's older single-axis Scroll and must never be left at their defaults here.
enum OrigamiScrollMode: Int, CaseIterable {
    case off = 0, free, paging
    static let labels = ["Off", "Free", "Paging"]
}

struct OrigamiScrollAuthoring {
    let scroll: NodeID
    let settings: NodeID
    let viewport: LayerID
    let warnings: [String]
}

private nonisolated struct ScrollRefusal: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

private struct ScrollTarget {
    let content: Layer
    let view: NodeID
    let viewport: Layer
    let parent: NodeID
    let clip: Bool
    let home: LayerID?
    let dynamicScroll: Bool
}

extension DocumentStore {
    private func scrollTarget(
        _ id: LayerID, _ horizontal: OrigamiScrollMode, _ vertical: OrigamiScrollMode
    ) throws(ScrollRefusal) -> ScrollTarget {
        guard horizontal != .off || vertical != .off else {
            throw ScrollRefusal("Choose Free or Paging for at least one scroll direction.")
        }
        let current = document, graph = current.graph
        guard let content = current.layer(id), !content.isPage, let viewport = current.screen.parent(of: id),
              let view = graph.viewNode(layer: id), let parent = graph.viewNode(layer: viewport.id) else {
            throw ScrollRefusal("Choose a content view inside a viewport in the current document or component.")
        }
        // The editor shows a component root as a screen, whose default for Clip Content
        // differs from the view that actually runs in each instance.
        let top = viewport.id == current.screen.id
        let container = top ? scope.flatMap { current.component($0)?.root } ?? viewport : viewport
        func occupied(_ node: NodeID, _ port: String, in graph: Graph) -> Bool {
            let input = PortRef(node: node, port: port)
            return graph.connection(into: input) != nil || graph.publication(of: input, output: false) != nil
        }
        var placement = ["position"]
        if horizontal != .off { placement.append("x") }
        if vertical != .off { placement.append("y") }
        var dynamicScroll = false
        func check(_ layer: Layer, _ node: NodeID, in graph: Graph, moves: Bool) throws(ScrollRefusal) {
            guard layer.arrangement != .scrollView,
                  layer.arrangement == .view || !occupied(node, "scrolls", in: graph) else {
                throw ScrollRefusal("“\(layer.name)” is a Scroll View. Use its built-in scrolling or turn off Scrolls first.")
            }
            if graph.nodes.contains(where: { patch in
                guard patch.kind == "scroll" else { return false }
                if patch.layerID == layer.id { return true }
                // The saved target is only a fallback when a cable chooses the
                // content at runtime. Don't disable unrelated lists in the document.
                if moves && occupied(patch.id, OrigamiLayerTarget.port, in: graph) { dynamicScroll = true }
                guard case let .text(saved)? = patch.inputs[OrigamiLayerTarget.port] else { return false }
                return UUID(uuidString: saved) == layer.id
            }) {
                throw ScrollRefusal("“\(layer.name)” already has a Scroll. Edit that patch instead.")
            }
            if moves, let port = placement.first(where: { occupied(node, $0, in: graph) }) {
                throw ScrollRefusal("\(port.capitalized) on “\(layer.name)” already has a cable or is published. Free that input before adding Scroll.")
            }
        }
        try check(content, view.id, in: graph, moves: true)
        try check(container, parent.id, in: graph, moves: false)
        if let component = content.component.flatMap({ current.component($0.id) }),
           let root = component.graph.viewNode(layer: component.root.id) {
            // An instance cable would override its definition's own placement driver.
            try check(component.root, root.id, in: component.graph, moves: true)
        }
        // An attached Scroll takes its anchor and page padding from Settings, not
        // frame ports. Never freeze a varying value into the new settings patch.
        var geometry: [LayerProperty] = [.anchor]
        if horizontal == .paging { geometry += [.padding, .paddingHorizontal, .paddingLeft, .paddingRight] }
        if vertical == .paging { geometry += [.padding, .paddingVertical, .paddingTop, .paddingBottom] }
        if let property = geometry.first(where: { occupied(view.id, $0.rawValue, in: graph) }) {
            throw ScrollRefusal("Scroll needs a fixed \(property.displayName) on “\(content.name)”. Choose a view without a cable or published input there.")
        }
        guard !isPlacedByParent(id), viewport.maskGroup != true,
              !occupied(parent.id, "layout", in: graph),
              viewport.arrangement == .view || !occupied(view.id, "absolute", in: graph) else {
            throw ScrollRefusal("Layout controls where “\(content.name)” goes. Choose a freely positioned view inside a plain viewport.")
        }
        let clip = !container.value(.clips).boolValue
        if occupied(parent.id, "clips", in: graph) || (clip && viewport.children.count > 1) {
            throw ScrollRefusal("Scroll needs a clipped viewport. Turn on Clip Content on “\(viewport.name)” without a cable or use a separate viewport.")
        }
        return ScrollTarget(content: content, view: view.id, viewport: viewport, parent: parent.id,
                            clip: clip, home: top ? nil : viewport.id, dynamicScroll: dynamicScroll)
    }

    /// Specs 6.5 and 7.2. As in an imported Scroll, the content owns the finger and
    /// receives the offsets. Its parent only supplies the viewport, never a second scroll.
    @discardableResult
    func makeOrigamiScroll(
        content: LayerID, horizontal: OrigamiScrollMode = .off, vertical: OrigamiScrollMode = .free
    ) throws -> OrigamiScrollAuthoring {
        let target = try scrollTarget(content, horizontal, vertical)
        let spot = freeSpot(inLevel: target.home)
        let primaryX = vertical == .off
        let paging = (primaryX ? horizontal : vertical) == .paging
        let extent = primaryX ? "frameWidth" : "frameHeight"
        var limit = PatchNode(kind: "subtract", position: spot, name: "Scroll limit")
        limit.home = target.home
        let origin = target.content.value(.anchor).pointValue
        let anchor = Point2(x: horizontal == .off ? 0 : origin.x, y: vertical == .off ? 0 : origin.y)
        func padding(_ start: LayerProperty, _ end: LayerProperty) -> Double {
            (target.content.value(start).numberValue + target.content.value(end).numberValue).clampedFinite
        }
        let edges = Size2(width: horizontal == .paging ? padding(.paddingLeft, .paddingRight) : 0,
                          height: vertical == .paging ? padding(.paddingTop, .paddingBottom) : 0)
        var settings = PatchNode(kind: "origamiScrollSettings", position: spot + Point2(x: 0, y: 192), inputs: [
            "contentAnchor": .point(anchor), "contentPadding": .size(edges),
        ])
        settings.home = target.home
        var scroll = PatchNode(kind: "scroll", position: spot + Point2(x: 324, y: 0), inputs: [
            "axis": .text(primaryX ? "Horizontal" : "Vertical"),
            "modeX": .number(Double(horizontal.rawValue)), "modeY": .number(Double(vertical.rawValue)),
        ], layerID: content)
        scroll.origamiInputOptions = ["modeX": OrigamiScrollMode.labels, "modeY": OrigamiScrollMode.labels]
        apply("Add Origami Scroll") { document in
            if target.clip { document.screen.update(target.viewport.id) { $0.set(.clips, .bool(true)) } }
            document.graph.add(limit)
            document.graph.add(settings)
            document.graph.add(scroll)
            func wire(_ source: NodeID, _ output: String, _ destination: NodeID, _ input: String) {
                document.graph.connect(from: .init(node: source, port: output), to: .init(node: destination, port: input))
            }
            wire(settings.id, "settings", scroll.id, "settings")
            wire(target.parent, extent, limit.id, "a")
            wire(target.view, extent, limit.id, "b")
            wire(limit.id, "result", scroll.id, "min")
            if paging { wire(target.parent, extent, scroll.id, "page") }
            for dimension in ["Width", "Height"] {
                wire(target.parent, "frame" + dimension, scroll.id, "viewport" + dimension)
                wire(target.view, "frame" + dimension, scroll.id, "content" + dimension)
            }
            // A nonzero resting inset belongs to the designer. Keep it editable instead
            // of snapping the content to zero when the first frame arrives.
            func place(_ axis: String, inset: Double, row: Double) {
                let offset = "offset" + axis.uppercased()
                if inset == 0 {
                    wire(scroll.id, offset, target.view, axis)
                } else {
                    var add = PatchNode(kind: "add", position: spot + Point2(x: 648, y: row),
                                        name: "Scroll origin " + axis.uppercased(), inputs: ["b": .number(inset)])
                    add.home = target.home
                    document.graph.add(add)
                    wire(scroll.id, offset, add.id, "a")
                    wire(add.id, "result", target.view, axis)
                }
            }
            let start = target.content.value(.position).pointValue
            if horizontal != .off { place("x", inset: start.x, row: 0) }
            if vertical != .off { place("y", inset: start.y, row: 192) }
        }
        let size = target.content.value(.size).sizeValue, bounds = target.viewport.value(.size).sizeValue
        var warnings: [String] = []
        if target.dynamicScroll {
            warnings.append("Another Scroll can change its Content Layer. Keep it pointed at a different view to avoid sharing touches.")
        }
        if (horizontal == .off || size.width <= bounds.width) && (vertical == .off || size.height <= bounds.height) {
            warnings.append("The stored content size fits the viewport. Scroll needs larger content in a scrolling direction to move past the edge.")
        }
        return OrigamiScrollAuthoring(scroll: scroll.id, settings: settings.id, viewport: target.viewport.id, warnings: warnings)
    }
}
