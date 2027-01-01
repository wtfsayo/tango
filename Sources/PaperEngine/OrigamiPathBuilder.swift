import PaperModel

/// Origami's PathBuilder (xplat/diamond/foundation/foundation/path_builder.cpp), producing
/// Tango's path commands. Shape patches that build their path from it publish exactly these
/// elements, so a trim, a Union or a fitted Shape layer sees the same contour Origami draws.
struct OrigamiPathBuilder {
    /// PathBuilder::arcTo's quarter-circle handle, 4/3 (√2 − 1).
    static let arcHandle = 0.552284749

    private(set) var commands: [Value] = []
    /// The end of the last element; a close leaves it where it was.
    private var cursor = Point2.zero

    mutating func move(to point: Point2) {
        commands.append(.object(["op": .text("move"), "position": .point(point)]))
        cursor = point
    }

    mutating func line(to point: Point2) {
        commands.append(.object(["op": .text("line"), "position": .point(point)]))
        cursor = point
    }

    mutating func curve(_ first: Point2, _ second: Point2, to point: Point2) {
        commands.append(.object(["op": .text("curve"), "first": .point(first), "second": .point(second), "position": .point(point)]))
        cursor = point
    }

    mutating func close() {
        commands.append(.object(["op": .text("close")]))
    }

    /// A quarter ellipse from the cursor to `point`, leaving horizontally unless `invert`.
    mutating func arc(to point: Point2, invert: Bool) {
        let c = Self.arcHandle, dx = point.x - cursor.x, dy = point.y - cursor.y
        if invert {
            curve(Point2(x: cursor.x, y: cursor.y + c * dy), Point2(x: cursor.x + (1 - c) * dx, y: cursor.y + dy), to: point)
        } else {
            curve(Point2(x: cursor.x + c * dx, y: cursor.y), Point2(x: cursor.x + dx, y: cursor.y + (1 - c) * dy), to: point)
        }
    }

    /// PathBuilder::ellipse: four quarters from the right of `center`, then a close.
    mutating func ellipse(center: Point2, axes: Point2) {
        move(to: Point2(x: center.x + axes.x, y: center.y))
        arc(to: Point2(x: center.x, y: center.y + axes.y), invert: true)
        arc(to: Point2(x: center.x - axes.x, y: center.y), invert: false)
        arc(to: Point2(x: center.x, y: center.y - axes.y), invert: true)
        arc(to: Point2(x: center.x + axes.x, y: center.y), invert: false)
        close()
    }

    /// PathBuilder::circle, an ellipse with both axes `radius`. A negative radius mirrors it.
    mutating func circle(center: Point2, radius: Double) {
        ellipse(center: center, axes: Point2(x: radius, y: radius))
    }

    /// PathBuilder::roundRect from the top-left `origin`. The radius is
    /// std::min(std::min(w / 2, h / 2), radius), unclamped below zero; Swift's `min` picks
    /// the same operand as std::min, NaN included.
    mutating func roundRect(origin: Point2, size: Point2, radius: Double) {
        let r = min(min(size.x / 2, size.y / 2), radius)
        let x = origin.x, y = origin.y, w = size.x, h = size.y
        move(to: Point2(x: x + r, y: y))
        line(to: Point2(x: x + w - r, y: y))
        arc(to: Point2(x: x + w, y: y + r), invert: false)
        line(to: Point2(x: x + w, y: y + h - r))
        arc(to: Point2(x: x + w - r, y: y + h), invert: true)
        line(to: Point2(x: x + r, y: y + h))
        arc(to: Point2(x: x, y: y + h - r), invert: false)
        line(to: Point2(x: x, y: y + r))
        arc(to: Point2(x: x + r, y: y), invert: true)
        close()
    }
}
