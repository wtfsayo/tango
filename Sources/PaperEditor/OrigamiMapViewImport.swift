import Foundation
import PaperModel
import PaperEngine

/// Origami's Map View layer (MapViewLayerPatch, builtin 7029, `builtin.layer.mapView`): the
/// layer stays an editable view that clips its map, and an `origamiMapView` patch beside it
/// holds the region, takes Map Center, Map Span, Map Style, Show POI, Appearance and Enable
/// (their cables included), and gives the patch's seven outputs (`OrigamiMapView.attach`).
/// The view's Pinch turns the map as well as zooming it, through the patch's Pinch Rotation.
/// Show Scale reaches the patch too, which draws the scale in the map's Scale view, as does
/// Show Compass, which shows the map's Compass while it is turned, and User Location, which
/// reads the device only once Use Device Location is turned on.
/// Annotations (its constant or its cable) reaches the `origamiMapPins` patch beside them.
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
        case (12006, _), (0, "Show Scale"): "showScale"
        case (12007, _), (0, "Show Compass"): "showCompass"
        case (12008, _), (0, "User Location"): "userLocationMode"
        default: nil
        }
    }

    /// MapKit's scale measures in the locale's units: miles and feet (1, Imperial) where
    /// distances are given in miles, meters and kilometers (0, Metric) elsewhere.
    static func mapScaleUnits(_ locale: Locale) -> Double {
        switch locale.measurementSystem {
        case .us, .uk: 1
        default: 0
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

    mutating func prepareMapViews(cables: inout [Connection], pictures: [UInt64: OrigamiImageResource] = [:]) throws {
        var sizes: [String: Value]?
        for id in patchOrder {
            guard let source = patches[id], source.builtin == Self.mapViewBuiltin,
                  var layer = layers[id], let view = nodes[id] else { continue }
            let attached = OrigamiMapView.attach(to: &layer, view: view)
            var patch = attached.patch
            var added = attached.nodes
            guard let pins = added.firstIndex(where: { $0.kind == OrigamiMapPins.kind }) else { continue }
            if sizes == nil { sizes = storedPictures(pictures, forLayer: false) }
            added[pins].inputs["pictures"] = .object(sizes ?? [:])
            layers[id] = layer
            func cabled(_ port: SourcePort) -> Bool { connections.contains { $0.2 == id && $0.3 == port.id } }
            patch.inputs["scaleUnits"] = .number(Self.mapScaleUnits(.current))
            // Opening a file never reads where the person is: the map asks for it only once
            // they turn this on.
            patch.inputs["useDeviceLocation"] = .bool(false)
            var drawsScale = false
            var showsUser = false
            // MapViewLayerPatch's Show Compass is on unless the file turns it off.
            var showsCompass = true
            for input in source.inputs {
                if let port = Self.mapViewInput(input) {
                    routedInputs[id, default: [:]][input.id] = .init(node: patch.id, port: port)
                    if let value = values[input.id] ?? input.defaultValue { patch.inputs[port] = value }
                    if port == "showScale", cabled(input) || patch.inputs[port]?.boolValue == true { drawsScale = true }
                    if port == "showCompass" { showsCompass = cabled(input) || patch.inputs[port]?.boolValue != false }
                    if port == "userLocationMode", cabled(input) || OrigamiAnimation.integer(patch.inputs[port]?.numberValue ?? 0) != 0 {
                        showsUser = true
                    }
                    // The patch takes it, not the view.
                    warnings.removeAll { $0 == "Property “\(input.name)” on “\(layer.name)” was not imported." }
                    continue
                }
                switch (input.tag, input.name) {
                case (12004, _), (0, "Annotations"):
                    routedInputs[id, default: [:]][input.id] = .init(node: added[pins].id, port: "annotations")
                    let literal = try mapAnnotationsLiteral(input, resources: pictures)
                    added[pins].inputs["annotations"] = literal.value
                    if cabled(input) || !literal.value.arrayValue.isEmpty {
                        warnings.append("Map View “\(layer.name)” draws its pins (Annotations) itself over the map: Tango’s marker, or the pin’s picture at most 64 points on a side, and at most \(OrigamiMapPins.mostPins) pins in view at once. Tapping a pin selects it and shows its title and subtitle in Tango’s callout above it, and tapping the map away from the pins deselects it. MapKit’s own marker and callout, a selected marker growing and clustering aren’t shown.")
                    }
                    if !literal.missing.isEmpty {
                        warnings.append("Map View “\(layer.name)”: the pictures of pins \(Self.quoted(literal.missing)) weren’t found in the document, so they show markers, as Origami does.")
                    }
                    if !literal.onlyTango.isEmpty {
                        warnings.append("Map View “\(layer.name)” shows pins \(Self.quoted(literal.onlyTango)) that Origami skips: Tango reads an ID value as text, a picture named by text as that picture, a null title as empty, and a number that isn’t finite as the nearest finite one.")
                    }
                    if !literal.onlyOrigami.isEmpty {
                        warnings.append("Map View “\(layer.name)” doesn’t show pins \(Self.quoted(literal.onlyOrigami)) that Origami shows.")
                    }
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
            generated += added
            cables += attached.cables
            warnings.append("Map View “\(layer.name)” shows a picture of its map drawn once the region settles, and moves it while you pan, scroll, pinch, turn two fingers or double-tap. Tilting isn’t supported, and snapshots and offline viewers draw no map.")
            if showsCompass {
                warnings.append("“\(layer.name)” uses Tango’s compass in the top right corner instead of MapKit’s (Show Compass). It shows while the map is turned, and tapping it turns the map back to north. Turn off Show Compass on the Map View patch to hide it.")
            }
            if drawsScale {
                warnings.append("“\(layer.name)” uses Tango’s scale in the top left corner instead of MapKit’s scale. Change Scale Units or turn off Show Scale on the Map View patch.")
            }
            if showsUser {
                warnings.append("Map View “\(layer.name)” shows the device’s location (User Location) only after you turn on Use Device Location on its Map View patch. Until then, Locating User and User Location Available stay off and User Location stays (0, 0). Follow with Heading turns the map on iPhone and works like Follow on Mac.")
            }
        }
    }

    private static func quoted(_ identifiers: [String]) -> String {
        let shown = identifiers.prefix(5).map { "“\($0)”" }.joined(separator: ", ")
        return identifiers.count > 5 ? shown + " and \(identifiers.count - 5) more" : shown
    }

    /// The Annotations constant (an UNSTRUCTURED `ValueF`) as Tango JSON, as `unstructured`
    /// reads it, except each entry's `image`: Tango's values have no resource reference,
    /// so an image reference (`RESOURCE_REFERENCE` of type IMAGE) becomes the name of its
    /// picture, as an Image port's value does. A reference to a picture the document lacks
    /// is left out, so the pin shows its marker as DRMapView does when the picture can't be
    /// had; a reference to no resource, or to one that isn't an image, is kept as an object,
    /// which `OrigamiMapAnnotation.parse` skips as `DRMapViewAnnotationsFromUnstructured`
    /// does. `missing` names the pins that lost their picture; `onlyTango` and
    /// `onlyOrigami` the pins that Tango's values can't tell apart from Origami's: an ID
    /// (UnstructuredType 5) read as text, a text image, an UNDEFINED title and a number
    /// that isn't finite, which Origami skips. A port with no constant has no pins.
    func mapAnnotationsLiteral(_ port: SourcePort, resources: [UInt64: OrigamiImageResource]) throws
        -> (value: Value, missing: [String], onlyTango: [String], onlyOrigami: [String]) {
        guard let table = valueTables[port.id] ?? port.defaultTable, try buffer.scalar(table, 0, 1) == 13 else {
            return (values[port.id] ?? port.defaultValue ?? .array([]), [], [], [])
        }
        guard let object = try buffer.table(table, 10) else { return (OrigamiJSON.undefined, [], [], []) }
        let decoded = try buffer.unstructured(object)
        guard case var .array(items) = decoded, try buffer.scalar(object, 0, 1) == 2,
              let array = try buffer.table(object, 2) else { return (decoded, [], [], []) }
        let entries = try buffer.vector(array, 0)
        guard entries.count == items.count else { return (decoded, [], [], []) }
        var missing: [String] = [], origami: [String] = []
        var taken = Set<[UInt8]>()
        for (index, entry) in entries.enumerated() {
            guard try buffer.scalar(entry, 0, 1) == 1, case var .object(fields) = items[index] else { continue }
            // A repeated key keeps its first value, as `unstructured` keeps it.
            var raw: [String: Int] = [:]
            for pair in try buffer.vector(entry, 1) {
                guard let key = try buffer.string(pair, 0), let child = try buffer.table(pair, 1) else { continue }
                if raw[key] == nil { raw[key] = child }
            }
            var reference: (type: UInt64, identifier: UInt64)?
            var lost = false
            if let child = raw["image"], try buffer.scalar(child, 0, 1) == 7 {
                // ResourceReferenceF: type (IMAGE, 7, when left out) and identifier; a
                // missing table unpacks as ResourceReference{}, an image of IDInvalid.
                var type = OrigamiImageResource.imageType, identifier: UInt64 = 0
                if let resource = try buffer.table(child, 6) {
                    if let offset = try buffer.field(resource, 0) { type = try buffer.uint(offset, 1) }
                    identifier = try buffer.scalar(resource, 1, 8)
                }
                reference = (type, identifier)
                if type == OrigamiImageResource.imageType, identifier != 0 {
                    if let name = resourceNames[identifier], resources[identifier]?.type == OrigamiImageResource.imageType {
                        fields["image"] = .text(name)
                    } else {
                        fields["image"] = nil
                        lost = true
                    }
                } else {
                    fields["image"] = .object(["type": .number(Double(type)), "id": .text(String(identifier))])
                }
                items[index] = .object(fields)
            }
            // DRMapViewAnnotationsFromUnstructured on the stored types.
            func text(_ key: String) throws -> String? {
                guard let child = raw[key], try buffer.scalar(child, 0, 1) == 6 else { return nil }
                return OrigamiMapAnnotation.utf8String(try buffer.string(child, 5) ?? "")
            }
            func number(_ key: String) throws -> Double? {
                guard let child = raw[key] else { return nil }
                switch try buffer.scalar(child, 0, 1) {
                case 3: return try buffer.field(child, 3).map { Double(bitPattern: try buffer.uint($0, 8)) } ?? 0
                case 4: return Double(Int64(bitPattern: try buffer.scalar(child, 4, 8)))
                default: return nil
                }
            }
            func accepted() throws -> String? {
                guard let identifier = try text("id"), !identifier.isEmpty, !taken.contains(Array(identifier.utf8)),
                      let latitude = try number("latitude"), let longitude = try number("longitude"),
                      latitude.isFinite, longitude.isFinite else { return nil }
                for key in ["title", "subtitle"] {
                    if let child = raw[key], try buffer.scalar(child, 0, 1) != 6 { return nil }
                }
                if raw["image"] != nil {
                    guard let reference, reference.type == OrigamiImageResource.imageType, reference.identifier != 0 else { return nil }
                }
                return identifier
            }
            guard let identifier = try accepted() else { continue }
            taken.insert(Array(identifier.utf8))
            origami.append(identifier)
            if lost { missing.append(identifier) }
        }
        let value = Value.array(items)
        let tango = OrigamiMapAnnotation.parse(value).map(\.identifier)
        return (value, missing, tango.filter { !origami.contains($0) }, origami.filter { !tango.contains($0) })
    }
}
