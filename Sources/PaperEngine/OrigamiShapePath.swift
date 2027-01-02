import CoreGraphics
import PaperModel

/// Path::computeBounds rejects the entire contour for an arc or quadratic, even though
/// the renderer can draw both. measureShape treats a flat box as empty on both axes.
func origamiShapeSize(_ value: Value) -> CGSize {
    for command in value.arrayValue {
        guard case let .object(fields) = command else { continue }
        switch fields["op"]?.textValue {
        case "arc", "quad": return .zero
        default: break
        }
    }
    let box = origamiShapePath(value).boundingBoxOfPath
    return box.isEmpty ? .zero : box.size
}

package func origamiShapePath(_ value: Value, fitting bounds: CGRect? = nil) -> CGPath {
    let path = CGMutablePath()
    guard case let .array(commands) = value else { return path }
    func point(_ value: Value?) -> CGPoint {
        let p = value?.pointValue ?? .zero
        return CGPoint(x: p.x.clampedFinite, y: p.y.clampedFinite)
    }
    for command in commands {
        guard case let .object(fields) = command else { continue }
        switch fields["op"]?.textValue {
        case "move": path.move(to: point(fields["position"]))
        case "line": path.addLine(to: point(fields["position"]))
        case "curve":
            path.addCurve(to: point(fields["position"]), control1: point(fields["first"]), control2: point(fields["second"]))
        case "quad":
            path.addQuadCurve(to: point(fields["position"]), control: point(fields["first"]))
        case "close": path.closeSubpath()
        case "arc":
            let first = point(fields["first"]), second = point(fields["second"]), angles = point(fields["angles"])
            // CGPathFromPath uses the box's width for both axes and reverses arcs ending past 360°.
            let radius = (second.x - first.x) / 2
            let center = CGPoint(x: second.x - radius, y: second.y - (second.y - first.y) / 2)
            let clockwise = angles.x + angles.y > 360
            let end = angles.x + (clockwise ? 360 - angles.y : angles.y)
            path.addArc(center: center, radius: radius, startAngle: angles.x / 180 * .pi,
                        endAngle: end / 180 * .pi, clockwise: clockwise)
        case "ellipse":
            let center = point(fields["position"]), size = point(fields["size"])
            path.addEllipse(in: CGRect(x: center.x - abs(size.x) / 2, y: center.y - abs(size.y) / 2,
                                       width: abs(size.x), height: abs(size.y)))
        case "triangle":
            path.move(to: point(fields["first"]))
            path.addLine(to: point(fields["second"]))
            path.addLine(to: point(fields["third"]))
            path.closeSubpath()
        default: break
        }
    }
    guard let bounds, !bounds.isEmpty else { return path }
    let box = path.boundingBoxOfPath
    guard !box.isEmpty else { return path }
    var transform = CGAffineTransform(scaleX: bounds.width / box.width, y: bounds.height / box.height)
        .translatedBy(x: -box.minX, y: -box.minY)
    return path.copy(using: &transform) ?? path
}
