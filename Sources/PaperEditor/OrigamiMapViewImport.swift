import Foundation
import PaperModel
import PaperEngine

/// Origami's Map View layer (MapViewLayerPatch, builtin 7029, `builtin.layer.mapView`): the
/// layer stays an editable view that clips its map, and an `origamiMapView` patch beside it
/// holds the region, takes Map Center, Map Span, Map Style, Show POI, Appearance and Enable
/// (their cables included), and gives the patch's seven outputs (`OrigamiMapView.attach`).
nonisolated extension OrigamiGraph {
    static let mapViewBuiltin: UInt64 = 7029

    /// MapViewLayerPatch's ports (`LayerPorts` tags in Engine/util/layer_port_creation.h),
    /// by tag, or by name in a file that stores none.
    static func mapViewInput(_ port: SourcePort) -> String? {
        switch (port.tag, port.name) {
        case (1, _), (0, "Enable"): "enable"
        case (12000, _), (0, "Map Center"): "center"
        case (12001, _), (0, "Map Span"): "span"
        case (12005, _), (0, "Map Style"): "style"
        case (12002, _), (0, "Show POI"): "showPOI"
        case (12003, _), (0, "Appearance"): "appearance"
        default: nil
        }
    }

    static func mapViewOutput(_ port: SourcePort) -> String? {
        switch (port.tag, port.name) {
        case (2001, _), (0, "Loading"): "loading"
        case (2002, _), (0, "Region Changed"): "regionChanged"
        case (2003, _), (0, "Visible Map Center"): "visibleCenter"
        case (2004, _), (0, "Visible Map Span"): "visibleSpan"
        case (2005, _), (0, "Locating User"): "locatingUser"
        case (2006, _), (0, "User Location Available"): "userLocationAvailable"
        case (2007, _), (0, "User Location"): "userLocation"
        default: nil
        }
    }

    mutating func prepareMapViews(cables: inout [Connection]) {
        for id in patchOrder {
            guard let source = patches[id], source.builtin == Self.mapViewBuiltin,
                  var layer = layers[id], let view = nodes[id] else { continue }
            let attached = OrigamiMapView.attach(to: &layer, view: view)
            var patch = attached.patch
            layers[id] = layer
            func cabled(_ port: SourcePort) -> Bool { connections.contains { $0.2 == id && $0.3 == port.id } }
            var missing: [String] = []
            for input in source.inputs {
                if let port = Self.mapViewInput(input) {
                    routedInputs[id, default: [:]][input.id] = .init(node: patch.id, port: port)
                    if let value = values[input.id] ?? input.defaultValue { patch.inputs[port] = value }
                    // The patch takes it, not the view.
                    warnings.removeAll { $0 == "Property “\(input.name)” on “\(layer.name)” was not imported." }
                    continue
                }
                let stored = values[input.id] ?? input.defaultValue
                switch (input.tag, input.name) {
                case (12004, _), (0, "Annotations"):
                    if cabled(input) || !(stored?.arrayValue.isEmpty ?? true) { missing.append("pins (Annotations)") }
                case (12008, _), (0, "User Location"):
                    if cabled(input) || (stored?.numberValue ?? 0).whole != 0 {
                        missing.append("the device’s location (User Location): Locating User, User Location Available and User Location stay off and (0, 0)")
                    }
                case (12006, _), (0, "Show Scale"):
                    if cabled(input) || stored?.boolValue == true { missing.append("a scale (Show Scale)") }
                case (12007, _), (0, "Show Compass"):
                    // MapKit shows its compass only on a rotated map, and this one never rotates.
                    break
                default:
                    continue
                }
                warnings.removeAll { $0 == "Property “\(input.name)” on “\(layer.name)” was not imported." }
            }
            for output in source.outputs {
                guard let port = Self.mapViewOutput(output) else { continue }
                routedOutputs[id, default: [:]][output.id] = .init(node: patch.id, port: port)
            }
            generated.append(patch)
            generated += attached.nodes
            cables += attached.cables
            warnings.append("Map View “\(layer.name)” shows a picture of its map drawn once the region settles, and moves it while you pan, pinch or double-tap. Rotating, tilting and scroll-wheel panning aren’t supported, and snapshots and offline viewers draw no map.")
            if !missing.isEmpty {
                warnings.append("Map View “\(layer.name)” doesn’t show \(missing.joined(separator: "; ")).")
            }
        }
    }
}
