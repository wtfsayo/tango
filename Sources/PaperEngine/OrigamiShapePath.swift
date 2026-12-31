import CoreGraphics
import PaperModel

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
            let width = second.x - first.x, height = second.y - first.y
            guard width != 0, height != 0 else { continue }
            let transform = CGAffineTransform(translationX: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
                .scaledBy(x: width / 2, y: height / 2)
            let start = angles.x * .pi / 180, sweep = angles.y * .pi / 180
            path.addArc(center: .zero, radius: 1, startAngle: start, endAngle: start + sweep,
                        clockwise: sweep < 0, transform: transform)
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
