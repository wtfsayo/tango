import CoreGraphics
import Foundation
import QuartzCore
import Testing
@testable import PaperEngine
import PaperModel
@testable import PaperRender

/// Origami's `transformFromRenderLayerProperties`: perspective from the screen width,
/// rotation X then Y then Z, then scale, then a Z translation.
private func origamiTransform(
    rotationX: Double, rotationY: Double, rotationZ: Double, scale: Double, positionZ: Double, screenWidth: Double
) -> CATransform3D {
    var transform = CATransform3DIdentity
    transform.m34 = -1.0 / screenWidth
    let radians = Double.pi / 180
    if rotationX != 0 { transform = CATransform3DRotate(transform, rotationX * radians, 1, 0, 0) }
    if rotationY != 0 { transform = CATransform3DRotate(transform, rotationY * radians, 0, 1, 0) }
    if rotationZ != 0 { transform = CATransform3DRotate(transform, rotationZ * radians, 0, 0, 1) }
    if scale != 1 { transform = CATransform3DScale(transform, scale, scale, scale) }
    if positionZ != 0 { transform = CATransform3DTranslate(transform, 0, 0, positionZ) }
    return transform
}

private func close(_ a: CATransform3D, _ b: CATransform3D, tolerance: Double = 1e-9) -> Bool {
    let pairs: [(CGFloat, CGFloat)] = [
        (a.m11, b.m11), (a.m12, b.m12), (a.m13, b.m13), (a.m14, b.m14),
        (a.m21, b.m21), (a.m22, b.m22), (a.m23, b.m23), (a.m24, b.m24),
        (a.m31, b.m31), (a.m32, b.m32), (a.m33, b.m33), (a.m34, b.m34),
        (a.m41, b.m41), (a.m42, b.m42), (a.m43, b.m43), (a.m44, b.m44),
    ]
    return pairs.allSatisfy { abs(Double($0.0) - Double($0.1)) <= tolerance }
}

@Suite struct OrigamiTransformTests {
    private func view(_ properties: [LayerProperty: Value], imported: Bool) -> Layer {
        var layer = Layer(name: "Card", kind: .view, properties: properties)
        if imported { layer.origamiTransform = true }
        return layer
    }

    private func screen(_ children: [Layer], width: Double = 375, height: Double = 667) -> Layer {
        Layer(kind: .screen, properties: [.size: .size(Size2(width: width, height: height))], children: children)
    }

    private func rendered(_ layer: Layer, in screen: Layer) -> CALayer {
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen))
        return renderer.layer(for: layer.id)!
    }

    @Test func nestedPerspectiveSharesOneCameraForPaintingAndPicking() throws {
        let card = view([.position: .point(.init(x: 60, y: 45)), .positionZ: .number(50),
                         .size: .size(.init(width: 10, height: 10)), .fill: .color(.black)], imported: true)
        var nested = view([.perspective: .number(25)], imported: true)
        nested.children = [card]
        var group = view([.perspective: .number(100), .rotation: .number(80)], imported: true)
        group.children = [nested]
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        func draw(_ group: Layer, black: Double, white: Double) throws {
            let root = screen([group], width: 100, height: 100)
            let tree = ResolvedLayer(root)
            renderer.render(tree)
            let container = try #require(renderer.layer(for: group.id))
            let inner = try #require(renderer.layer(for: nested.id))
            let content = try #require(renderer.layer(for: card.id))
            #expect(container is CATransformLayer)
            #expect(CATransform3DIsIdentity(container.transform))
            #expect(CATransform3DIsIdentity(inner.sublayerTransform))
            #expect(content.zPosition == 50 && CATransform3DIsIdentity(content.transform))
            let image = try #require(renderer.snapshot(layer: root.id))
            #expect(pixel(image, x: Int(black), y: 50).red < 15)
            #expect(pixel(image, x: Int(white), y: 50).red > 240)
            #expect(tree.hitTest(.init(x: black, y: 50)).first == card.id)
            #expect(!tree.hitTest(.init(x: white, y: 50)).contains(card.id))
            #expect(content.superlayer === inner && inner.superlayer === container)
        }
        try draw(group, black: 80, white: 65)
        group.set(.cameraOrigin, .array([.number(10), .number(0), .number(0)]))
        try draw(group, black: 55, white: 80)
        group.set(.cameraRotation, .array([.number(0), .number(0), .number(180)]))
        try draw(group, black: 35, white: 55)
        group.set(.perspective, .number(0))
        try draw(group, black: 65, white: 80)
    }

    @Test func parentDepthScalesARotatedChildBeforeProjection() throws {
        let child = view([.position: .point(.init(x: 30, y: 30)), .size: .size(.init(width: 40, height: 40)),
                          .rotationX: .number(30), .fill: .color(.black)], imported: true)
        var parent = view([.perspective: .number(100), .scaleZ: .number(3)], imported: true)
        parent.children = [child]
        var group = view([.perspective: .number(100)], imported: true)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        // The bottom edge is 20 cos(30°) below center and 10 points forward.
        // Scaling its depth from 10 to 30 moves its projection from y ≈ 69 to y ≈ 75.
        for depth in [3.0, 1.0] {
            parent.set(.scaleZ, .number(depth))
            group.children = [parent]
            let root = screen([group], width: 100, height: 100)
            let tree = ResolvedLayer(root)
            renderer.render(tree)
            let drawn = try #require(renderer.layer(for: parent.id))
            #expect(Double(drawn.transform.m33) == depth)
            let image = try #require(renderer.snapshot(layer: root.id))
            #expect((pixel(image, x: 50, y: 72).red < 15) == (depth == 3))
            #expect(tree.hitTest(.init(x: 50, y: 72)).contains(child.id) == (depth == 3))
        }
    }

    @Test func fractionalPivotIsPlacedDirectlyFromTheAnchor() throws {
        for imported in [false, true] {
            let card = view([
                .size: .size(Size2(width: 304, height: 587)),
                .anchor: .point(Point2(x: 0.5, y: 0.5)), .pivot: .point(Point2(x: 0.5, y: 0.9)),
            ], imported: imported)
            let runtime = Runtime(document: Document(screen: screen([card])))
            runtime.tick(dt: 0)
            let renderer = LayerRenderer()
            renderer.render(runtime.resolved)
            let layer = try #require(renderer.layer(for: card.id))
            #expect(layer.position.x == 187.5)
            #expect(layer.position.y == (imported ? 568.3 : 40 + 587 * 0.9))
        }
    }

    @Test func importedTransformMatchesOrigamiPerspectiveAndProjectionOrder() {
        let layer = view([
            .rotationX: .number(20), .rotationY: .number(35), .rotation: .number(10),
            .scale: .number(1.5), .positionZ: .number(40),
        ], imported: true)
        let calayer = rendered(layer, in: screen([layer]))
        let transform = calayer.transform

        // The Z translation is composed last, which folds m33 into m34: after rotation
        // X then Y then scale, m33 is scale·cos(y)·cos(x), so m34 = -1/width times that.
        let composedM34 = -1.0 / 375 * 1.5 * cos(35 * Double.pi / 180) * cos(20 * Double.pi / 180)
        #expect(abs(Double(transform.m34) - composedM34) < 1e-12)
        let expected = origamiTransform(rotationX: 20, rotationY: 35, rotationZ: 10, scale: 1.5, positionZ: 40, screenWidth: 375)
        #expect(close(transform, expected))
        // Pinned values of the composed matrix: rotation X, then Y, then Z, then scale,
        // then the Z translation (which also folds m34 into m44).
        #expect(abs(Double(transform.m11) - 1.210061) < 1e-5)
        #expect(abs(Double(transform.m13) - (-0.707109)) < 1e-5)
        #expect(abs(Double(transform.m33) - 1.154627) < 1e-5)
        #expect(abs(Double(transform.m43) - 46.185068) < 1e-5)
        #expect(abs(Double(transform.m44) - 0.876840) < 1e-5)
        // The same rotations applied in the reverse order give a different matrix.
        var reversed = CATransform3DIdentity
        reversed.m34 = -1.0 / 375
        reversed = CATransform3DRotate(reversed, 10 * .pi / 180, 0, 0, 1)
        reversed = CATransform3DRotate(reversed, 35 * .pi / 180, 0, 1, 0)
        reversed = CATransform3DRotate(reversed, 20 * .pi / 180, 1, 0, 0)
        reversed = CATransform3DScale(reversed, 1.5, 1.5, 1.5)
        reversed = CATransform3DTranslate(reversed, 0, 0, 40)
        #expect(!close(transform, reversed, tolerance: 1e-3))
        #expect(calayer.zPosition == 40)
    }

    @Test func zRotationWithUniformScaleKeepsDepthWithoutPerspective() {
        let layer = view([.rotation: .number(30), .scale: .number(2)], imported: true)
        let transform = rendered(layer, in: screen([layer])).transform
        #expect(transform.m34 == 0)
        #expect(transform.m33 == 2)
        #expect(!CATransform3DIsAffine(transform))
        #expect(abs(Double(transform.m11) - 2 * cos(30 * .pi / 180)) < 1e-9)
        #expect(abs(Double(transform.m12) - 2 * sin(30 * .pi / 180)) < 1e-9)
        #expect(abs(Double(transform.m21) + 2 * sin(30 * .pi / 180)) < 1e-9)
        #expect(abs(Double(transform.m22) - 2 * cos(30 * .pi / 180)) < 1e-9)
    }

    @Test func importedRotationUsesTheRoundedRadiansPerDegreeFactor() {
        let layer = view([.rotation: .number(350)], imported: true)
        let transform = rendered(layer, in: screen([layer])).transform
        // Multiplying by pi before dividing by 180 rounds this angle differently.
        let expected = CATransform3DRotate(CATransform3DIdentity, (Double.pi / 180) * 350, 0, 0, 1)
        #expect(transform.m12 == expected.m12)
    }

    @Test func residualRotationStillProjectsTheLayer() {
        let residual = 3.3855825590216453e-6
        let turned = view([.rotationY: .number(residual), .rotation: .number(90)], imported: true)
        let transform = rendered(turned, in: screen([turned])).transform
        let expected = origamiTransform(rotationX: 0, rotationY: residual, rotationZ: 90,
                                        scale: 1, positionZ: 0, screenWidth: 375)
        #expect(close(transform, expected, tolerance: 1e-14))
    }

    @Test func softwareSnapshotScalesTheMaskedPlaneAndRestoresDepth() throws {
        let card = view([.position: .point(.init(x: 40, y: 40)), .size: .size(.init(width: 20, height: 20)),
                         .scale: .number(2), .fill: .color(.black)], imported: true)
        var root = screen([card], width: 100, height: 100)
        root.set(.fill, .color(.white))
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        let layer = try #require(renderer.layer(for: card.id))
        let mask = CALayer()
        mask.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        mask.position = CGPoint(x: 10, y: 10)
        mask.backgroundColor = CGColor(gray: 0, alpha: 1)
        mask.transform = CATransform3DMakeScale(2, 2, 2)
        layer.mask = mask
        let image = try #require(renderer.snapshot(layer: root.id))
        // Both scales contribute to the 32-point span of the mask.
        #expect(pixel(image, x: 36, y: 50).red < 20)
        #expect(pixel(image, x: 32, y: 50).red > 235)
        #expect(layer.transform.m33 == 2)
        #expect(mask.transform.m33 == 2)
        #expect(layer.mask === mask)
    }

    @Test func nativeLayersKeepTheirOwnAffineTransform() {
        let properties: [LayerProperty: Value] = [
            .rotationX: .number(20), .rotationY: .number(35), .rotation: .number(10),
            .scale: .number(1.5), .positionZ: .number(40),
        ]
        let native = view(properties, imported: false)
        let calayer = rendered(native, in: screen([native]))
        let transform = calayer.transform
        let x = 20 * Double.pi / 180, y = 35 * Double.pi / 180, z = 10 * Double.pi / 180
        let cx = cos(x), sx = sin(x), cy = cos(y), sy = sin(y), cz = cos(z), sz = sin(z)
        #expect(transform.m34 == 0)
        #expect(transform.m43 == 0)
        #expect(transform.m44 == 1)
        // Trigonometric products differ in the last bits between the module and the test.
        func near(_ actual: CGFloat, _ wanted: Double) -> Bool { abs(Double(actual) - wanted) < 1e-12 }
        #expect(near(transform.m11, 1.5 * (cy * cz + sy * sx * sz)))
        #expect(near(transform.m12, 1.5 * cx * sz))
        #expect(near(transform.m13, 1.5 * (-sy * cz + cy * sx * sz)))
        #expect(near(transform.m21, 1.5 * (-cy * sz + sy * sx * cz)))
        #expect(near(transform.m22, 1.5 * cx * cz))
        #expect(near(transform.m23, 1.5 * (sy * sz + cy * sx * cz)))
        #expect(near(transform.m31, 1.5 * sy * cx))
        #expect(near(transform.m32, -1.5 * sx))
        #expect(near(transform.m33, 1.5 * cy * cx))
        #expect(calayer.zPosition == 40)

        // The same layer opted in gets Origami's perspective instead.
        let imported = view(properties, imported: true)
        let importedTransform = rendered(imported, in: screen([imported])).transform
        let composedM34 = -1.0 / 375 * 1.5 * cos(y) * cos(x)
        #expect(near(importedTransform.m34, composedM34))
        #expect(!close(importedTransform, transform, tolerance: 1e-3))
    }

    @Test func zPositionTranslatesAlongZAndTurnsOnPerspective() {
        let layer = view([.positionZ: .number(60)], imported: true)
        let calayer = rendered(layer, in: screen([layer], width: 500, height: 500))
        let transform = calayer.transform
        #expect(transform.m34 == -1.0 / 500)
        #expect(transform.m43 == 60)
        #expect(abs(Double(transform.m44) - (1 - 60.0 / 500)) < 1e-12)
        #expect(transform.m33 == 1)
        #expect(calayer.zPosition == 60)
    }

    @Test func perspectiveFollowsTheScreenWidthNotTheLayerWidth() {
        let layer = view([.rotationY: .number(30), .size: .size(Size2(width: 100, height: 100))], imported: true)
        let transform = rendered(layer, in: screen([layer], width: 1000, height: 800)).transform
        // Rotation Y composes m33 = cos(30°), and m34 carries it: -cos(30°)/1000, not -1/1000.
        #expect(abs(Double(transform.m34) - (-cos(30 * Double.pi / 180) / 1000)) < 1e-12)
        #expect(!CATransform3DIsAffine(transform))
    }

    @Test func importedLayerAtRestDrawsOverTheChildBehindIt() throws {
        let back = view([.position: .point(Point2(x: 50, y: 50)), .size: .size(Size2(width: 100, height: 100)),
                         .fill: .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 1))], imported: true)
        let front = view([.position: .point(Point2(x: 50, y: 50)), .size: .size(Size2(width: 100, height: 100)),
                          .rotationY: .number(3.3855825590216453e-6),
                          .fill: .color(ColorValue(red: 0, green: 0, blue: 1, alpha: 1))], imported: true)
        // Back first, front last: the last child is drawn on top, as Origami draws it.
        let root = screen([back, front], width: 200, height: 200)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        let image = try #require(renderer.snapshot(layer: root.id))
        let middle = pixel(image, x: image.width / 2, y: image.height / 2)
        #expect(middle.blue > 200 && middle.red < 40, "expected the front layer on top, got \(middle)")
    }

    @Test func onlyPerspectiveTransformsTakeProjectedPath() {
        let native = view([.rotationX: .number(20), .rotationY: .number(35), .positionZ: .number(40)], imported: false)
        let nativeLayer = rendered(native, in: screen([native]))
        #expect(!PerspectiveSnapshot.isProjected(nativeLayer))

        let imported = view([.rotationY: .number(20)], imported: true)
        let importedLayer = rendered(imported, in: screen([imported]))
        #expect(PerspectiveSnapshot.isProjected(importedLayer))

        let resting = view([.rotation: .number(30), .scale: .number(2)], imported: true)
        let restingLayer = rendered(resting, in: screen([resting]))
        #expect(!PerspectiveSnapshot.isProjected(restingLayer))
    }

    @Test func importedBordersStraddleTheEdgeWithoutUnclippingChildren() throws {
        var card = view([
            .position: .point(.init(x: 20, y: 20)), .size: .size(.init(width: 40, height: 40)),
            .strokeColor: .color(.black), .strokeWidth: .number(6), .clips: .bool(true),
        ], imported: true)
        card.children = [view([.position: .point(.init(x: -10, y: 0)), .size: .size(.init(width: 20, height: 40)),
                               .fill: .color(.black)], imported: true)]
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        for (alignment, left) in [(Layer.BorderPosition.center, 17), (.outside, 14), (.inside, 20)] {
            card.origamiBorderPosition = alignment
            let root = screen([card], width: 80, height: 80)
            renderer.render(ResolvedLayer(root))
            let image = try #require(renderer.snapshot(layer: root.id))
            #expect(pixel(image, x: left - 1, y: 40).red == 255)
            #expect(pixel(image, x: left, y: 40).red == 0)
            #expect(pixel(image, x: 79 - left, y: 40).red == 0)
            #expect(pixel(image, x: 80 - left, y: 40).red == 255)
            #expect(pixel(image, x: 73 - left, y: 40).red == 255)
        }
    }

    @Test func borderedTranslucentCardsCastAnOpaquePathShadowInSnapshots() throws {
        var card = view([
            .position: .point(Point2(x: 10, y: 10)), .size: .size(Size2(width: 60, height: 60)),
            .fill: .color(ColorValue(white: 1, alpha: 0.5)), .strokeWidth: .number(1),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.4)), .shadowRadius: .number(1),
            .shadowOffset: .point(.zero), .clips: .bool(true),
        ], imported: true)
        card.children = [view([.size: .size(Size2(width: 4, height: 4))], imported: true)]
        var root = screen([card], width: 80, height: 80)
        root.set(.fill, .color(.white))
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        let live = try #require(renderer.layer(for: card.id))
        let parent = try #require(live.superlayer)
        let image = try #require(renderer.snapshot(layer: root.id))
        // 50% white over 40% black over white, not a 20% alpha-derived shadow.
        #expect(abs(Int(pixel(image, x: 40, y: 40).red) - 204) <= 2)
        #expect(pixel(image, x: 2, y: 40).red == 255)
        #expect(live.shadowOpacity == 0.4)
        #expect(parent.sublayers == [live])
        card.set(.strokeWidth, .number(0))
        root.children = [card]
        renderer.render(ResolvedLayer(root))
        #expect(live.shadowPath == nil)
        let composite = try #require(renderer.snapshot(layer: root.id))
        #expect(abs(Int(pixel(composite, x: 40, y: 40).red) - 230) <= 2)
    }

    @Test func importedPerspectiveProjectsPixelsOffscreenAndRestoresLiveLayers() throws {
        let marker = Layer(name: "Marker", kind: .view, properties: [
            .position: .point(.zero), .anchor: .point(.zero),
            .size: .size(Size2(width: 8, height: 8)),
            .fill: .color(ColorValue(red: 0, green: 1, blue: 0, alpha: 1)),
        ])
        let cornerMark = Layer(name: "Corner", kind: .view, properties: [
            .position: .point(.zero), .anchor: .point(.zero),
            .size: .size(Size2(width: 20, height: 20)),
            .fill: .color(ColorValue(red: 0, green: 1, blue: 0, alpha: 1)),
        ])
        var card = view([
            .position: .point(Point2(x: 105, y: 100)),
            .anchor: .point(Point2(x: 0.4, y: 0.3)),
            .pivot: .point(Point2(x: 0.25, y: 0.75)),
            .size: .size(Size2(width: 80, height: 80)),
            .rotationX: .number(15), .rotationY: .number(40), .positionZ: .number(20),
            .fill: .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 1)),
        ], imported: true)
        card.children = [cornerMark]
        let root = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 200, height: 200)),
            .fill: .color(ColorValue(red: 0, green: 0, blue: 1, alpha: 1)),
        ], children: [marker, card])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        let rootLayer = try #require(renderer.layer(for: root.id))
        let cardLayer = try #require(renderer.layer(for: card.id))
        let beforeTransform = cardLayer.transform
        let beforePosition = cardLayer.position
        let beforeAnchor = cardLayer.anchorPoint
        let beforeAnchorZ = cardLayer.anchorPointZ
        let beforeZ = cardLayer.zPosition
        let beforeOpacity = cardLayer.opacity
        let beforeSublayers = rootLayer.sublayers ?? []
        let cardSublayers = cardLayer.sublayers ?? []

        let image = try #require(renderer.snapshot(layer: root.id))
        let markerTop = pixel(image, x: 4, y: 4)
        #expect(markerTop.green > 200 && markerTop.red < 80)
        func sample(_ point: CGPoint) -> (red: UInt8, green: UInt8, blue: UInt8) {
            pixel(image, x: Int(point.x.rounded()), y: Int(point.y.rounded()))
        }
        let corners = try #require(PerspectiveSnapshot.projectedCorners(of: cardLayer))
        let centroid = CGPoint(
            x: corners.map(\.x).reduce(0, +) / 4,
            y: corners.map(\.y).reduce(0, +) / 4
        )
        for (index, corner) in corners.enumerated() {
            let inside = CGPoint(x: corner.x + (centroid.x - corner.x) * 0.06,
                                 y: corner.y + (centroid.y - corner.y) * 0.06)
            let color = sample(inside)
            if index == 0 {
                #expect(color.green > 180 && color.red < 80, "expected the card's top-left marker projected at \(inside), got \(color)")
            } else {
                #expect(color.red > 180 && color.blue < 80, "expected projected card at \(inside), got \(color)")
            }
            let dx = corner.x - centroid.x, dy = corner.y - centroid.y
            let length = max(hypot(dx, dy), 1)
            let outside = CGPoint(x: corner.x + dx / length * 8, y: corner.y + dy / length * 8)
            let outer = sample(outside)
            #expect(outer.blue > 180 && outer.red < 80, "expected background outside projection at \(outside), got \(outer)")
        }
        let center = sample(centroid)
        #expect(center.red > 180 && center.blue < 80, "expected projected card at centroid, got \(center)")

        #expect(CATransform3DEqualToTransform(cardLayer.transform, beforeTransform))
        #expect(cardLayer.position == beforePosition)
        #expect(cardLayer.anchorPoint == beforeAnchor)
        #expect(cardLayer.anchorPointZ == beforeAnchorZ)
        #expect(cardLayer.zPosition == beforeZ)
        #expect(cardLayer.opacity == beforeOpacity)
        #expect(cardLayer.superlayer === rootLayer)
        #expect(cardLayer.sublayers?.count == cardSublayers.count)
        #expect(rootLayer.sublayers?.count == beforeSublayers.count)
        #expect(rootLayer.sublayers?.first === beforeSublayers.first)
        #expect(rootLayer.sublayers?.last === cardLayer)
    }

    @Test func projectedSiblingsCompositeBackToFrontAndRestoreOrder() throws {
        let back = view([
            .position: .point(Point2(x: 100, y: 100)), .anchor: .point(Point2(x: 0.5, y: 0.5)),
            .size: .size(Size2(width: 140, height: 100)), .rotationY: .number(30),
            .fill: .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 1)),
        ], imported: true)
        let front = view([
            .position: .point(Point2(x: 100, y: 100)), .anchor: .point(Point2(x: 0.5, y: 0.5)),
            .size: .size(Size2(width: 60, height: 60)), .rotationY: .number(-20),
            .fill: .color(ColorValue(red: 0, green: 0, blue: 1, alpha: 1)),
        ], imported: true)
        let root = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 200, height: 200)),
            .fill: .color(ColorValue(red: 0, green: 1, blue: 0, alpha: 1)),
        ], children: [back, front])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        let rootLayer = try #require(renderer.layer(for: root.id))
        let backLayer = try #require(renderer.layer(for: back.id))
        let frontLayer = try #require(renderer.layer(for: front.id))
        let beforeSublayers = rootLayer.sublayers ?? []

        let image = try #require(renderer.snapshot(layer: root.id))
        let center = pixel(image, x: 100, y: 100)
        #expect(center.blue > 180 && center.red < 80, "expected the front projected layer on top, got \(center)")
        let backCorners = try #require(PerspectiveSnapshot.projectedCorners(of: backLayer))
        let backCentroid = CGPoint(
            x: backCorners.map(\.x).reduce(0, +) / 4,
            y: backCorners.map(\.y).reduce(0, +) / 4
        )
        let left = CGPoint(x: backCorners[0].x + (backCentroid.x - backCorners[0].x) * 0.08,
                           y: backCorners[0].y + (backCentroid.y - backCorners[0].y) * 0.08)
        let behind = pixel(image, x: Int(left.x.rounded()), y: Int(left.y.rounded()))
        #expect(behind.red > 180 && behind.blue < 80, "expected the back projected layer visible beside the front, got \(behind)")

        #expect(rootLayer.sublayers?.count == beforeSublayers.count)
        #expect(rootLayer.sublayers?[0] === backLayer)
        #expect(rootLayer.sublayers?[1] === frontLayer)
        #expect(backLayer.superlayer === rootLayer)
        #expect(frontLayer.superlayer === rootLayer)
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        // snapshot(layer:) draws directly into the bitmap's unflipped coordinate space.
        context.translateBy(x: CGFloat(-x), y: CGFloat(-y))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        return (data[2], data[1], data[0])
    }
}
