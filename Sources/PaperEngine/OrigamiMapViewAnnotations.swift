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

    /// A pin and where it is in MapKit's map points.
    struct Pin: Sendable {
        var annotation: OrigamiMapAnnotation
        var x: Double
        var y: Double
    }

    /// The last Annotations read, and its pins, so a map that moves does not read it again.
    struct State: Sendable {
        var source: Value
        var pins: [Pin]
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
        ]
    ).wholeLoop { ctx in OrigamiMapPins.evaluate(&ctx) }

    static func evaluate(_ ctx: inout LoopContext) {
        // A map in a loop: its first copy's region places the pins.
        let source = ctx.first(0) ?? .array([])
        let pins: [Pin]
        if let state = ctx.state(as: State.self), state.source == source {
            pins = state.pins
        } else {
            pins = OrigamiMapAnnotation.parse(source).map {
                Pin(annotation: $0, x: OrigamiMapProjection.x(longitude: $0.longitude),
                    y: OrigamiMapProjection.y(latitude: $0.latitude))
            }
            ctx.state = State(source: source, pins: pins)
        }
        var pictures: [String: Value] = [:]
        if case let .object(table)? = ctx.first(5) { pictures = table }
        ctx.outputs = rows(pins, center: ctx.first(1)?.pointValue ?? .zero, span: ctx.first(2)?.pointValue ?? .zero,
                           size: Size2(width: ctx.first(3)?.numberValue ?? 0, height: ctx.first(4)?.numberValue ?? 0),
                           pictures: pictures)
    }

    /// The map rect a Map View shows, from the region it reports: its middle at the visible
    /// center's map point, as wide as its longitude span, the view's shape. Nil for no map.
    public static func visibleRect(center: Point2, span: Point2, size: Size2) -> OrigamiMapRect? {
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
              center.x.isFinite, center.y.isFinite, span.y.isFinite, span.y > 0 else { return nil }
        let width = span.y / 360 * OrigamiMapProjection.world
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

    static func rows(_ pins: [Pin], center: Point2, span: Point2, size: Size2, pictures: [String: Value]) -> [[Value]] {
        guard !pins.isEmpty, let visible = visibleRect(center: center, span: span, size: size) else { return [] }
        let world = OrigamiMapProjection.world
        let scale = visible.width / size.width
        var rows: [[Value]] = []
        for pin in pins {
            // The copy of the pin nearest the middle of the view, as the map repeats east and west.
            let x = pin.x - ((pin.x - visible.midX) / world).rounded() * world
            let point = Point2(x: (x - visible.x) / scale, y: (pin.y - visible.y) / scale)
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
            rows.append([
                .number(frame.x.clampedFinite), .number(frame.y.clampedFinite),
                .number(frame.width), .number(frame.height),
                .text(annotation.image ?? ""), .bool(annotation.image != nil), .bool(annotation.image == nil),
                .text(annotation.identifier), .text(annotation.title ?? ""), .text(annotation.subtitle ?? ""),
                .point(Point2(x: annotation.latitude, y: annotation.longitude)),
            ])
            if rows.count == mostPins { break }
        }
        return rows
    }
}

extension StandardPatches {
    static let origamiMapPins = OrigamiMapPins.definition
}
