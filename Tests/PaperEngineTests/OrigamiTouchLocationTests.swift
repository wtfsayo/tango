import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Where Origami's Interaction says a touch is on a transformed layer, to the last bit:
/// Origami's matrices are built and inverted with clang's fused multiply-adds, so an
/// unfused port drifts by tens of ulps on a tilted or rotated layer, and everything the
/// position drives drifts with it. Expected values are Origami's own, for the same tree
/// and touch.
@Suite struct OrigamiTouchLocationTests {
    private func view(_ width: Double, _ height: Double, at origin: Point2, _ extra: [LayerProperty: Value] = [:], children: [Layer] = []) -> Layer {
        let properties: [LayerProperty: Value] = [.size: .size(Size2(width: width, height: height)), .position: .point(origin)]
        return Layer(kind: .view, properties: properties.merging(extra) { _, new in new }, children: children)
    }

    private func location(_ point: Point2, on layer: Layer, in children: [Layer]) -> Point2 {
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 375, height: 667))], children: children)
        let hit = ResolvedLayer.Hit(layer: layer.id, instance: 0)
        return OrigamiTouchLocation.location(of: point, at: hit, in: ResolvedLayer(screen))
    }

    @Test func aTouchOnALayerTiltedInXAndYLandsWhereOrigamiPutsIt() {
        func tilted(_ x: Double, _ y: Double) -> Layer {
            view(315, 567, at: Point2(x: 30, y: 50), [.rotationX: .number(x), .rotationY: .number(y)])
        }
        let slight = tilted(0.020308009951126409, 0.011417546824096561)
        #expect(location(Point2(x: 193.125, y: 323.495), on: slight, in: [slight])
            == Point2(x: 5.6246264395757066, y: -10.005621388790303))
        let more = tilted(0.094886978873891553, 0.053344317257050855)
        #expect(location(Point2(x: 195.9375, y: 318.4925), on: more, in: [more])
            == Point2(x: 8.4348769637117584, y: -15.011832039812646))
        let further = tilted(0.46703078831002137, 0.26243872131734125)
        #expect(location(Point2(x: 201.5625, y: 308.4875), on: further, in: [further])
            == Point2(x: 14.040783728154423, y: -25.047091377091874))
    }

    @Test func aTouchOnALayerInsideARotatedOneLandsWhereOrigamiPutsIt() {
        let knob = view(75, 74.999999999999986, at: Point2(x: 15.5, y: 87.5))
        let dial = view(250, 250, at: Point2(x: 32.5, y: 158.5), [.rotation: .number(-355.86450977163418)], children: [knob])
        let card = view(315, 567, at: Point2(x: 30, y: 50), children: [dial])
        #expect(location(Point2(x: 121.125, y: 323.495), on: knob, in: [card])
            == Point2(x: 5.0763070429668602, y: -5.1922992010043956))
    }

    @Test func aTouchAtTheMiddleOfAFlippedLayerKeepsOrigamisRoundingInBothAxes() {
        let card = view(315, 567, at: Point2(x: 30, y: 50), [.rotationY: .number(178.01958603959238)])
        #expect(location(Point2(x: 187.5, y: 333.5), on: card, in: [card])
            == Point2(x: 5.6843418860808015e-14, y: 5.6843418860808015e-14))
    }
}
