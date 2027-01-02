import Foundation
import PaperModel

/// One pin of an imported Map View's Annotations (MapViewLayerPatch's UNSTRUCTURED port,
/// `LayerPorts::MapAnnotations`, tag 12004), as Origami's DRMapViewAnnotation.mm reads it.
public struct OrigamiMapAnnotation: Sendable, Hashable {
    public var identifier: String
    /// Held to −90…90.
    public var latitude: Double
    /// Held to −180…180.
    public var longitude: Double
    public var title: String?
    public var subtitle: String?
    /// The picture shown in place of the marker: a picture's name, as Tango's image values
    /// carry it (Origami's image RESOURCE_REFERENCE). Nil shows the marker.
    public var image: String?

    public init(identifier: String, latitude: Double, longitude: Double, title: String? = nil,
                subtitle: String? = nil, image: String? = nil) {
        self.identifier = identifier
        self.latitude = latitude
        self.longitude = longitude
        self.title = title
        self.subtitle = subtitle
        self.image = image
    }

    /// `DRMapViewAnnotationsFromUnstructured`: anything but an array has no pins. Each entry
    /// that is an object with a non-empty text `id` not taken by an earlier pin, and finite
    /// numbers `latitude` and `longitude`, is a pin; `title` and `subtitle`, when present,
    /// must be text, and `image`, when present, must name a picture, or the entry is
    /// skipped. An entry skipped for any reason does not take its `id`. Text is read as
    /// `stringWithUTF8String:` reads it, up to its first NUL, and ids are told apart by
    /// their code units, as NSSet compares them, not as equivalent Unicode.
    public static func parse(_ value: Value) -> [OrigamiMapAnnotation] {
        guard case let .array(entries) = value else { return [] }
        var annotations: [OrigamiMapAnnotation] = []
        var identifiers = Set<[UInt8]>()
        for entry in entries {
            guard case let .object(map) = entry else { continue }
            guard case let .text(rawIdentifier)? = map["id"] else { continue }
            let identifier = utf8String(rawIdentifier)
            let units = Array(identifier.utf8)
            // numberFromValue takes FLOAT and INTEGER only: text and booleans are not numbers.
            guard !identifier.isEmpty, !identifiers.contains(units),
                  case let .number(latitude)? = map["latitude"], case let .number(longitude)? = map["longitude"],
                  latitude.isFinite, longitude.isFinite else { continue }
            var title: String?, subtitle: String?
            if let value = map["title"] {
                guard case let .text(text) = value else { continue }
                title = utf8String(text)
            }
            if let value = map["subtitle"] {
                guard case let .text(text) = value else { continue }
                subtitle = utf8String(text)
            }
            var image: String?
            if let value = map["image"] {
                // A reference to no resource (IDInvalid) skips the entry, as anything but an
                // image reference does.
                guard case let .text(name) = value, !name.isEmpty else { continue }
                image = name
            }
            identifiers.insert(units)
            annotations.append(OrigamiMapAnnotation(
                identifier: identifier, latitude: Swift.min(Swift.max(latitude, -90), 90),
                longitude: Swift.min(Swift.max(longitude, -180), 180), title: title, subtitle: subtitle, image: image))
        }
        return annotations
    }

    /// Text up to its first NUL, as `stringWithUTF8String:` reads a C string.
    public static func utf8String(_ text: String) -> String {
        guard let end = text.firstIndex(of: "\0") else { return text }
        return String(text[..<end])
    }
}

/// The pins an imported Map View shows over its map (`OrigamiMapView.attach`): DRMapView's
/// annotation views, which Tango draws as views that follow the region every frame, with
/// no picture of the map needed, so they show offline too. Each row is one pin in view.
/// On a turned map the pins move with it and stay upright, as MapKit's annotation views do.
///
/// A tap on a pin selects it, as DRMapView's `processMapInteractionEvent:` does: each map
/// keeps one selected pin, by `id`, which shows a callout of its title and subtitle when it
/// has either (`canShowCallout`) and is drawn over the map's other pins, as MapKit brings a
/// selected annotation view to the front. A tap or double tap on the map away from the
/// pins deselects it, and so do Annotations that no longer hold its `id`
/// (`reconcileAnnotations:` selects again only the identifiers it still has).
public enum OrigamiMapPins {
    public static let kind = "origamiMapPins"
    /// The most pins drawn at once: the first ones in Annotations' order that are in view.
    public static let mostPins = 100
    /// DRMapView draws an annotation's picture at most 64 points on its longer side.
    public static let imageSide = 64.0
    /// Tango's marker for a pin with no picture; its bottom middle is on the coordinate,
    /// where MKMarkerAnnotationView's point is.
    public static let markerSize = Size2(width: 30, height: 30)
    public static let markerSymbol = "mappin.circle.fill"
    /// MKMarkerAnnotationView's default tint, the system red.
    public static let markerColor = ColorValue(red: 1, green: 59.0 / 255, blue: 48.0 / 255)
    /// How far above the top of its pin a selected pin's callout points.
    public static let calloutGap = 6.0
    /// The callout's text, as DRMapView's callout accessory sets it (DRMapView.mm,
    /// `mapView:viewForAnnotation:`): the title in the bold system font at
    /// `NSFont.systemFontSize`, the subtitle at `smallSystemFontSize` in the secondary label color.
    public static let titleFontSize = 13.0
    public static let subtitleFontSize = 11.0
    public static let titleColor = ColorValue(white: 0, alpha: 0.85)
    public static let subtitleColor = ColorValue(white: 0, alpha: 0.5)

    /// Input ports that are not one per map: Pin Tapped has one row per pin drawn, and the
    /// map's taps one per copy of the map, read by copy rather than wrapped.
    static let pinTappedPort = 6
    static let mapTappedPort = 7
    static let mapDoubleTappedPort = 8
    /// One per map, as the ports before Pin Tapped are.
    static let rotationPort = 9

    /// A pin and where it is in MapKit's map points.
    struct Pin: Sendable {
        var annotation: OrigamiMapAnnotation
        var x: Double
        var y: Double
    }

    /// The last Annotations read, and its pins, so a map that moves does not read it again.
    struct State: Sendable {
        var sources: [Value] = []
        var pins: [[Pin]] = []
        /// One slice of the ordinary output loop per map, including maps with no visible pins.
        var ranges: [Range<Int>] = []
        /// The `id` of each row last output: the pins a tap on a row's Pin view landed on,
        /// as they were drawn when it landed.
        var rowIDs: [String] = []
        /// Each map's selected pin, by `id`.
        var selected: [String?] = []
    }

    public static let definition = PatchDefinition(
        kind: kind, name: "Map Pins", category: .media,
        summary: "The pins an imported Origami Map View shows: one row per pin in view, placed from the map's visible region.",
        inputs: [
            PortSpec("annotations", "Annotations", .json, .array([])),
            PortSpec("center", "Visible Map Center", .point),
            PortSpec("span", "Visible Map Span", .point),
            PortSpec("width", "Width", .number),
            PortSpec("height", "Height", .number),
            PortSpec("pictures", "Pictures", .json, .object([:])),
            PortSpec("pinTapped", "Pin Tapped", .pulse),
            PortSpec("mapTapped", "Map Tapped", .pulse),
            PortSpec("mapDoubleTapped", "Map Double Tapped", .pulse),
            PortSpec("rotation", "Map Rotation", .number),
        ],
        outputs: [
            PortSpec("pinX", "Pin X", .number),
            PortSpec("pinY", "Pin Y", .number),
            PortSpec("pinWidth", "Pin Width", .number),
            PortSpec("pinHeight", "Pin Height", .number),
            PortSpec("image", "Image", .text),
            PortSpec("showsImage", "Shows Image", .bool),
            PortSpec("showsMarker", "Shows Marker", .bool),
            PortSpec("id", "ID", .text),
            PortSpec("title", "Title", .text),
            PortSpec("subtitle", "Subtitle", .text),
            PortSpec("coordinate", "Coordinate", .point),
            PortSpec("selected", "Selected", .bool),
            PortSpec("showsCallout", "Shows Callout", .bool),
            PortSpec("showsTitle", "Shows Title", .bool),
            PortSpec("showsSubtitle", "Shows Subtitle", .bool),
        ]
    ).wholeLoop { ctx in OrigamiMapPins.evaluate(&ctx) }

    /// Identifiers are told apart by their code units, as `parse` and NSString tell them apart.
    static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    static func evaluate(_ ctx: inout LoopContext) {
        let inputs = ctx.inputs
        var state = ctx.state(as: State.self) ?? State()
        let perMap = inputs.indices.filter { $0 < pinTappedPort || $0 == rotationPort }
        let count = perMap.contains { inputs[$0].isEmpty } ? 0 : perMap.reduce(1) { max($0, inputs[$1].count) }
        var selected = Array(state.selected.prefix(count))
        if selected.count < count { selected += Array(repeating: nil, count: count - selected.count) }
        // A tap or a double tap on a map, not on one of its pins, deselects: clickCount 1
        // deselects, and a double click's first click is one.
        for port in [mapTappedPort, mapDoubleTappedPort] {
            for (copy, tap) in inputs[port].prefix(count).enumerated() where tap.pulseValue { selected[copy] = nil }
        }
        // A tap on a Pin view landed on the row it was drawn as, in the rows last output.
        for (row, tap) in inputs[pinTappedPort].enumerated() where tap.pulseValue && row < state.rowIDs.count {
            guard let copy = state.ranges.firstIndex(where: { $0.contains(row) }), copy < count else { continue }
            selected[copy] = state.rowIDs[row]
        }
        let changed = state.sources != inputs[0]
        if changed {
            state.sources = inputs[0]
            state.pins = state.sources.map { source in
                OrigamiMapAnnotation.parse(source).map {
                    Pin(annotation: $0, x: OrigamiMapProjection.x(longitude: $0.longitude),
                        y: OrigamiMapProjection.y(latitude: $0.latitude))
                }
            }
        }
        var rows: [[Value]] = []
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(count)
        for copy in 0..<count {
            func value(_ port: Int) -> Value { inputs[port][copy % inputs[port].count] }
            let pins = state.pins[copy % state.pins.count]
            // Annotations that lost the selected pin's id deselect it.
            if changed, let id = selected[copy], !pins.contains(where: { same($0.annotation.identifier, id) }) {
                selected[copy] = nil
            }
            let start = rows.count
            if start < StandardPatches.loopLimit {
                var pictures: [String: Value] = [:]
                if case let .object(table) = value(5) { pictures = table }
                let rotation = value(rotationPort).numberValue
                appendRows(pins, center: value(1).pointValue, span: value(2).pointValue,
                           size: Size2(width: value(3).numberValue, height: value(4).numberValue),
                           rotation: rotation.isFinite ? rotation : 0,
                           pictures: pictures, selected: selected[copy], to: &rows)
            }
            ranges.append(start..<rows.count)
        }
        state.ranges = ranges
        state.rowIDs = rows.map { $0[7].textValue }
        state.selected = selected
        ctx.state = state
        ctx.outputs = rows
    }

    /// The map rect a Map View shows before it is turned `degrees` clockwise, from the
    /// region it reports: its middle at the visible center's map point, the view's shape,
    /// and the north-up rect around it turned as wide as its longitude span. Nil for no map.
    public static func visibleRect(center: Point2, span: Point2, size: Size2, turned degrees: Double = 0) -> OrigamiMapRect? {
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
              center.x.isFinite, center.y.isFinite, span.y.isFinite, span.y > 0 else { return nil }
        let around = OrigamiMapProjection.bounds(of: OrigamiMapRect(x: 0, y: 0, width: size.width, height: size.height),
                                                 turned: degrees)
        let width = span.y / 360 * OrigamiMapProjection.world * (size.width / around.width)
        let height = width * size.height / size.width
        return OrigamiMapRect(x: OrigamiMapProjection.x(longitude: center.y) - width / 2,
                              y: OrigamiMapProjection.y(latitude: center.x) - height / 2, width: width, height: height)
    }

    /// Where a picture sits in its pin, in points: DRMapView's size for it, at most
    /// `imageSide` on its longer side, from the size and scale stored for it
    /// (`[width, height, scale]` in pixels, as Image Info's Pictures), or a square of
    /// `imageSide` the picture is fitted into when none is stored.
    static func imageSize(_ name: String, pictures: [String: Value]) -> Size2 {
        let stored = pictures[name]?.arrayValue ?? []
        guard stored.count >= 2 else { return Size2(width: imageSide, height: imageSide) }
        let raw = stored.count >= 3 ? stored[2].numberValue : 1
        let scale = raw.isFinite && raw > 0 ? raw : 1
        var size = Size2(width: stored[0].numberValue / scale, height: stored[1].numberValue / scale)
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return Size2(width: imageSide, height: imageSide)
        }
        let longest = Swift.max(size.width, size.height)
        if longest > imageSide {
            size = Size2(width: size.width * imageSide / longest, height: size.height * imageSide / longest)
        }
        return size
    }

    /// One row per pin in view, in Annotations' order, the selected one last, so its pin
    /// and callout are drawn over the others.
    static func appendRows(_ pins: [Pin], center: Point2, span: Point2, size: Size2, rotation: Double = 0,
                           pictures: [String: Value], selected: String? = nil, to rows: inout [[Value]]) {
        guard !pins.isEmpty, let visible = visibleRect(center: center, span: span, size: size, turned: rotation) else { return }
        let end = min(rows.count + mostPins, StandardPatches.loopLimit)
        var front: [Value]?
        for pin in pins {
            // The copy of the pin nearest the middle of the view, as the map repeats east and west.
            let point = OrigamiMapProjection.viewPoint(x: pin.x, y: pin.y, in: visible, size: size, turned: rotation)
            let frame: OrigamiMapRect
            if let image = pin.annotation.image {
                let box = imageSize(image, pictures: pictures)
                frame = OrigamiMapRect(x: point.x - box.width / 2, y: point.y - box.height / 2,
                                       width: box.width, height: box.height)
            } else {
                frame = OrigamiMapRect(x: point.x - markerSize.width / 2, y: point.y - markerSize.height,
                                       width: markerSize.width, height: markerSize.height)
            }
            guard frame.x < size.width, frame.x + frame.width > 0, frame.y < size.height, frame.y + frame.height > 0 else { continue }
            let annotation = pin.annotation
            let title = annotation.title ?? "", subtitle = annotation.subtitle ?? ""
            let isSelected = front == nil && selected.map { same(annotation.identifier, $0) } == true
            let row: [Value] = [
                .number(frame.x.clampedFinite), .number(frame.y.clampedFinite),
                .number(frame.width), .number(frame.height),
                .text(annotation.image ?? ""), .bool(annotation.image != nil), .bool(annotation.image == nil),
                .text(annotation.identifier), .text(title), .text(subtitle),
                .point(Point2(x: annotation.latitude, y: annotation.longitude)),
                .bool(isSelected), .bool(isSelected && (!title.isEmpty || !subtitle.isEmpty)),
                .bool(!title.isEmpty), .bool(!subtitle.isEmpty),
            ]
            if isSelected { front = row } else { rows.append(row) }
            if rows.count + (front == nil ? 0 : 1) == end { break }
        }
        if let front { rows.append(front) }
    }
}

extension StandardPatches {
    static let origamiMapPins = OrigamiMapPins.definition
}

extension OrigamiMapPins {
    /// The parts a selected pin shows, inside the map's repeated Pin view: a Callout whose
    /// top middle is `calloutGap` above the pin's top middle, holding a Bubble whose bottom
    /// middle is on it, a stack as wide and tall as its Title and Subtitle.
    static func callout() -> (callout: Layer, bubble: Layer, title: Layer, subtitle: Layer) {
        func label(_ name: String, size: Double, weight: Double, color: ColorValue) -> Layer {
            var layer = Layer(name: name, kind: .text)
            layer.set(.fontSize, .number(size))
            layer.set(.fontWeight, .number(weight))
            layer.set(.textColor, .color(color))
            layer.set(.singleLine, .bool(true))
            layer.set(.widthMode, .text("Auto"))
            layer.set(.heightMode, .text("Auto"))
            layer.set(.text, .text(""))
            return layer
        }
        let title = label("Title", size: titleFontSize, weight: 700, color: titleColor)
        let subtitle = label("Subtitle", size: subtitleFontSize, weight: 400, color: subtitleColor)
        var bubble = Layer(name: "Bubble", kind: .view)
        bubble.set(.absolute, .bool(true))
        bubble.set(.anchor, .point(Point2(x: 0.5, y: 1)))
        bubble.set(.layout, .text("Stack"))
        bubble.set(.axis, .text("Vertical"))
        bubble.set(.spacing, .number(2))
        bubble.set(.paddingHorizontal, .number(12))
        bubble.set(.paddingVertical, .number(8))
        bubble.set(.widthMode, .text("Auto"))
        bubble.set(.heightMode, .text("Auto"))
        bubble.set(.fill, .color(.white))
        bubble.set(.cornerRadius, .number(8))
        bubble.set(.shadowRadius, .number(6))
        bubble.children = [title, subtitle]
        var callout = Layer(name: "Callout", kind: .view)
        callout.set(.absolute, .bool(true))
        callout.set(.anchor, .point(Point2(x: 0.5, y: 0)))
        callout.set(.position, .point(Point2(x: 0, y: -calloutGap)))
        callout.set(.size, .size(Size2(width: 0, height: 0)))
        callout.set(.visible, .bool(false))
        callout.children = [bubble]
        return (callout, bubble, title, subtitle)
    }
}
