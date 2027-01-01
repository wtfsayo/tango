import CoreGraphics
import CoreImage
import Foundation
import QuartzCore
import PaperEngine

/// Draws layer trees the way snapshots need: Core Animation's offscreen `render(in:)`
/// ignores perspective transforms, so imported Origami layers are projected with Core
/// Image and substituted for the duration of the render. The live layer tree is left as
/// it was: every substitution is undone before `render` returns.
enum PerspectiveSnapshot {
    /// The most pixels either side of an offscreen projected image may have.
    static let maxDimension = 4096
    private static let defaultColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static let shadowContent = "Origami shadow content"

    private static func needsShadowPlate(_ layer: CALayer) -> Bool {
        guard layer.shadowOpacity > 0, layer.shadowPath != nil, layer.opacity == 1 else { return false }
        let fill = layer.backgroundColor ?? layer.sublayers?.first(where: { $0.name == shadowContent })?.backgroundColor
        guard let alpha = fill?.alpha else { return false }
        return alpha > 0 && alpha < 1
    }

    /// A regular layer flattens its children (including their Z positions) and mask
    /// onto its own plane before applying its transform. At anchor Z zero, m33 alone
    /// cannot move that plane, but prevents render(in:) from seeing the XY transform.
    private static func planarTransform(_ layer: CALayer) -> CATransform3D? {
        var t = layer.transform
        guard t.m33 != 1, layer.anchorPointZ == 0, !(layer is CATransformLayer) else { return nil }
        t.m33 = 1
        return CATransform3DIsAffine(t) ? t : nil
    }

    private static func maskNeedsAffineScale(_ layer: CALayer) -> Bool {
        if planarTransform(layer) != nil { return true }
        if let mask = layer.mask, maskNeedsAffineScale(mask) { return true }
        for child in layer.sublayers ?? [] where !child.isHidden {
            if maskNeedsAffineScale(child) { return true }
        }
        return false
    }

    private static func needsProxies(_ layer: CALayer) -> Bool {
        if layer is CATransformLayer { return true }
        if let mask = layer.mask, maskNeedsAffineScale(mask) { return true }
        for child in layer.sublayers ?? [] where !child.isHidden {
            if isProjected(child) || planarTransform(child) != nil || needsShadowPlate(child) || needsProxies(child) { return true }
        }
        return false
    }

    /// A depth-only scale is non-affine but does not project the layer's plane.
    static func isProjected(_ layer: CALayer) -> Bool {
        let t = layer.transform
        guard t.m14.isFinite, t.m24.isFinite, t.m34.isFinite, t.m43.isFinite, t.m44.isFinite else { return false }
        return t.m14 != 0 || t.m24 != 0 || t.m34 != 0 || t.m43 != 0 || t.m44 != 1
    }

    /// Draws `layer` into `context`, whose CTM already maps `layer`'s coordinate space at
    /// `scale` pixels per point.
    static func render(_ layer: CALayer, in context: CGContext, scale: CGFloat, colorSpace: CGColorSpace? = nil) {
        guard scale.isFinite, scale > 0, needsProxies(layer) else {
            layer.render(in: context)
            return
        }
        let session = Session(colorSpace: colorSpace ?? defaultColorSpace)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            session.restore()
            CATransaction.commit()
        }
        if layer is CATransformLayer {
            session.cameraProxy(layer, scale: scale).render(in: context)
        } else {
            session.installProxies(in: layer, scale: scale)
            layer.render(in: context)
        }
    }

    /// The projected corners of `layer`'s bounds, in its superlayer's coordinates, from
    /// the layer's actual `CATransform3D`, anchor and position. Y points down, as in the
    /// document's layer tree.
    static func projectedCorners(of layer: CALayer) -> [CGPoint]? {
        let bounds = layer.bounds
        let corners = [
            CGPoint(x: bounds.minX, y: bounds.minY),
            CGPoint(x: bounds.maxX, y: bounds.minY),
            CGPoint(x: bounds.maxX, y: bounds.maxY),
            CGPoint(x: bounds.minX, y: bounds.maxY),
        ]
        var result: [CGPoint] = []
        result.reserveCapacity(4)
        for corner in corners {
            guard let point = project(corner, of: layer) else { return nil }
            result.append(point)
        }
        return result
    }

    private static func project(_ corner: CGPoint, of layer: CALayer) -> CGPoint? {
        let bounds = layer.bounds
        let t = layer.transform
        let anchorX = bounds.origin.x + layer.anchorPoint.x * bounds.width
        let anchorY = bounds.origin.y + layer.anchorPoint.y * bounds.height
        let x = corner.x - anchorX
        let y = corner.y - anchorY
        let z = -layer.anchorPointZ
        let px = x * t.m11 + y * t.m21 + z * t.m31 + t.m41
        let py = x * t.m12 + y * t.m22 + z * t.m32 + t.m42
        let pw = x * t.m14 + y * t.m24 + z * t.m34 + t.m44
        guard px.isFinite, py.isFinite, pw.isFinite, abs(pw) > 1e-9 else { return nil }
        let projectedX = px / pw + layer.position.x
        let projectedY = py / pw + layer.position.y
        guard projectedX.isFinite, projectedY.isFinite else { return nil }
        return CGPoint(x: projectedX, y: projectedY)
    }

    /// How far past its bounds a layer can draw (stroke and shadow), bounded.
    private static func margin(for layer: CALayer) -> CGFloat {
        var reach = layer.borderWidth
        if let shape = layer as? CAShapeLayer, shape.strokeColor != nil { reach += shape.lineWidth / 2 }
        if layer.shadowOpacity > 0 {
            reach += layer.shadowRadius * 2 + max(abs(layer.shadowOffset.width), abs(layer.shadowOffset.height))
        }
        guard reach.isFinite, reach > 0 else { return 0 }
        return min(reach, 256)
    }

    /// A resolution that keeps an offscreen image within `maxDimension`.
    private static func fittedScale(_ wanted: CGFloat, size: CGSize) -> CGFloat {
        let side = max(size.width, size.height)
        guard wanted.isFinite, wanted > 0, side.isFinite, side > 0 else { return 1 }
        let cap = CGFloat(maxDimension - 1) / side
        let scale = min(wanted, cap)
        return scale.isFinite && scale > 0 ? scale : 1 / side
    }

    /// A rough magnification hint for choosing a projected layer's source resolution.
    private static func affineScale(of layer: CALayer) -> CGFloat {
        let t = layer.transform
        let scale = max(hypot(t.m11, t.m12), hypot(t.m21, t.m22))
        guard scale.isFinite, scale > 0 else { return 1 }
        return min(max(scale, 0.1), 4)
    }

    private final class Session {
        private let colorSpace: CGColorSpace
        private var saved: [(layer: CALayer, sublayers: [CALayer]?)] = []
        private var savedIDs: Set<ObjectIdentifier> = []
        private var shadows: [(layer: CALayer, opacity: Float)] = []
        private var transforms: [(layer: CALayer, transform: CATransform3D)] = []

        init(colorSpace: CGColorSpace) {
            self.colorSpace = colorSpace
        }

        func replaceSublayers(of layer: CALayer, with sublayers: [CALayer]) {
            let id = ObjectIdentifier(layer)
            if savedIDs.insert(id).inserted {
                saved.append((layer, layer.sublayers))
            }
            layer.sublayers = sublayers
        }

        func restore() {
            for item in transforms { item.layer.transform = item.transform }
            for shadow in shadows { shadow.layer.shadowOpacity = shadow.opacity }
            for item in saved.reversed() {
                item.layer.sublayers = item.sublayers
            }
            saved.removeAll()
            savedIDs.removeAll()
        }

        private func preparePlane(_ layer: CALayer) {
            if let affine = PerspectiveSnapshot.planarTransform(layer) {
                transforms.append((layer, layer.transform))
                layer.transform = affine
            }
        }

        private func prepareMask(_ layer: CALayer) {
            preparePlane(layer)
            if let mask = layer.mask { prepareMask(mask) }
            for child in layer.sublayers ?? [] where !child.isHidden { prepareMask(child) }
        }

        /// Replaces every projected descendant of `parent` with an affine proxy in its
        /// place, keeping sibling order (and so back-to-front compositing).
        func installProxies(in parent: CALayer, scale: CGFloat) {
            if let mask = parent.mask { prepareMask(mask) }
            guard let children = parent.sublayers, !children.isEmpty else { return }
            var updated: [CALayer]?
            for (index, child) in children.enumerated() {
                if !child.isHidden {
                    if child is CATransformLayer {
                        if updated == nil { updated = Array(children.prefix(index)) }
                        updated?.append(cameraProxy(child, scale: scale))
                        continue
                    } else if PerspectiveSnapshot.isProjected(child) {
                        if let proxy = projectedProxy(for: child, destinationScale: scale) {
                            if updated == nil { updated = Array(children.prefix(index)) }
                            updated?.append(proxy)
                            continue
                        }
                    } else {
                        preparePlane(child)
                        let childScale = scale * PerspectiveSnapshot.affineScale(of: child)
                        installProxies(in: child, scale: childScale)
                        if PerspectiveSnapshot.needsShadowPlate(child), let plate = shadowPlate(child, scale: childScale) {
                            if updated == nil { updated = Array(children.prefix(index)) }
                            updated?.append(plate)
                            shadows.append((child, child.shadowOpacity))
                            child.shadowOpacity = 0
                        }
                    }
                }
                updated?.append(child)
            }
            if let updated { replaceSublayers(of: parent, with: updated) }
        }

        /// render(in:) ignores shadowPath and attenuates the shadow by the fill's
        /// alpha a second time. Draw just the shadow, with the caster off the bitmap.
        private func shadowPlate(_ layer: CALayer, scale: CGFloat) -> CALayer? {
            guard let path = layer.shadowPath, let color = layer.shadowColor,
                  let ink = color.copy(alpha: color.alpha * CGFloat(layer.shadowOpacity)) else { return nil }
            let bounds = layer.bounds
            let reach = PerspectiveSnapshot.margin(for: layer)
            let rect = bounds.insetBy(dx: -reach, dy: -reach)
            let width = ceil(rect.width * scale), height = ceil(rect.height * scale)
            guard width >= 1, height >= 1, width <= CGFloat(maxDimension), height <= CGFloat(maxDimension),
                  let bitmap = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                         space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let sx = width / rect.width, sy = height / rect.height
            bitmap.translateBy(x: -width, y: height)
            bitmap.scaleBy(x: sx, y: -sy)
            bitmap.translateBy(x: -rect.minX, y: -rect.minY)
            bitmap.setShadow(offset: CGSize(width: width + layer.shadowOffset.width * sx, height: -layer.shadowOffset.height * sy),
                             blur: layer.shadowRadius * scale * 2, color: ink)
            bitmap.addPath(path)
            bitmap.fillPath()
            guard let image = bitmap.makeImage() else { return nil }
            let plate = CALayer()
            plate.bounds = rect
            plate.anchorPoint = CGPoint(x: (layer.anchorPoint.x * bounds.width + reach) / rect.width,
                                        y: (layer.anchorPoint.y * bounds.height + reach) / rect.height)
            plate.position = layer.position
            plate.transform = layer.transform
            plate.zPosition = layer.zPosition
            plate.contents = image
            return plate
        }

        // render(in:) flattens a CATransformLayer before applying its camera. Project
        // each leaf instead, stopping at ordinary groups, which really do flatten.
        func cameraProxy(_ group: CALayer, scale: CGFloat) -> CALayer {
            func pivot(_ layer: CALayer) -> CGPoint {
                CGPoint(x: layer.bounds.minX + layer.bounds.width * layer.anchorPoint.x,
                        y: layer.bounds.minY + layer.bounds.height * layer.anchorPoint.y)
            }
            let result = CALayer()
            result.bounds = group.bounds
            result.position = group.position
            result.anchorPoint = group.anchorPoint
            result.zPosition = group.zPosition
            result.opacity = group.opacity
            func append(_ parent: CALayer, camera: PerspectivePlane, opacity: Float) {
                for child in parent.sublayers ?? [] where !child.isHidden {
                    let plane = PerspectivePlane(transform: child.transform, anchor: pivot(child), anchorZ: child.anchorPointZ,
                                                 position: child.position, depth: child.zPosition, parent: camera)
                    if child is CATransformLayer {
                        append(child, camera: plane, opacity: opacity * child.opacity)
                    } else if let proxy = projectedProxy(for: child, destinationScale: scale, plane: plane) {
                        proxy.opacity *= opacity
                        proxy.zPosition = 0
                        result.addSublayer(proxy)
                    }
                }
            }
            let anchor = pivot(group)
            append(group, camera: PerspectivePlane(transform: group.sublayerTransform, anchor: anchor, anchorZ: 0,
                                                   position: anchor, depth: 0), opacity: 1)
            return result
        }

        private func projectedProxy(for layer: CALayer, destinationScale: CGFloat, plane: PerspectivePlane? = nil) -> CALayer? {
            let bounds = layer.bounds
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { return nil }
            let reach = PerspectiveSnapshot.margin(for: layer)
            let rect = bounds.insetBy(dx: -reach, dy: -reach)
            guard rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 else { return nil }

            let corners = [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY),
            ]
            var projected: [CGPoint] = []
            projected.reserveCapacity(4)
            for corner in corners {
                let point = if let plane { plane.project(corner) } else { PerspectiveSnapshot.project(corner, of: layer) }
                guard let point else { return nil }
                projected.append(point)
            }
            let xs = projected.map(\.x), ys = projected.map(\.y)
            guard let rawMinX = xs.min(), let rawMaxX = xs.max(),
                  let rawMinY = ys.min(), let rawMaxY = ys.max() else { return nil }
            guard rawMinX.isFinite, rawMaxX.isFinite, rawMinY.isFinite, rawMaxY.isFinite else { return nil }
            // A pixel of padding keeps antialiased edges from landing on the crop.
            let pad: CGFloat = 0.5
            let bbox = CGRect(x: rawMinX - pad, y: rawMinY - pad,
                              width: rawMaxX - rawMinX + pad * 2, height: rawMaxY - rawMinY + pad * 2)
            guard bbox.width.isFinite, bbox.height.isFinite, bbox.width > 0, bbox.height > 0 else { return nil }

            let destScale = PerspectiveSnapshot.fittedScale(destinationScale, size: bbox.size)
            let destWidth = max(1, Int((bbox.width * destScale).rounded(.up)))
            let destHeight = max(1, Int((bbox.height * destScale).rounded(.up)))
            guard destWidth <= PerspectiveSnapshot.maxDimension, destHeight <= PerspectiveSnapshot.maxDimension else { return nil }
            let destX = CGFloat(destWidth) / bbox.width
            let destY = CGFloat(destHeight) / bbox.height

            let projectedWidth = max(
                hypot(projected[1].x - projected[0].x, projected[1].y - projected[0].y),
                hypot(projected[2].x - projected[3].x, projected[2].y - projected[3].y)
            )
            let projectedHeight = max(
                hypot(projected[3].x - projected[0].x, projected[3].y - projected[0].y),
                hypot(projected[2].x - projected[1].x, projected[2].y - projected[1].y)
            )
            let magnification = max(projectedWidth / rect.width, projectedHeight / rect.height)
            let clampedMagnification = magnification.isFinite ? min(max(magnification, 1), 4) : 1
            let sourceScale = PerspectiveSnapshot.fittedScale(destinationScale * clampedMagnification, size: rect.size)
            let sourceWidth = max(1, Int((rect.width * sourceScale).rounded(.up)))
            let sourceHeight = max(1, Int((rect.height * sourceScale).rounded(.up)))
            guard sourceWidth <= PerspectiveSnapshot.maxDimension, sourceHeight <= PerspectiveSnapshot.maxDimension else { return nil }
            let sourceX = CGFloat(sourceWidth) / rect.width
            let sourceY = CGFloat(sourceHeight) / rect.height

            // Nested projected layers become proxies in this layer's local coordinates
            // before the layer is drawn into its own image.
            installProxies(in: layer, scale: sourceScale)

            guard let bitmap = CGContext(
                data: nil, width: sourceWidth, height: sourceHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return nil }
            // Layer coordinates are y-down in Tango's tree; map them to an upright image
            // whose top-left corner is the projected rectangle's top-left corner.
            bitmap.translateBy(x: 0, y: CGFloat(sourceHeight))
            bitmap.scaleBy(x: sourceX, y: -sourceY)
            bitmap.translateBy(x: -rect.minX, y: -rect.minY)
            let opacity = layer.opacity
            if opacity != 1 { layer.opacity = 1 }
            layer.render(in: bitmap)
            if opacity != 1 { layer.opacity = opacity }
            guard let source = bitmap.makeImage() else { return nil }

            guard let filter = CIFilter(name: "CIPerspectiveTransform") else { return nil }
            filter.setValue(CIImage(cgImage: source), forKey: kCIInputImageKey)
            func destination(_ point: CGPoint) -> CIVector {
                CIVector(x: (point.x - bbox.minX) * destX, y: (bbox.maxY - point.y) * destY)
            }
            filter.setValue(destination(projected[0]), forKey: "inputTopLeft")
            filter.setValue(destination(projected[1]), forKey: "inputTopRight")
            filter.setValue(destination(projected[2]), forKey: "inputBottomRight")
            filter.setValue(destination(projected[3]), forKey: "inputBottomLeft")
            guard let output = filter.outputImage else { return nil }
            let extent = CGRect(x: 0, y: 0, width: CGFloat(destWidth), height: CGFloat(destHeight))
            guard let warped = PerspectiveSnapshot.context.createCGImage(
                output.cropped(to: extent), from: extent, format: .RGBA8, colorSpace: colorSpace
            ) else { return nil }

            let proxy = CALayer()
            proxy.anchorPoint = .zero
            proxy.bounds = CGRect(origin: .zero, size: bbox.size)
            proxy.position = bbox.origin
            proxy.transform = CATransform3DIdentity
            proxy.contents = warped
            proxy.contentsGravity = .resize
            proxy.contentsScale = destScale
            proxy.masksToBounds = false
            proxy.opacity = opacity
            proxy.zPosition = layer.zPosition
            proxy.name = layer.name
            return proxy
        }
    }
}
