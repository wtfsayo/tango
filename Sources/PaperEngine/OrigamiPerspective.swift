import PaperModel
import QuartzCore

extension ResolvedLayer {
    // DRLayerPropertyConfigurator: only the outer group supplies a camera. A plain
    // group flattens its children, so the next perspective group starts afresh.
    package var perspectiveCamera: CATransform3D {
        let distance = value(.perspective).numberValue
        guard distance > 0, (1 / distance).isFinite else { return CATransform3DIdentity }
        func vector(_ property: LayerProperty) -> SIMD3<Double> {
            let v = value(property).arrayValue
            guard v.count == 3 else { return .zero }
            return .init(v[0].numberValue.clampedFinite, v[1].numberValue.clampedFinite, v[2].numberValue.clampedFinite)
        }
        var t = CATransform3DIdentity
        t.m34 = -1 / distance
        t = Self.rotated(t, by: vector(.cameraRotation))
        let origin = vector(.cameraOrigin)
        return CATransform3DTranslate(t, -origin.x, -origin.y, -origin.z)
    }

    package static func rotated(_ base: CATransform3D, by degrees: SIMD3<Double>) -> CATransform3D {
        let radians = Double.pi / 180
        var t = base
        if abs(degrees.x) > Double.ulpOfOne { t = CATransform3DRotate(t, radians * degrees.x, 1, 0, 0) }
        if abs(degrees.y) > Double.ulpOfOne { t = CATransform3DRotate(t, radians * degrees.y, 0, 1, 0) }
        if abs(degrees.z) > Double.ulpOfOne { t = CATransform3DRotate(t, radians * degrees.z, 0, 0, 1) }
        return t
    }

    /// `transformFromRenderLayerProperties`' scale step: each axis of `axes`, a non-finite
    /// one taken as 1, skipped while every axis `FloatsEqual` 1.
    package static func scaled(_ base: CATransform3D, by axes: SIMD3<Double>) -> CATransform3D {
        let s = SIMD3(axes.x.isFinite ? axes.x : 1, axes.y.isFinite ? axes.y : 1, axes.z.isFinite ? axes.z : 1)
        func one(_ v: Double) -> Bool {
            let difference = abs(v - 1)
            return difference < .ulpOfOne * abs(v + 1) || difference < .leastNormalMagnitude
        }
        guard !(one(s.x) && one(s.y) && one(s.z)) else { return base }
        return CATransform3DScale(base, s.x, s.y, s.z)
    }

    // The depth is already in zPosition. Never add it again in the local transform.
    package var perspectiveChildTransform: CATransform3D {
        let rotation = SIMD3(rotationX.clampedFinite, rotationY.clampedFinite, self.rotation.clampedFinite)
        return Self.scaled(Self.rotated(CATransform3DIdentity, by: rotation), by: scaleAxes)
    }

    var cameraPlane: PerspectivePlane {
        let pivot = CGPoint(x: pivot.x * size.width, y: pivot.y * size.height)
        return PerspectivePlane(transform: perspectiveCamera, anchor: pivot, anchorZ: 0, position: pivot, depth: 0)
    }

    func projected(in parent: PerspectivePlane) -> PerspectivePlane {
        let anchor = CGPoint(x: pivot.x * size.width, y: pivot.y * size.height)
        return PerspectivePlane(transform: perspectiveChildTransform, anchor: anchor, anchorZ: pivotZ,
                                position: CGPoint(x: origin.x + anchor.x, y: origin.y + anchor.y),
                                depth: positionZ, parent: parent)
    }
}

/// A layer plane through any number of unflattened perspective groups. Snapshots
/// project its corners; picking solves the inverse on the same local z = 0 plane.
package struct PerspectivePlane {
    private let matrix: CATransform3D

    package init(transform: CATransform3D, anchor: CGPoint, anchorZ: CGFloat, position: CGPoint,
                 depth: CGFloat, parent: PerspectivePlane? = nil) {
        var t = CATransform3DTranslate(transform, -anchor.x, -anchor.y, -anchorZ)
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(position.x, position.y, depth))
        matrix = parent.map { CATransform3DConcat(t, $0.matrix) } ?? t
    }

    package func project(_ point: CGPoint) -> CGPoint? {
        let t = matrix
        let w = t.m14 * point.x + t.m24 * point.y + t.m44
        guard w.isFinite, w > 1e-9 else { return nil }
        let x = (t.m11 * point.x + t.m21 * point.y + t.m41) / w
        let y = (t.m12 * point.x + t.m22 * point.y + t.m42) / w
        return x.isFinite && y.isFinite ? CGPoint(x: x, y: y) : nil
    }

    func local(_ point: CGPoint) -> CGPoint? {
        let t = matrix
        let a = t.m11 - point.x * t.m14, b = t.m21 - point.x * t.m24
        let c = t.m12 - point.y * t.m14, d = t.m22 - point.y * t.m24
        let dx = point.x * t.m44 - t.m41, dy = point.y * t.m44 - t.m42
        let det = a * d - b * c
        guard abs(det) > 1e-12 else { return nil }
        let p = CGPoint(x: (dx * d - dy * b) / det, y: (a * dy - c * dx) / det)
        return p.x.isFinite && p.y.isFinite && t.m14 * p.x + t.m24 * p.y + t.m44 > 1e-9 ? p : nil
    }
}
