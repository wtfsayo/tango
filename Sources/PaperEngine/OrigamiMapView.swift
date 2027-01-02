import Foundation
import PaperModel

/// A rectangle in MapKit's map points (`MKMapRect`): the Web Mercator world is
/// `OrigamiMapProjection.world` points square, x east from the antimeridian and y south
/// from the top of the projection.
public struct OrigamiMapRect: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
}

/// What an imported Map View asks its host to draw: the map in `rect`, at `size` points,
/// kept as the picture `name`. A newer request for the same `map` replaces an older one.
/// The host keeps a picture of `unavailableSize` pixels under `name` when it cannot draw
/// the map (it sends no requests, or MapKit failed), so the map stops loading.
public struct OrigamiMapViewRequest: Sendable, Hashable {
    public var map: String
    public var name: String
    public var rect: OrigamiMapRect
    public var size: Size2
    /// MapViewLayerPatch's Map Style: 0 Standard, 1 Hybrid, 2 Satellite.
    public var style: Int
    public var showsPointsOfInterest: Bool
    /// MapViewLayerPatch's Appearance: 0 Default, 1 Light, 2 Dark.
    public var appearance: Int

    public init(map: String, name: String, rect: OrigamiMapRect, size: Size2, style: Int,
                showsPointsOfInterest: Bool, appearance: Int) {
        self.map = map
        self.name = name
        self.rect = rect
        self.size = size
        self.style = style
        self.showsPointsOfInterest = showsPointsOfInterest
        self.appearance = appearance
    }

    public static let unavailableSize = Size2(width: 1, height: 1)
}

/// MapKit's projection, as Origami's Map View (DRMapView.mm, in
/// Apps/Diamond/Renderer/Renderer/ViewBased) hands its inputs to `MKMapView`.
public enum OrigamiMapProjection {
    /// `MKMapSizeWorld`: 2^28 map points on a side, one point per screen point at zoom 20.
    public static let world = 268_435_456.0
    /// The latitude at the edge of the square Web Mercator world.
    public static let maximumLatitude = 85.051_128_779_806_59
    /// The closest a map zooms in: one map point per point of the view (zoom level 20).
    public static let minimumScale = 1.0

    public static func x(longitude: Double) -> Double { (longitude + 180) / 360 * world }

    public static func y(latitude: Double) -> Double {
        let phi = Swift.min(Swift.max(latitude, -maximumLatitude), maximumLatitude) * .pi / 180
        return (0.5 - log(tan(.pi / 4 + phi / 2)) / (2 * .pi)) * world
    }

    public static func longitude(x: Double) -> Double { x / world * 360 - 180 }

    public static func latitude(y: Double) -> Double {
        atan(sinh(.pi * (1 - 2 * y / world))) * 180 / .pi
    }

    /// DRMapView's `validCoordinate`: a center that is not finite is (0, 0); latitude (X)
    /// is held to −90…90 and longitude (Y) to −180…180.
    public static func validCenter(_ center: Point2) -> Point2 {
        guard center.x.isFinite, center.y.isFinite else { return .zero }
        return Point2(x: Swift.min(Swift.max(center.x, -90), 90), y: Swift.min(Swift.max(center.y, -180), 180))
    }

    /// DRMapView's `validSpan`: a span that is not finite shows the whole world (180, 360);
    /// latitude is held to 0…180 and longitude to 0…360.
    public static func validSpan(_ span: Point2) -> Point2 {
        guard span.x.isFinite, span.y.isFinite else { return Point2(x: 180, y: 360) }
        return Point2(x: Swift.min(Swift.max(span.x, 0), 180), y: Swift.min(Swift.max(span.y, 0), 360))
    }

    /// The map rect `MKMapView.setRegion` shows in a view of `size` points: the region
    /// centered on its center's map point and grown to the view's aspect ratio, as
    /// `regionThatFits` does, within the zoom a map allows.
    public static func fitted(center: Point2, span: Point2, size: Size2) -> OrigamiMapRect {
        let c = validCenter(center), s = validSpan(span)
        let top = y(latitude: c.x + s.x / 2), bottom = y(latitude: c.x - s.x / 2)
        var width = s.y / 360 * world, height = Swift.max(bottom - top, 0)
        let aspect = size.width / size.height
        if height * aspect > width { width = height * aspect } else { height = width / aspect }
        let rect = OrigamiMapRect(x: x(longitude: c.y) - width / 2, y: y(latitude: c.x) - height / 2,
                                  width: width, height: height)
        return limited(rect, in: size)
    }

    /// `rect` with the view's aspect ratio, zoomed no closer than `minimumScale` and no
    /// farther than the whole world, the north-up area around it turned `degrees` clockwise
    /// kept between the poles, its middle within one world.
    public static func limited(_ rect: OrigamiMapRect, in size: Size2, turned degrees: Double = 0) -> OrigamiMapRect {
        let maximum = world / Swift.max(size.width, size.height)
        var scale = rect.width / size.width
        if !scale.isFinite || scale < minimumScale { scale = minimumScale }
        scale = Swift.min(scale, Swift.max(maximum, minimumScale))
        let width = size.width * scale, height = size.height * scale
        var midX = rect.midX.isFinite ? rect.midX : world / 2
        midX -= (midX / world).rounded(.down) * world
        let midY = rect.midY.isFinite ? rect.midY : world / 2
        let reach = bounds(of: OrigamiMapRect(x: 0, y: 0, width: width, height: height), turned: degrees).height
        let clampedY = reach >= world ? world / 2 : Swift.min(Swift.max(midY, reach / 2), world - reach / 2)
        return OrigamiMapRect(x: midX - width / 2, y: clampedY - height / 2, width: width, height: height)
    }

    /// `vector` turned `degrees` clockwise on the screen, whose y points down.
    public static func turn(_ vector: Point2, by degrees: Double) -> Point2 {
        guard degrees != 0 else { return vector }
        let angle = degrees * .pi / 180, c = cos(angle), s = sin(angle)
        return Point2(x: c * vector.x - s * vector.y, y: s * vector.x + c * vector.y)
    }

    /// The north-up rect around `rect` turned `degrees` clockwise about its middle: the map
    /// a view showing `rect` turned that far has in view.
    public static func bounds(of rect: OrigamiMapRect, turned degrees: Double) -> OrigamiMapRect {
        guard degrees != 0 else { return rect }
        let angle = degrees * .pi / 180, c = abs(cos(angle)), s = abs(sin(angle))
        let width = rect.width * c + rect.height * s, height = rect.width * s + rect.height * c
        return OrigamiMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    /// What the host draws for a view showing `rect` turned `degrees` clockwise: the north-up
    /// rect around it, at most one world across and cut at the poles.
    public static func drawn(_ rect: OrigamiMapRect, turned degrees: Double) -> OrigamiMapRect {
        let around = bounds(of: rect, turned: degrees)
        guard around.width > world || around.y < 0 || around.y + around.height > world else { return around }
        let width = Swift.min(around.width, world)
        let top = Swift.max(around.y, 0), bottom = Swift.min(around.y + around.height, world)
        return OrigamiMapRect(x: around.midX - width / 2, y: top, width: width, height: Swift.max(bottom - top, 0))
    }

    /// The map point under `point`, in the points of a view of `size` showing `visible`
    /// turned `degrees` clockwise about the view's middle.
    public static func mapPoint(_ point: Point2, in visible: OrigamiMapRect, size: Size2, turned degrees: Double = 0) -> Point2 {
        let offset = turn(Point2(x: point.x - size.width / 2, y: point.y - size.height / 2), by: -degrees)
        return Point2(x: visible.midX + offset.x * visible.width / size.width,
                      y: visible.midY + offset.y * visible.height / size.height)
    }

    /// Where the map point (`x`, `y`) is in the points of a view of `size` showing `visible`
    /// turned `degrees` clockwise: its copy nearest the view's middle, as the map repeats
    /// east and west.
    public static func viewPoint(x: Double, y: Double, in visible: OrigamiMapRect, size: Size2, turned degrees: Double = 0) -> Point2 {
        let near = x - ((x - visible.midX) / world).rounded() * world
        let offset = turn(Point2(x: (near - visible.midX) * size.width / visible.width,
                                 y: (y - visible.midY) * size.height / visible.height), by: degrees)
        return Point2(x: size.width / 2 + offset.x, y: size.height / 2 + offset.y)
    }

    /// `degrees` in 0..<360.
    public static func normalized(_ degrees: Double) -> Double {
        let turned = degrees - (degrees / 360).rounded(.down) * 360
        return turned < 360 ? turned : 0
    }

    /// `MKCoordinateRegionForMapRect`: the coordinate at the rect's middle, latitude in X and
    /// longitude in Y, and the degrees it spans.
    public static func region(of rect: OrigamiMapRect) -> (center: Point2, span: Point2) {
        var lon = longitude(x: rect.midX)
        lon -= ((lon + 180) / 360).rounded(.down) * 360
        let span = Point2(x: latitude(y: rect.y) - latitude(y: rect.y + rect.height), y: rect.width / world * 360)
        return (Point2(x: latitude(y: rect.midY), y: lon), span)
    }

    /// Where a picture of the map in `picture` sits in a view of `size` showing `visible`
    /// turned `degrees` clockwise, in the view's points from its top left, before it is
    /// turned as far about its own middle: the copy of the picture nearest the view, as the
    /// map repeats east and west.
    public static func placement(of picture: OrigamiMapRect, in visible: OrigamiMapRect, size: Size2,
                                 turned degrees: Double = 0) -> OrigamiMapRect {
        let middle = viewPoint(x: picture.midX, y: picture.midY, in: visible, size: size, turned: degrees)
        let width = picture.width * size.width / visible.width, height = picture.height * size.height / visible.height
        return OrigamiMapRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)
    }
}

/// An imported Origami Map View (MapViewLayerPatch, builtin 7029): Tango keeps the map's
/// visible region, moves it with the view's Pan, Pinch and double Tap, turns it with the
/// Pinch's Rotation as MKMapView's rotate gesture does, and shows north-up pictures of it
/// that the host draws once the region settles (`OrigamiMapViewRequest`), turned with the
/// map. Show Compass (MapViewLayerPatch's 12007) shows a compass while the map is turned,
/// as MapKit's does, whose tap turns it back to north. Its first seven outputs are
/// MapViewLayerPatch's, which Origami reads back from a live MKMapView
/// (MapViewLayerPatch.cpp, DRMapView.mm).
public enum OrigamiMapView {
    public static let kind = "origamiMapView"
    /// MapViewLayerPatch's prototype defaults for Map Center and Map Span.
    public static let defaultCenter = Point2(x: 36.4585911, y: -92.913428)
    public static let defaultSpan = Point2(x: 0.0647711474, y: 0.0868023957)
    /// How long a double tap's zoom takes, in seconds.
    static let zoomDuration = 0.35
    /// A released pan coasts as a UIKit scroll view does, at 0.998 a millisecond, until it
    /// is slower than this many points a second.
    static let coastDeceleration = 0.998
    static let coastStopSpeed = 10.0

    /// Show Scale's bar sits this far in from the map's top left corner, on a plate this
    /// much wider than the bar on each side, and is at most `scaleMostWidth` long.
    public static let scaleInset = 8.0
    public static let scalePadding = 6.0
    public static let scaleMostWidth = 100.0
    /// A map with less room than this for the bar shows no scale.
    public static let scaleLeastRoom = 24.0
    /// Show Compass's dial: this many points across, this far in from the map's top right
    /// corner, as `scaleInset` is from its top left.
    public static let compassSize = 40.0
    public static let compassInset = 8.0
    /// MapKit's Earth radius (WGS 84's semi-major axis), as `MKMetersPerMapPointAtLatitude`
    /// measures a map point.
    static let earthRadius = 6_378_137.0

    /// The user location dot: a white ring this many points across around a blue dot,
    /// centered on the device's coordinate, as MapKit draws `MKUserLocation`.
    public static let userDotSize = 22.0
    static let userDotColor = ColorValue(red: 0, green: 122.0 / 255, blue: 1)

    /// The device's fix as Tango's location service publishes it (`location.latitude` and
    /// `location.longitude` once `location.available`), latitude in X: nil until location
    /// is allowed and read, once it is refused or lost, and for coordinates off the Earth.
    static func reading(_ device: [String: Value]) -> Point2? {
        guard device["location.available"]?.boolValue == true,
              let latitude = device["location.latitude"]?.numberValue,
              let longitude = device["location.longitude"]?.numberValue,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return Point2(x: latitude, y: longitude)
    }

    /// What Show Scale draws: a bar `width` points long standing for `meters`, named `label`.
    public struct ScaleBar: Sendable, Equatable {
        public var label: String
        public var width: Double
        public var meters: Double
    }

    /// The scale of a map showing `rect` in a view of `size` points: the longest round
    /// distance (1, 2 or 5 times a power of ten, in kilometers from one kilometer up and in
    /// meters below, or in miles and feet) whose bar fits, measured along the latitude in
    /// the middle of the view, where a map point is `cos φ` times its length at the equator.
    /// Nil for a map too narrow for a legible bar.
    public static func scaleBar(of rect: OrigamiMapRect, size: Size2, imperial: Bool) -> ScaleBar? {
        let room = Swift.min(scaleMostWidth, size.width - 2 * (scaleInset + scalePadding))
        let latitude = OrigamiMapProjection.latitude(y: rect.midY)
        let perMapPoint = cos(latitude * .pi / 180) * 2 * .pi * earthRadius / OrigamiMapProjection.world
        let perPoint = rect.width / size.width * perMapPoint
        guard room >= scaleLeastRoom, perPoint.isFinite, perPoint > 0 else { return nil }
        let most = room * perPoint
        let large: (meters: Double, name: String) = imperial ? (1609.344, "mi") : (1000, "km")
        let small: (meters: Double, name: String) = imperial ? (0.3048, "ft") : (1, "m")
        let unit = most >= large.meters ? large : small
        let reach = most / unit.meters
        let power = pow(10, (log10(reach) + 1e-9).rounded(.down))
        let amount = [5.0, 2, 1].map { $0 * power }.first { $0 <= reach * (1 + 1e-9) } ?? power
        let number = amount >= 1 ? String(Int(amount.rounded())) : String(format: "%g", amount)
        let meters = amount * unit.meters
        return ScaleBar(label: "\(number) \(unit.name)", width: meters / perPoint, meters: meters)
    }

    /// A picture the host was asked for.
    struct Picture: Sendable, Equatable {
        var name: String
        var rect: OrigamiMapRect
        var look: Look
        /// The frame it was asked for in: what Image Info saw before then was another picture.
        var frame: Int
    }

    /// What, besides the region, a picture depends on.
    struct Look: Sendable, Hashable {
        var size: Size2
        var style: Int
        var showsPointsOfInterest: Bool
        var appearance: Int
    }

    struct Zoom: Sendable {
        var from: OrigamiMapRect
        var to: OrigamiMapRect
        var elapsed: Double
    }

    /// A tap on the compass turning the map back to north from `from` degrees.
    struct Unturn: Sendable {
        var from: Double
        var elapsed: Double
    }

    /// One map: MapViewLayerPatch's state and the MKMapView's, per loop row.
    struct State: Sendable {
        var token = UUID().uuidString
        /// The map the view shows before it is turned by `rotation` about its middle.
        var rect: OrigamiMapRect
        /// Degrees the map is turned clockwise, in 0..<360: north points this far clockwise
        /// from the top of the view.
        var rotation = 0.0
        /// The Pinch's Rotation last frame of this pinch; a pinch's Rotation starts at 0.
        var turn: Double?
        var size: Size2
        var center: Value
        var span: Value
        var pan: Point2?
        var wheel = Point2.zero
        var pinch: Double?
        var coast: Point2?
        var zoom: Zoom?
        var unturn: Unturn?
        var shown: Picture?
        var pending: Picture?
        var failed: Picture?
        var requests = 0
        /// Asked for the device's location on its last evaluation; the runtime then hands it
        /// the device's fix (`OrigamiMapView.reading`) whenever that changes.
        var locates = false
        var reading: Point2?
        var locationFailed = false
        /// User Location as last read, and whether that evaluation had a fix.
        var mode = 0
        var fixed = false
        /// A fix lost while locating: Locating User stays off until the next one.
        var lost = false
        /// Follow's tracking, until a gesture or a new Map Center or Map Span ends it, and
        /// the fix it last moved the map to.
        var follows = false
        var followed: Point2?
        /// The compass downgrades Follow with Heading to Follow until the mode changes.
        var northUp = false
        var tracksHeading: Bool { follows && mode == 3 && !northUp }
        var heading: Double?
        var turnedByHeading = false

        mutating func updateLocation(from device: [String: Value]) -> Bool {
            let failed = device["location.failed"]?.boolValue == true
            let fix = failed ? nil : OrigamiMapView.reading(device)
            var bearing: Double?
            if tracksHeading, fix != nil, case let .number(value)? = device["location.heading"],
               (0..<360).contains(value) {
                bearing = value
            }
            guard reading != fix || locationFailed != failed || heading != bearing else { return false }
            reading = fix
            locationFailed = failed
            heading = bearing
            return true
        }
    }

    /// The view's coordinates from screen points, measured by converting three points
    /// into it: nil before the first layout, or for a view scaled to nothing.
    struct Affine {
        let origin: Point2, ex: Point2, ey: Point2
        /// A view mirrored on the screen, whose turns are the other way round in it.
        let mirrors: Bool

        init?(_ origin: Value, _ x: Value, _ y: Value) {
            func read(_ value: Value) -> Point2? {
                let items = value.arrayValue
                guard items.count >= 2 else { return nil }
                return Point2(x: items[0].numberValue, y: items[1].numberValue)
            }
            guard let o = read(origin), let px = read(x), let py = read(y) else { return nil }
            let ex = px - o, ey = py - o
            let determinant = ex.x * ey.y - ex.y * ey.x
            guard determinant.isFinite, abs(determinant) > 1e-9 else { return nil }
            self.origin = o
            self.ex = ex
            self.ey = ey
            mirrors = determinant < 0
        }

        func point(_ p: Point2) -> Point2 { origin + ex * p.x + ey * p.y }
        func vector(_ v: Point2) -> Point2 { ex * v.x + ey * v.y }
    }

    public static let definition = PatchDefinition(
        kind: kind, name: "Map View", category: .media,
        summary: "A map in a view, as Origami's Map View: keeps the region it shows, pans, zooms and turns it with the view's gestures, and reports it back, with the device's location once allowed.",
        inputs: [
            PortSpec("enable", "Enable", .bool, .bool(true)),
            PortSpec("center", "Map Center", .point, .point(defaultCenter)),
            PortSpec("span", "Map Span", .point, .point(defaultSpan)),
            PortSpec("style", "Map Style", .number, .number(0), options: ["Standard", "Hybrid", "Satellite"]),
            PortSpec("showPOI", "Show POI", .bool, .bool(true)),
            PortSpec("appearance", "Appearance", .number, .number(0), options: ["Default", "Light", "Dark"]),
            PortSpec("showScale", "Show Scale", .bool, .bool(false)),
            PortSpec("scaleUnits", "Scale Units", .number, .number(0), options: ["Metric", "Imperial"]),
            PortSpec("width", "Width", .number, .number(300)),
            PortSpec("height", "Height", .number, .number(300)),
            PortSpec("panning", "Panning", .bool),
            PortSpec("panPosition", "Pan Position", .point),
            PortSpec("panVelocity", "Pan Velocity", .point),
            PortSpec("pinching", "Pinching", .bool),
            PortSpec("pinchScale", "Pinch Scale", .number, .number(1)),
            PortSpec("pinchCenter", "Pinch Center", .point),
            PortSpec("doubleTap", "Double Tap", .pulse),
            PortSpec("tapPosition", "Tap Position", .point),
            PortSpec("origin", "View Origin", .array),
            PortSpec("unitX", "View Unit X", .array),
            PortSpec("unitY", "View Unit Y", .array),
            PortSpec("loaded", "Loaded Size", .size),
            PortSpec("identity", "Identity", .text),
            PortSpec("userLocationMode", "User Location", .number, .number(0),
                     options: ["Off", "Show", "Follow", "Follow with Heading"]),
            PortSpec("useDeviceLocation", "Use Device Location", .bool, .bool(false)),
            PortSpec("pinchRotation", "Pinch Rotation", .number),
            PortSpec("panTranslation", "Pan Translation", .point),
            PortSpec("showCompass", "Show Compass", .bool, .bool(true)),
            PortSpec("compassTap", "Compass Tap", .pulse),
        ],
        outputs: [
            PortSpec("loading", "Loading", .bool),
            PortSpec("regionChanged", "Region Changed", .pulse),
            PortSpec("visibleCenter", "Visible Map Center", .point),
            PortSpec("visibleSpan", "Visible Map Span", .point),
            PortSpec("locatingUser", "Locating User", .bool),
            PortSpec("userLocationAvailable", "User Location Available", .bool),
            PortSpec("userLocation", "User Location", .point),
            PortSpec("visible", "Visible", .bool, .bool(true)),
            PortSpec("image", "Image", .text),
            PortSpec("imageX", "Image X", .number),
            PortSpec("imageY", "Image Y", .number),
            PortSpec("imageWidth", "Image Width", .number),
            PortSpec("imageHeight", "Image Height", .number),
            PortSpec("next", "Next Image", .text),
            PortSpec("nextX", "Next Image X", .number),
            PortSpec("nextY", "Next Image Y", .number),
            PortSpec("nextWidth", "Next Image Width", .number),
            PortSpec("nextHeight", "Next Image Height", .number),
            PortSpec("showsScale", "Shows Scale", .bool),
            PortSpec("scaleText", "Scale Text", .text),
            PortSpec("scaleWidth", "Scale Width", .number),
            PortSpec("scaleSegment", "Scale Segment", .number),
            PortSpec("scaleDistance", "Scale Distance", .number),
            PortSpec("showsUserLocation", "Shows User Location", .bool),
            PortSpec("userX", "User Location X", .number),
            PortSpec("userY", "User Location Y", .number),
            PortSpec("rotation", "Map Rotation", .number),
            PortSpec("showsCompass", "Shows Compass", .bool),
            PortSpec("compassX", "Compass X", .number),
        ]
    ) { ctx in OrigamiMapView.evaluate(&ctx) }

    static func evaluate(_ ctx: inout EvalContext) {
        let enabled = ctx.bool(0)
        let size = Size2(width: ctx.number(8), height: ctx.number(9))
        ctx.outputs[7] = .bool(enabled)
        // No map yet, or none any more: every output is false or (0, 0), and the region
        // starts again from the inputs, with no pulse, once there is one.
        guard enabled, size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else {
            ctx.state = nil
            clearOutputs(&ctx)
            return
        }
        let center = ctx.inputs[1], span = ctx.inputs[2]
        let created: Bool
        var applied = false
        var state: State
        let previous: OrigamiMapRect
        let baseline: OrigamiMapRect
        if var existing = ctx.state(as: State.self) {
            created = false
            previous = existing.rect
            if center != existing.center || span != existing.span {
                applied = true
                // Map Center and Map Span apply only when they change, recorded as no change.
                existing.rect = OrigamiMapProjection.fitted(center: center.pointValue, span: span.pointValue, size: size)
                existing.center = center
                existing.span = span
                existing.coast = nil
                existing.zoom = nil
                baseline = existing.rect
            } else {
                baseline = existing.rect
                if size != existing.size {
                    // A map that is resized keeps its middle, its zoom and its turn.
                    let scale = existing.rect.width / existing.size.width
                    let resized = OrigamiMapRect(x: existing.rect.midX - size.width * scale / 2,
                                                 y: existing.rect.midY - size.height * scale / 2,
                                                 width: size.width * scale, height: size.height * scale)
                    existing.rect = OrigamiMapProjection.limited(resized, in: size, turned: existing.rotation)
                }
            }
            existing.size = size
            state = existing
        } else {
            created = true
            applied = true
            let rect = OrigamiMapProjection.fitted(center: center.pointValue, span: span.pointValue, size: size)
            state = State(rect: rect, size: size, center: center, span: span)
            previous = rect
            baseline = rect
        }
        // Map Center and Map Span keep the turn, as setting MKMapView's region keeps its heading.
        let rotationBefore = state.rotation

        // User Location (MapViewLayerPatch's 12008): 0 Off, 1 Show, 2 Follow, 3 Follow with
        // Heading (plain Follow on hosts without a heading). Only a map opted in with Use
        // Device Location asks for the device, and the runtime hands it the fix from the
        // next frame on; one that stops keeps no reading.
        let mode = OrigamiAnimation.integer(ctx.number(23))
        let locates = (1...3).contains(mode) && ctx.bool(24)
        if locates, !state.locates { ctx.wantsNextFrame = true }
        if !locates {
            state.reading = nil
            state.locationFailed = false
            state.fixed = false
            state.lost = false
        }
        // MapKit's tracking ends when the region is set. Setting the mode starts it again.
        let trackedHeading = state.tracksHeading
        if state.followed != nil, !locates || mode < 2 || state.reading == nil {
            state.zoom = nil
            state.followed = nil
        }
        if applied, !created { state.follows = false }
        if locates, mode >= 2 {
            if mode != state.mode || !state.locates {
                state.follows = true
                state.followed = nil
                state.northUp = false
            }
        } else {
            state.follows = false
            state.followed = nil
        }
        state.locates = locates
        state.mode = mode

        let affine = Affine(ctx.inputs[18], ctx.inputs[19], ctx.inputs[20])
        let panning = ctx.bool(10), pinching = ctx.bool(13)
        // A pan, pinch, scroll or double tap ends Follow, as it does MapKit's tracking.
        if panning || pinching || state.wheel != .zero || ctx.pulse(16) {
            state.follows = false
        }
        if !state.follows { state.followed = nil }
        if !state.tracksHeading {
            // A gesture takes over the current camera. Switching tracking modes instead
            // restores north, but only if a heading (not the user) turned the map.
            if state.turnedByHeading, mode != 3 || !locates, state.rotation != 0 {
                state.unturn = Unturn(from: state.rotation, elapsed: 0)
            }
            state.turnedByHeading = false
            state.heading = nil
        } else if !trackedHeading {
            // Another row may already be receiving headings.
            ctx.wantsNextFrame = true
        }
        // A move across the view is a move across the map turned back.
        func move(by delta: Point2) {
            let along = OrigamiMapProjection.turn(delta, by: -state.rotation)
            state.rect.x -= along.x * state.rect.width / size.width
            state.rect.y -= along.y * state.rect.height / size.height
        }
        if panning, let affine {
            // The Pan's Translation, when it is cabled from the map's Pan, holds still as a
            // finger joins or lifts, where its Position jumps to the middle of the fingers left.
            let here = ctx.mapPanTranslation ? affine.vector(ctx.point(26)) : affine.point(ctx.point(11))
            if let last = state.pan { move(by: here - last) }
            state.pan = here
            state.coast = nil
            state.zoom = nil
            state.unturn = nil
        } else if state.pan != nil {
            state.pan = nil
            if let affine {
                let velocity = affine.vector(ctx.point(12))
                let speed = (velocity.x * velocity.x + velocity.y * velocity.y).squareRoot()
                if speed.isFinite, speed >= coastStopSpeed { state.coast = velocity }
            }
        }
        if pinching, let affine {
            // A pinch takes the turn over from the compass.
            state.unturn = nil
            let scale = ctx.number(14)
            var factor = 1.0
            if let last = state.pinch, last > 0, scale > 0, scale.isFinite, scale != last { factor = scale / last }
            state.pinch = scale
            // The Pinch's Rotation turns the map by as much, from 0 when the pinch begins so
            // its first turn counts. The map's own Pinch waits for the rotation slop itself
            // (`GestureArena.Coordination.beginsOnTurn`), so a zoom alone never turns it.
            // A mirrored view turns the other way.
            var degrees = 0.0
            let reading = ctx.number(25)
            if reading.isFinite {
                let change = (reading - (state.turn ?? 0)) * (affine.mirrors ? -1 : 1)
                if change.isFinite { degrees = change }
                state.turn = reading
            }
            if factor != 1 || degrees != 0 {
                zoom(&state, by: factor, turning: degrees,
                     around: affine.point(ctx.point(15)), size: size)
            }
            state.coast = nil
            state.zoom = nil
        } else {
            state.pinch = nil
            state.turn = nil
        }
        if !panning, !pinching {
            if state.wheel != .zero, let affine {
                // AppKit already supplies momentum as additional scroll events.
                move(by: affine.vector(state.wheel))
                state.coast = nil
                state.zoom = nil
            }
            if let velocity = state.coast {
                // UIScrollView's decay: the distance a millisecond's rate covers in dt.
                let milliseconds = ctx.dt * 1000
                let kept = pow(coastDeceleration, milliseconds)
                let travelled = coastDeceleration * (1 - kept) / (1 - coastDeceleration) / 1000
                move(by: velocity * travelled)
                let next = velocity * kept
                let speed = (next.x * next.x + next.y * next.y).squareRoot()
                state.coast = speed.isFinite && speed >= coastStopSpeed ? next : nil
            }
            if var zooming = state.zoom {
                zooming.elapsed += ctx.dt
                let t = Swift.min(Swift.max(zooming.elapsed / zoomDuration, 0), 1)
                state.rect = interpolate(zooming.from, zooming.to, t * t * (3 - 2 * t), size: size)
                state.zoom = t >= 1 ? nil : zooming
            }
            // The compass turns the map back the short way about its middle, as long as a zoom.
            if var unturning = state.unturn {
                unturning.elapsed += ctx.dt
                let t = Swift.min(Swift.max(unturning.elapsed / zoomDuration, 0), 1)
                let back = unturning.from > 180 ? 360 - unturning.from : -unturning.from
                state.rotation = t >= 1 ? 0 : OrigamiMapProjection.normalized(unturning.from + back * t * t * (3 - 2 * t))
                state.unturn = t >= 1 ? nil : unturning
            }
            // MKMapView's compass: a tap on it while the map is turned turns it to north.
            if ctx.pulse(28), ctx.bool(27), state.rotation != 0 {
                state.northUp = true
                state.heading = nil
                state.turnedByHeading = false
                state.unturn = Unturn(from: state.rotation, elapsed: 0)
            }
            // DRMapView's double click: the region centers on the point and its span halves.
            if ctx.pulse(16), let affine {
                let point = OrigamiMapProjection.mapPoint(affine.point(ctx.point(17)), in: state.rect, size: size,
                                                          turned: state.rotation)
                let target = OrigamiMapRect(x: point.x - state.rect.width / 4, y: point.y - state.rect.height / 4,
                                            width: state.rect.width / 2, height: state.rect.height / 2)
                state.zoom = Zoom(from: state.rect, to: OrigamiMapProjection.limited(target, in: size, turned: state.rotation),
                                  elapsed: 0)
                state.coast = nil
            }
        }
        // Core Location measures the phone clockwise from north. To point the phone's
        // bearing up, turn north the opposite way, using the same camera as a pinch.
        if state.tracksHeading, let heading = state.heading {
            state.unturn = nil
            state.rotation = OrigamiMapProjection.normalized(-heading)
            state.turnedByHeading = true
        }
        // Follow glides the map's middle to each new fix, keeping its zoom.
        if state.follows, let fix = state.reading, fix != state.followed {
            state.followed = fix
            let target = OrigamiMapRect(x: OrigamiMapProjection.x(longitude: fix.y) - state.rect.width / 2,
                                        y: OrigamiMapProjection.y(latitude: fix.x) - state.rect.height / 2,
                                        width: state.rect.width, height: state.rect.height)
            state.zoom = Zoom(from: state.rect, to: OrigamiMapProjection.limited(target, in: size, turned: state.rotation),
                              elapsed: 0)
            state.coast = nil
        }
        state.wheel = .zero
        state.rect = OrigamiMapProjection.limited(state.rect, in: size, turned: state.rotation)
        // The first report after the map appears is a baseline; a region that moves after,
        // by a gesture, an animation or a resize, pulses Region Changed, as does a turn.
        let turnedNow = state.rotation != rotationBefore
        let regionChanged = !created && (state.rect != baseline || turnedNow)
        let moved = applied || state.rect != previous || turnedNow

        // A turned map is drawn north up, around the whole turned view, and turned with it.
        let drawn = OrigamiMapProjection.drawn(state.rect, turned: state.rotation)
        let look = Look(size: Size2(width: size.width * (drawn.width / state.rect.width),
                                    height: size.height * (drawn.height / state.rect.height)),
                        style: OrigamiAnimation.integer(ctx.number(3)), showsPointsOfInterest: ctx.bool(4),
                        appearance: OrigamiAnimation.integer(ctx.number(5)))
        // A picture the host kept for the last request: Image Info sees it a frame late,
        // so only what it saw after the frame of the request counts.
        if let pending = state.pending, pending.frame < ctx.frameCount {
            let loaded = ctx.inputs[21].sizeValue
            if loaded == OrigamiMapViewRequest.unavailableSize {
                // Offline and failed snapshots are terminal until the region or style changes.
                state.failed = pending
                state.pending = nil
            } else if loaded.width > 0, loaded.height > 0 {
                state.shown = pending
                state.pending = nil
            }
        }
        let interacting = panning || pinching || state.coast != nil || state.zoom != nil || state.unturn != nil
        // Only a region that held still for a frame is drawn: the host is never asked per frame.
        if !interacting, !moved {
            func matches(_ picture: Picture?) -> Bool { picture.map { $0.rect == drawn && $0.look == look } ?? false }
            if !matches(state.pending), !matches(state.shown), !matches(state.failed) {
                state.failed = nil
                state.requests += 1
                let identity = ctx.text(22)
                let name = "ai:mapview:\(identity):\(state.token):\(state.requests)"
                state.pending = Picture(name: name, rect: drawn, look: look, frame: ctx.frameCount)
                ctx.effects.append(.origamiMapView(OrigamiMapViewRequest(
                    map: "\(identity):\(state.token)", name: name, rect: drawn, size: look.size,
                    style: look.style, showsPointsOfInterest: look.showsPointsOfInterest, appearance: look.appearance)))
            }
        }
        if interacting || moved || regionChanged { ctx.wantsNextFrame = true }

        // The span of a turned map is the north-up area around what is in view, as MapKit's.
        let region = OrigamiMapProjection.region(of: state.rect)
        let around = OrigamiMapProjection.bounds(of: state.rect, turned: state.rotation)
        ctx.outputs[0] = .bool(state.pending != nil)
        ctx.outputs[1] = .pulse(regionChanged)
        ctx.outputs[2] = .point(region.center)
        ctx.outputs[3] = .point(OrigamiMapProjection.region(of: around).span)
        // Locating User from when the map starts locating until it stops or a fix is lost;
        // the fix and the dot only while there is one.
        if locates {
            if state.reading != nil {
                state.fixed = true
                state.lost = false
            } else if state.fixed {
                state.fixed = false
                state.lost = true
            }
        }
        let fix = locates ? state.reading : nil
        ctx.outputs[4] = .bool(locates && !state.lost && !state.locationFailed)
        ctx.outputs[5] = .bool(fix != nil)
        ctx.outputs[6] = .point(fix ?? .zero)
        ctx.outputs[23] = .bool(fix != nil)
        if let fix {
            let point = OrigamiMapRect(x: OrigamiMapProjection.x(longitude: fix.y), y: OrigamiMapProjection.y(latitude: fix.x),
                                       width: 0, height: 0)
            let at = OrigamiMapProjection.placement(of: point, in: state.rect, size: size, turned: state.rotation)
            ctx.outputs[24] = .number((at.x - userDotSize / 2).clampedFinite)
            ctx.outputs[25] = .number((at.y - userDotSize / 2).clampedFinite)
        } else {
            ctx.outputs[24] = .number(0)
            ctx.outputs[25] = .number(0)
        }
        write(state.shown, at: 8, visible: state.rect, rotation: state.rotation, size: size, into: &ctx)
        write(state.pending, at: 13, visible: state.rect, rotation: state.rotation, size: size, into: &ctx)
        ctx.outputs[26] = .number(state.rotation)
        // MapKit's compass shows only on a turned map, in the top right corner.
        ctx.outputs[27] = .bool(ctx.bool(27) && state.rotation != 0)
        ctx.outputs[28] = .number((size.width - compassInset - compassSize).clampedFinite)
        // The scale follows the region every frame, as MapKit's does while the map moves.
        let bar = ctx.bool(6) ? scaleBar(of: state.rect, size: size, imperial: ctx.number(7).whole == 1) : nil
        ctx.outputs[18] = .bool(bar != nil)
        ctx.outputs[19] = .text(bar?.label ?? "")
        ctx.outputs[20] = .number((bar?.width ?? 0).clampedFinite)
        ctx.outputs[21] = .number((bar.map { $0.width / 2 } ?? 0).clampedFinite)
        ctx.outputs[22] = .number((bar?.meters ?? 0).clampedFinite)
        ctx.state = state
    }

    private static func clearOutputs(_ ctx: inout EvalContext) {
        ctx.outputs[0] = .bool(false)
        ctx.outputs[1] = .pulse(false)
        for index in [2, 3, 6] { ctx.outputs[index] = .point(.zero) }
        ctx.outputs[4] = .bool(false)
        ctx.outputs[5] = .bool(false)
        ctx.outputs[18] = .bool(false)
        ctx.outputs[23] = .bool(false)
        ctx.outputs[27] = .bool(false)
        for index in [8, 13, 19] { ctx.outputs[index] = .text("") }
        for index in [9, 10, 11, 12, 14, 15, 16, 17, 20, 21, 22, 24, 25, 26, 28] { ctx.outputs[index] = .number(0) }
    }

    private static func write(_ picture: Picture?, at index: Int, visible: OrigamiMapRect, rotation: Double, size: Size2,
                              into ctx: inout EvalContext) {
        guard let picture else {
            ctx.outputs[index] = .text("")
            for offset in 1...4 { ctx.outputs[index + offset] = .number(0) }
            return
        }
        let frame = OrigamiMapProjection.placement(of: picture.rect, in: visible, size: size, turned: rotation)
        ctx.outputs[index] = .text(picture.name)
        ctx.outputs[index + 1] = .number(frame.x.clampedFinite)
        ctx.outputs[index + 2] = .number(frame.y.clampedFinite)
        ctx.outputs[index + 3] = .number(frame.width.clampedFinite)
        ctx.outputs[index + 4] = .number(frame.height.clampedFinite)
    }

    /// Zooms by `factor` and turns by `degrees` clockwise about `anchor`, a point in the
    /// view, which keeps the place on the map under it.
    private static func zoom(_ state: inout State, by factor: Double, turning degrees: Double,
                             around anchor: Point2, size: Size2) {
        let held = OrigamiMapProjection.mapPoint(anchor, in: state.rect, size: size, turned: state.rotation)
        state.rotation = OrigamiMapProjection.normalized(state.rotation + degrees)
        let width = state.rect.width / factor, height = state.rect.height / factor
        let offset = OrigamiMapProjection.turn(Point2(x: anchor.x - size.width / 2, y: anchor.y - size.height / 2), by: -state.rotation)
        let midX = held.x - offset.x * width / size.width, midY = held.y - offset.y * height / size.height
        state.rect = OrigamiMapRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
    }

    /// Between two rects: the middle moves straight (the short way round the world) and
    /// the zoom changes evenly.
    static func interpolate(_ from: OrigamiMapRect, _ to: OrigamiMapRect, _ t: Double, size: Size2) -> OrigamiMapRect {
        var dx = to.midX - from.midX
        dx -= (dx / OrigamiMapProjection.world).rounded() * OrigamiMapProjection.world
        let midX = from.midX + dx * t, midY = from.midY + (to.midY - from.midY) * t
        let width = from.width * pow(to.width / from.width, t)
        let height = width * size.height / size.width
        return OrigamiMapRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
    }

    /// The parts an imported Map View adds to its view: the two pictures it shows (the one
    /// drawn last, and over it the next one while it loads), the pins over them (a view
    /// repeated once per row of a Map Pins patch, holding a marker, a picture and the
    /// callout a selected pin shows), the user location dot, the scale, the compass, the
    /// gestures that move it, select its pins and tap its compass, the conversions that find
    /// where touches land in it and the Image Info that says when a picture arrived. `patch`
    /// is returned with no literals set, for the importer; the Map Pins patch is among
    /// `nodes`, with no Annotations.
    public static func attach(to map: inout Layer, view: PatchNode) -> (patch: PatchNode, nodes: [PatchNode], cables: [Connection]) {
        func picture(_ name: String) -> Layer {
            var layer = Layer(name: name, kind: .image)
            layer.set(.absolute, .bool(true))
            layer.set(.contentMode, .text("Stretch"))
            return layer
        }
        let shown = picture("Map"), next = picture("Map (Loading)")
        var marker = Layer(name: "Marker", kind: .symbol)
        marker.set(.absolute, .bool(true))
        marker.set(.symbol, .text(OrigamiMapPins.markerSymbol))
        marker.set(.fill, .color(OrigamiMapPins.markerColor))
        marker.set(.size, .size(OrigamiMapPins.markerSize))
        var pinImage = picture("Pin Image")
        pinImage.set(.contentMode, .text("Fit"))
        let parts = OrigamiMapPins.callout()
        var pin = Layer(name: "Pin", kind: .view)
        pin.set(.absolute, .bool(true))
        pin.children = [marker, pinImage, parts.callout]
        let scale = scaleLayers()
        let user = userLocationLayer()
        let compass = compassLayers()
        map.children.insert(contentsOf: [shown, next, pin, user, scale.plate, compass.dial], at: 0)
        // MKMapView clips its tiles and is opaque before they arrive.
        map.set(.clips, .bool(true))
        if map.properties[.fill] == nil { map.set(.fill, .color(ColorValue(white: 0.93))) }

        func at(_ column: Double, _ row: Double) -> Point2 {
            Point2(x: view.position.x + column * 300, y: view.position.y + row * 200)
        }
        var patch = PatchNode(kind: kind, position: at(-1, 0), name: map.name, layerID: map.id)
        patch.inputs["identity"] = .text(patch.id.uuidString)
        let shownView = PatchNode.view(of: shown.id, position: at(1, 0))
        let nextView = PatchNode.view(of: next.id, position: at(1, 1))
        let pins = PatchNode(kind: OrigamiMapPins.kind, position: at(0, 3), name: "\(map.name) Pins")
        let pinView = PatchNode.view(of: pin.id, position: at(1, 2))
        let markerView = PatchNode.view(of: marker.id, position: at(1, 3))
        let pinImageView = PatchNode.view(of: pinImage.id, position: at(1, 4))
        let pan = PatchNode(kind: PatchKind.pan, position: at(-3, 0), layerID: map.id)
        let pinch = PatchNode(kind: PatchKind.pinch, position: at(-3, 1), layerID: map.id)
        let tap = PatchNode(kind: PatchKind.tap, position: at(-3, 2), inputs: ["taps": .number(2)], layerID: map.id)
        // DRMapView's click: on a pin it selects the pin and goes no further (no zoom); on the
        // map it deselects. The pin's Tap is deeper, so it wins the touch from the map's.
        // A tap on the callout is the callout's, and leaves the selection as it is.
        let pinTap = PatchNode(kind: PatchKind.tap, position: at(-1, 3), name: "\(map.name) Pin Tap", layerID: pin.id)
        let calloutTap = PatchNode(kind: PatchKind.tap, position: at(-1, 4), name: "\(map.name) Callout Tap",
                                   layerID: parts.bubble.id)
        let mapTap = PatchNode(kind: PatchKind.tap, position: at(-3, 3), name: "\(map.name) Tap", layerID: map.id)
        let calloutView = PatchNode.view(of: parts.callout.id, position: at(1, 5))
        let titleView = PatchNode.view(of: parts.title.id, position: at(1, 6))
        let subtitleView = PatchNode.view(of: parts.subtitle.id, position: at(1, 7))
        let userView = PatchNode.view(of: user.id, position: at(1, 12))
        let scaleView = PatchNode.view(of: scale.plate.id, position: at(1, 8))
        let scaleTextView = PatchNode.view(of: scale.text.id, position: at(1, 9))
        let scaleBarView = PatchNode.view(of: scale.bar.id, position: at(1, 10))
        let scaleSegmentView = PatchNode.view(of: scale.segment.id, position: at(1, 11))
        let compassView = PatchNode.view(of: compass.dial.id, position: at(1, 13))
        let needleView = PatchNode.view(of: compass.needle.id, position: at(1, 14))
        // The compass's Tap is deeper than the map's, so it wins a tap on the compass from
        // the map's taps and the pins under it; a drag from it still pans the map.
        let compassTap = PatchNode(kind: PatchKind.tap, position: at(-1, 5), name: "\(map.name) Compass Tap",
                                   layerID: compass.dial.id)
        func probe(_ x: Double, _ y: Double, row: Double) -> PatchNode {
            PatchNode(kind: "origamiConvertPosition", position: at(-2, row), name: "\(map.name) Touch Point",
                      inputs: ["position": .array([.number(x), .number(y), .number(0)]), "to": .text(map.id.uuidString)])
        }
        let origin = probe(0, 0, row: 3), unitX = probe(1, 0, row: 4), unitY = probe(0, 1, row: 5)
        let info = PatchNode(kind: "origamiImageInfo", position: at(0, 2), name: "\(map.name) Loaded")
        var cables: [Connection] = []
        func wire(_ from: PatchNode, _ output: String, _ to: PatchNode, _ input: String) {
            cables.append(Connection(from: PortRef(node: from.id, port: output), to: PortRef(node: to.id, port: input)))
        }
        wire(view, ViewOutput.width.rawValue, patch, "width")
        wire(view, ViewOutput.height.rawValue, patch, "height")
        wire(patch, "visible", view, LayerProperty.visible.rawValue)
        wire(pan, "panning", patch, "panning")
        wire(pan, "position", patch, "panPosition")
        wire(pan, "velocity", patch, "panVelocity")
        wire(pan, "translation", patch, "panTranslation")
        wire(pinch, "pinching", patch, "pinching")
        wire(pinch, "scale", patch, "pinchScale")
        wire(pinch, "center", patch, "pinchCenter")
        wire(pinch, "rotation", patch, "pinchRotation")
        wire(tap, "tapped", patch, "doubleTap")
        wire(tap, "position", patch, "tapPosition")
        wire(origin, "position", patch, "origin")
        wire(unitX, "position", patch, "unitX")
        wire(unitY, "position", patch, "unitY")
        wire(patch, "next", info, "image")
        wire(info, "size", patch, "loaded")
        for (target, prefix) in [(shownView, "image"), (nextView, "next")] {
            wire(patch, prefix, target, LayerProperty.image.rawValue)
            wire(patch, prefix + "X", target, ViewInput.Part.x.rawValue)
            wire(patch, prefix + "Y", target, ViewInput.Part.y.rawValue)
            wire(patch, prefix + "Width", target, ViewInput.Part.width.rawValue)
            wire(patch, prefix + "Height", target, ViewInput.Part.height.rawValue)
            wire(patch, "rotation", target, LayerProperty.rotation.rawValue)
        }
        wire(view, ViewOutput.width.rawValue, pins, "width")
        wire(view, ViewOutput.height.rawValue, pins, "height")
        wire(patch, "visibleCenter", pins, "center")
        wire(patch, "visibleSpan", pins, "span")
        wire(patch, "rotation", pins, "rotation")
        for target in [pinView, pinImageView] {
            wire(pins, "pinWidth", target, ViewInput.Part.width.rawValue)
            wire(pins, "pinHeight", target, ViewInput.Part.height.rawValue)
        }
        wire(pins, "pinX", pinView, ViewInput.Part.x.rawValue)
        wire(pins, "pinY", pinView, ViewInput.Part.y.rawValue)
        wire(pins, "showsMarker", markerView, LayerProperty.visible.rawValue)
        wire(pins, "image", pinImageView, LayerProperty.image.rawValue)
        wire(pins, "showsImage", pinImageView, LayerProperty.visible.rawValue)
        wire(pinTap, "tapped", pins, "pinTapped")
        wire(mapTap, "tapped", pins, "mapTapped")
        wire(tap, "tapped", pins, "mapDoubleTapped")
        wire(pins, "showsCallout", calloutView, LayerProperty.visible.rawValue)
        wire(pins, "title", titleView, LayerProperty.text.rawValue)
        wire(pins, "showsTitle", titleView, LayerProperty.visible.rawValue)
        wire(pins, "subtitle", subtitleView, LayerProperty.text.rawValue)
        wire(pins, "showsSubtitle", subtitleView, LayerProperty.visible.rawValue)
        wire(patch, "showsScale", scaleView, LayerProperty.visible.rawValue)
        wire(patch, "scaleText", scaleTextView, LayerProperty.text.rawValue)
        wire(patch, "scaleWidth", scaleBarView, ViewInput.Part.width.rawValue)
        wire(patch, "scaleSegment", scaleSegmentView, ViewInput.Part.width.rawValue)
        wire(patch, "showsUserLocation", userView, LayerProperty.visible.rawValue)
        wire(patch, "userX", userView, ViewInput.Part.x.rawValue)
        wire(patch, "userY", userView, ViewInput.Part.y.rawValue)
        wire(patch, "showsCompass", compassView, LayerProperty.visible.rawValue)
        wire(patch, "compassX", compassView, ViewInput.Part.x.rawValue)
        wire(patch, "rotation", needleView, LayerProperty.rotation.rawValue)
        wire(compassTap, "tapped", patch, "compassTap")
        var helpers = [shownView, nextView, pinView, markerView, pinImageView, calloutView, titleView, subtitleView,
                       scaleView, scaleTextView, scaleBarView, scaleSegmentView, userView, compassView, needleView, pins,
                       pan, pinch, tap, mapTap, pinTap, calloutTap, compassTap, origin, unitX, unitY, info]
        // The region lives beside the view. Free helpers belong inside it so a copy owns its whole graph.
        for index in helpers.indices where helpers[index].layerID == nil { helpers[index].home = map.id }
        return (patch, helpers, cables)
    }

    /// Show Compass's dial, over everything else on the map in its top right corner: a
    /// light disc holding a needle that turns with the map, its red point and N toward
    /// north. Hidden while the map points north or Show Compass is off, so it takes no
    /// touches then.
    static func compassLayers() -> (dial: Layer, needle: Layer) {
        var point = Layer(name: "North", kind: .symbol)
        point.set(.absolute, .bool(true))
        point.set(.position, .point(Point2(x: compassSize / 2 - 6, y: 3)))
        point.set(.size, .size(Size2(width: 12, height: 10)))
        point.set(.symbol, .text("arrowtriangle.up.fill"))
        point.set(.fill, .color(OrigamiMapPins.markerColor))
        var letter = Layer(name: "N", kind: .text)
        letter.set(.absolute, .bool(true))
        letter.set(.anchor, .point(Point2(x: 0.5, y: 0.5)))
        letter.set(.position, .point(Point2(x: 0, y: 2)))
        letter.set(.fontSize, .number(13))
        letter.set(.fontWeight, .number(700))
        letter.set(.textColor, .color(ColorValue(white: 0, alpha: 0.85)))
        letter.set(.singleLine, .bool(true))
        letter.set(.widthMode, .text("Auto"))
        letter.set(.heightMode, .text("Auto"))
        letter.set(.text, .text("N"))
        var needle = Layer(name: "Needle", kind: .view)
        needle.set(.absolute, .bool(true))
        needle.set(.size, .size(Size2(width: compassSize, height: compassSize)))
        needle.children = [point, letter]
        var dial = Layer(name: "Compass", kind: .view)
        dial.set(.absolute, .bool(true))
        dial.set(.position, .point(Point2(x: 0, y: compassInset)))
        dial.set(.size, .size(Size2(width: compassSize, height: compassSize)))
        dial.set(.fill, .color(ColorValue(white: 1, alpha: 0.85)))
        dial.set(.cornerRadius, .number(compassSize / 2))
        dial.set(.shadowColor, .color(.black))
        dial.set(.shadowOpacity, .number(0.2))
        dial.set(.shadowRadius, .number(3))
        dial.set(.visible, .bool(false))
        dial.children = [needle]
        return (dial, needle)
    }

    /// The user location dot, over the map and its pins and under the scale: a blue dot in
    /// a white ring with a soft shadow. It takes no touches (Enabled off), so the map's
    /// gestures and the pins under it still get them. Hidden until the map has a fix.
    static func userLocationLayer() -> Layer {
        var dot = Layer(name: "User Dot", kind: .view)
        dot.set(.absolute, .bool(true))
        dot.set(.position, .point(Point2(x: 3, y: 3)))
        dot.set(.size, .size(Size2(width: userDotSize - 6, height: userDotSize - 6)))
        dot.set(.fill, .color(userDotColor))
        dot.set(.cornerRadius, .number(userDotSize / 2 - 3))
        var ring = Layer(name: "User Location", kind: .view)
        ring.set(.absolute, .bool(true))
        ring.set(.size, .size(Size2(width: userDotSize, height: userDotSize)))
        ring.set(.fill, .color(.white))
        ring.set(.cornerRadius, .number(userDotSize / 2))
        ring.set(.shadowColor, .color(.black))
        ring.set(.shadowOpacity, .number(0.25))
        ring.set(.shadowRadius, .number(3))
        ring.set(.enabled, .bool(false))
        ring.set(.visible, .bool(false))
        ring.children = [dot]
        return ring
    }

    /// Show Scale's views, over the map and its pins in the top left corner: a light plate,
    /// which keeps the scale legible over any style, holding the distance and under it a bar
    /// of two segments, as MapKit's scale divides its own. The plate takes no touches
    /// (Enabled off), so pins under it can still be tapped and the map's gestures still
    /// reach the map. Hidden until Show Scale is on.
    static func scaleLayers() -> (plate: Layer, text: Layer, bar: Layer, segment: Layer) {
        let ink = ColorValue(white: 0, alpha: 0.85)
        var text = Layer(name: "Scale Text", kind: .text)
        text.set(.fontSize, .number(11))
        text.set(.fontWeight, .number(600))
        text.set(.textColor, .color(ink))
        text.set(.singleLine, .bool(true))
        text.set(.widthMode, .text("Auto"))
        text.set(.heightMode, .text("Auto"))
        text.set(.text, .text(""))
        var segment = Layer(name: "Scale Segment", kind: .view)
        segment.set(.absolute, .bool(true))
        segment.set(.size, .size(Size2(width: 0, height: 4)))
        segment.set(.fill, .color(ink))
        var bar = Layer(name: "Scale Bar", kind: .view)
        bar.set(.size, .size(Size2(width: 0, height: 4)))
        bar.set(.fill, .color(.white))
        bar.set(.strokeColor, .color(ink))
        bar.set(.strokeWidth, .number(1))
        bar.children = [segment]
        var plate = Layer(name: "Scale", kind: .view)
        plate.set(.absolute, .bool(true))
        plate.set(.position, .point(Point2(x: scaleInset, y: scaleInset)))
        plate.set(.layout, .text("Stack"))
        plate.set(.axis, .text("Vertical"))
        plate.set(.spacing, .number(3))
        plate.set(.paddingHorizontal, .number(scalePadding))
        plate.set(.paddingVertical, .number(4))
        plate.set(.widthMode, .text("Auto"))
        plate.set(.heightMode, .text("Auto"))
        plate.set(.fill, .color(ColorValue(white: 1, alpha: 0.85)))
        plate.set(.cornerRadius, .number(5))
        plate.set(.enabled, .bool(false))
        plate.set(.visible, .bool(false))
        plate.children = [text, bar]
        return (plate, text, bar, segment)
    }
}

extension StandardPatches {
    static let origamiMapView = OrigamiMapView.definition
}
