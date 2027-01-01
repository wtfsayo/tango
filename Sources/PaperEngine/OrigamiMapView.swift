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
    /// farther than the whole world, kept between the poles, its middle within one world.
    public static func limited(_ rect: OrigamiMapRect, in size: Size2) -> OrigamiMapRect {
        let maximum = world / Swift.max(size.width, size.height)
        var scale = rect.width / size.width
        if !scale.isFinite || scale < minimumScale { scale = minimumScale }
        scale = Swift.min(scale, Swift.max(maximum, minimumScale))
        let width = size.width * scale, height = size.height * scale
        var midX = rect.midX.isFinite ? rect.midX : world / 2
        midX -= (midX / world).rounded(.down) * world
        let midY = rect.midY.isFinite ? rect.midY : world / 2
        let clampedY = height >= world ? world / 2 : Swift.min(Swift.max(midY, height / 2), world - height / 2)
        return OrigamiMapRect(x: midX - width / 2, y: clampedY - height / 2, width: width, height: height)
    }

    /// `MKCoordinateRegionForMapRect`: the coordinate at the rect's middle, latitude in X and
    /// longitude in Y, and the degrees it spans.
    public static func region(of rect: OrigamiMapRect) -> (center: Point2, span: Point2) {
        var lon = longitude(x: rect.midX)
        lon -= ((lon + 180) / 360).rounded(.down) * 360
        let span = Point2(x: latitude(y: rect.y) - latitude(y: rect.y + rect.height), y: rect.width / world * 360)
        return (Point2(x: latitude(y: rect.midY), y: lon), span)
    }

    /// Where a picture of the map in `picture` sits in a view of `size` showing `visible`,
    /// in the view's points from its top left: the copy of the picture nearest the view,
    /// as the map repeats east and west.
    public static func placement(of picture: OrigamiMapRect, in visible: OrigamiMapRect, size: Size2) -> OrigamiMapRect {
        let offset = picture.midX - visible.midX
        let left = picture.x - (offset / world).rounded() * world
        let sx = size.width / visible.width, sy = size.height / visible.height
        return OrigamiMapRect(x: (left - visible.x) * sx, y: (picture.y - visible.y) * sy,
                              width: picture.width * sx, height: picture.height * sy)
    }
}

/// An imported Origami Map View (MapViewLayerPatch, builtin 7029): Tango keeps the map's
/// visible region, moves it with the view's Pan, Pinch and double Tap, and shows pictures
/// of it that the host draws once the region settles (`OrigamiMapViewRequest`). Its first
/// seven outputs are MapViewLayerPatch's, which Origami reads back from a live MKMapView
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

    /// One map: MapViewLayerPatch's state and the MKMapView's, per loop row.
    struct State: Sendable {
        var token = UUID().uuidString
        var rect: OrigamiMapRect
        var size: Size2
        var center: Value
        var span: Value
        var pan: Point2?
        var pinch: Double?
        var coast: Point2?
        var zoom: Zoom?
        var shown: Picture?
        var pending: Picture?
        var failed: Picture?
        var requests = 0
    }

    /// The view's coordinates from screen points, measured by converting three points
    /// into it: nil before the first layout, or for a view scaled to nothing.
    struct Affine {
        let origin: Point2, ex: Point2, ey: Point2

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
        }

        func point(_ p: Point2) -> Point2 { origin + ex * p.x + ey * p.y }
        func vector(_ v: Point2) -> Point2 { ex * v.x + ey * v.y }
    }

    public static let definition = PatchDefinition(
        kind: kind, name: "Map View", category: .media,
        summary: "An imported Origami Map View: keeps the region a map shows, pans and zooms it with the view's gestures, and reports it back.",
        inputs: [
            PortSpec("enable", "Enable", .bool, .bool(true)),
            PortSpec("center", "Map Center", .point, .point(defaultCenter)),
            PortSpec("span", "Map Span", .point, .point(defaultSpan)),
            PortSpec("style", "Map Style", .number, .number(0), options: ["Standard", "Hybrid", "Satellite"]),
            PortSpec("showPOI", "Show POI", .bool, .bool(true)),
            PortSpec("appearance", "Appearance", .number, .number(0), options: ["Default", "Light", "Dark"]),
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
        ]
    ) { ctx in OrigamiMapView.evaluate(&ctx) }

    static func evaluate(_ ctx: inout EvalContext) {
        let enabled = ctx.bool(0)
        let size = Size2(width: ctx.number(6), height: ctx.number(7))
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
                    // A map that is resized keeps its middle and its zoom.
                    let scale = existing.rect.width / existing.size.width
                    let resized = OrigamiMapRect(x: existing.rect.midX - size.width * scale / 2,
                                                 y: existing.rect.midY - size.height * scale / 2,
                                                 width: size.width * scale, height: size.height * scale)
                    existing.rect = OrigamiMapProjection.limited(resized, in: size)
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

        let affine = Affine(ctx.inputs[16], ctx.inputs[17], ctx.inputs[18])
        let panning = ctx.bool(8), pinching = ctx.bool(11)
        func move(by delta: Point2) {
            state.rect.x -= delta.x * state.rect.width / size.width
            state.rect.y -= delta.y * state.rect.height / size.height
        }
        if panning, let affine {
            let here = affine.point(ctx.point(9))
            if let last = state.pan { move(by: here - last) }
            state.pan = here
            state.coast = nil
            state.zoom = nil
        } else if state.pan != nil {
            state.pan = nil
            if let affine {
                let velocity = affine.vector(ctx.point(10))
                let speed = (velocity.x * velocity.x + velocity.y * velocity.y).squareRoot()
                if speed.isFinite, speed >= coastStopSpeed { state.coast = velocity }
            }
        }
        if pinching, let affine {
            let scale = ctx.number(12)
            if let last = state.pinch, last > 0, scale > 0, scale.isFinite, scale != last {
                zoom(&state.rect, by: scale / last, around: affine.point(ctx.point(13)), size: size)
            }
            state.pinch = scale
            state.coast = nil
            state.zoom = nil
        } else {
            state.pinch = nil
        }
        if !panning, !pinching {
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
            // DRMapView's double click: the region centers on the point and its span halves.
            if ctx.pulse(14), let affine {
                let point = affine.point(ctx.point(15))
                let target = OrigamiMapRect(
                    x: state.rect.x + point.x * state.rect.width / size.width - state.rect.width / 4,
                    y: state.rect.y + point.y * state.rect.height / size.height - state.rect.height / 4,
                    width: state.rect.width / 2, height: state.rect.height / 2)
                state.zoom = Zoom(from: state.rect, to: OrigamiMapProjection.limited(target, in: size), elapsed: 0)
                state.coast = nil
            }
        }
        state.rect = OrigamiMapProjection.limited(state.rect, in: size)
        // The first report after the map appears is a baseline; a region that moves after,
        // by a gesture, an animation or a resize, pulses Region Changed.
        let regionChanged = !created && state.rect != baseline
        let moved = applied || state.rect != previous

        // A picture the host kept for the last request: Image Info sees it a frame late,
        // so only what it saw after the frame of the request counts.
        let look = Look(size: size, style: ctx.number(3).whole, showsPointsOfInterest: ctx.bool(4),
                        appearance: ctx.number(5).whole)
        if let pending = state.pending, pending.frame < ctx.frameCount {
            let loaded = ctx.inputs[19].sizeValue
            if loaded == OrigamiMapViewRequest.unavailableSize {
                // Offline and failed snapshots are terminal until the region or style changes.
                state.failed = pending
                state.pending = nil
            } else if loaded.width > 0, loaded.height > 0 {
                state.shown = pending
                state.pending = nil
            }
        }
        let interacting = panning || pinching || state.coast != nil || state.zoom != nil
        // Only a region that held still for a frame is drawn: the host is never asked per frame.
        if !interacting, !moved {
            func matches(_ picture: Picture?) -> Bool { picture.map { $0.rect == state.rect && $0.look == look } ?? false }
            if !matches(state.pending), !matches(state.shown), !matches(state.failed) {
                state.failed = nil
                state.requests += 1
                let identity = ctx.text(20)
                let name = "ai:mapview:\(identity):\(state.token):\(state.requests)"
                state.pending = Picture(name: name, rect: state.rect, look: look, frame: ctx.frameCount)
                ctx.effects.append(.origamiMapView(OrigamiMapViewRequest(
                    map: "\(identity):\(state.token)", name: name, rect: state.rect, size: size,
                    style: look.style, showsPointsOfInterest: look.showsPointsOfInterest, appearance: look.appearance)))
            }
        }
        if interacting || moved || regionChanged { ctx.wantsNextFrame = true }

        let region = OrigamiMapProjection.region(of: state.rect)
        ctx.outputs[0] = .bool(state.pending != nil)
        ctx.outputs[1] = .pulse(regionChanged)
        ctx.outputs[2] = .point(region.center)
        ctx.outputs[3] = .point(region.span)
        ctx.outputs[4] = .bool(false)
        ctx.outputs[5] = .bool(false)
        ctx.outputs[6] = .point(.zero)
        write(state.shown, at: 8, visible: state.rect, size: size, into: &ctx)
        write(state.pending, at: 13, visible: state.rect, size: size, into: &ctx)
        ctx.state = state
    }

    private static func clearOutputs(_ ctx: inout EvalContext) {
        ctx.outputs[0] = .bool(false)
        ctx.outputs[1] = .pulse(false)
        for index in [2, 3, 6] { ctx.outputs[index] = .point(.zero) }
        ctx.outputs[4] = .bool(false)
        ctx.outputs[5] = .bool(false)
        for index in [8, 13] { ctx.outputs[index] = .text("") }
        for index in [9, 10, 11, 12, 14, 15, 16, 17] { ctx.outputs[index] = .number(0) }
    }

    private static func write(_ picture: Picture?, at index: Int, visible: OrigamiMapRect, size: Size2,
                              into ctx: inout EvalContext) {
        guard let picture else {
            ctx.outputs[index] = .text("")
            for offset in 1...4 { ctx.outputs[index + offset] = .number(0) }
            return
        }
        let frame = OrigamiMapProjection.placement(of: picture.rect, in: visible, size: size)
        ctx.outputs[index] = .text(picture.name)
        ctx.outputs[index + 1] = .number(frame.x.clampedFinite)
        ctx.outputs[index + 2] = .number(frame.y.clampedFinite)
        ctx.outputs[index + 3] = .number(frame.width.clampedFinite)
        ctx.outputs[index + 4] = .number(frame.height.clampedFinite)
    }

    /// Zooms by `factor` about `anchor`, a point in the view, which keeps its place.
    static func zoom(_ rect: inout OrigamiMapRect, by factor: Double, around anchor: Point2, size: Size2) {
        let ax = rect.x + anchor.x * rect.width / size.width
        let ay = rect.y + anchor.y * rect.height / size.height
        let width = rect.width / factor, height = rect.height / factor
        rect = OrigamiMapRect(x: ax - anchor.x * width / size.width, y: ay - anchor.y * height / size.height,
                              width: width, height: height)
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
    /// repeated once per row of a Map Pins patch, holding a marker and a picture), the
    /// gestures that move it, the conversions that find where touches land in it and the
    /// Image Info that says when a picture arrived. `patch` is returned with no literals
    /// set, for the importer; the Map Pins patch is among `nodes`, with no Annotations.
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
        var pin = Layer(name: "Pin", kind: .view)
        pin.set(.absolute, .bool(true))
        pin.children = [marker, pinImage]
        map.children.insert(contentsOf: [shown, next, pin], at: 0)
        // MKMapView clips its tiles and is opaque before they arrive.
        map.set(.clips, .bool(true))
        if map.properties[.fill] == nil { map.set(.fill, .color(ColorValue(white: 0.93))) }

        func at(_ column: Double, _ row: Double) -> Point2 {
            Point2(x: view.position.x + column * 300, y: view.position.y + row * 200)
        }
        var patch = PatchNode(kind: kind, position: at(-1, 0), name: map.name)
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
        wire(pinch, "pinching", patch, "pinching")
        wire(pinch, "scale", patch, "pinchScale")
        wire(pinch, "center", patch, "pinchCenter")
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
        }
        wire(view, ViewOutput.width.rawValue, pins, "width")
        wire(view, ViewOutput.height.rawValue, pins, "height")
        wire(patch, "visibleCenter", pins, "center")
        wire(patch, "visibleSpan", pins, "span")
        for target in [pinView, pinImageView] {
            wire(pins, "pinWidth", target, ViewInput.Part.width.rawValue)
            wire(pins, "pinHeight", target, ViewInput.Part.height.rawValue)
        }
        wire(pins, "pinX", pinView, ViewInput.Part.x.rawValue)
        wire(pins, "pinY", pinView, ViewInput.Part.y.rawValue)
        wire(pins, "showsMarker", markerView, LayerProperty.visible.rawValue)
        wire(pins, "image", pinImageView, LayerProperty.image.rawValue)
        wire(pins, "showsImage", pinImageView, LayerProperty.visible.rawValue)
        return (patch, [shownView, nextView, pinView, markerView, pinImageView, pins, pan, pinch, tap, origin, unitX, unitY, info], cables)
    }
}

extension StandardPatches {
    static let origamiMapView = OrigamiMapView.definition
}
