import CoreGraphics
import QuartzCore
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

/// origami.Shimmer's layers: an opaque Base Fill whose opacity is the base alpha, then
/// Down Slope and Up Slope, clipped groups each holding a black-to-clear Gradient Fill.
@Suite struct OrigamiShimmerRenderingTests {
    private func view(progress: Double, slope: Double = 190, fill: ColorValue = .black) -> Layer {
        Layer(kind: .view, properties: [
            .size: .size(Size2(width: 380, height: 667)),
            .fill: .color(fill),
            .clips: .bool(true),
            .shimmer: .number(progress),
            .shimmerWidth: .number(slope),
        ])
    }

    private func render(_ layer: Layer, with renderer: LayerRenderer = LayerRenderer()) throws -> CALayer {
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [layer])))
        return try #require(renderer.layer(for: layer.id))
    }

    private func gradient(in slope: CALayer) throws -> CAGradientLayer {
        let sublayers = slope.sublayers ?? []
        #expect(sublayers.count == 1)
        return try #require(sublayers.first as? CAGradientLayer)
    }

    @Test func slopesAreClippedTwoStopGradientsMeetingAtTheBandCentre() throws {
        let host = try render(view(progress: 0.5))
        let sublayers = host.sublayers ?? []
        try #require(sublayers.count == 3)
        let (down, up) = (sublayers[1], sublayers[2])
        #expect(up.frame == CGRect(x: 190, y: 0, width: 190, height: 667))
        #expect(down.frame == CGRect(x: 380, y: 0, width: 190, height: 667))
        #expect(up.masksToBounds && down.masksToBounds)
        #expect(host.masksToBounds)

        let black = ColorValue.black.cgColor
        let clear = ColorValue.clear.cgColor
        for (slope, start, end) in [(down, 0.0, 1.0), (up, 1.0, 0.0)] {
            let fill = try gradient(in: slope)
            #expect(fill.frame == slope.bounds)
            let colors = (fill.colors as? [CGColor]) ?? []
            #expect(colors.count == 2 && colors.first == black && colors.last == clear)
            #expect(fill.locations?.map(\.doubleValue) == [0, 1])
            #expect(fill.startPoint == CGPoint(x: start, y: 0.5))
            #expect(fill.endPoint == CGPoint(x: end, y: 0.5))
        }
    }

    @Test func transitionKeepsTheLeadingEdgeOutsideTheClipAtOneThird() throws {
        let host = try render(view(progress: 1.0 / 3))
        let up = try #require(host.sublayers?.last)
        // Component_Shimmer, frame 28: the transition rounds once, then CA centers the layer.
        #expect(up.frame.minX == -1.4210854715202004e-14)
    }

    @Test func baseFillIsOpaqueWithTheFillAlphaAsItsOpacity() throws {
        let layer = view(progress: 0.25, fill: ColorValue(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.5))
        let host = try render(layer)
        #expect(host.backgroundColor == nil)
        let base = try #require(host.sublayers?.first)
        #expect(base.frame == CGRect(x: 0, y: 0, width: 380, height: 667))
        #expect(base.backgroundColor == ColorValue(red: 0.2, green: 0.4, blue: 0.6).cgColor)
        #expect(base.opacity == 0.5)
    }

    @Test func bandStartsOffTheLeftReusesItsLayersAndDisappearsWithoutShimmer() throws {
        let renderer = LayerRenderer()
        let idle = view(progress: 0)
        let host = try render(idle, with: renderer)
        let first = host.sublayers ?? []
        try #require(first.count == 3)
        #expect(first[2].frame == CGRect(x: -380, y: 0, width: 190, height: 667))
        #expect(first[1].frame == CGRect(x: -190, y: 0, width: 190, height: 667))

        var moved = idle
        moved.set(.shimmer, .number(1))
        let again = try render(moved, with: renderer)
        let second = again.sublayers ?? []
        #expect(second.count == 3 && zip(first, second).allSatisfy { $0 === $1 })
        #expect(second[2].frame == CGRect(x: 760, y: 0, width: 190, height: 667))

        var stopped = idle
        stopped.set(.shimmer, .number(-1))
        let plain = try render(stopped, with: renderer)
        #expect((plain.sublayers ?? []).isEmpty)
        #expect(plain.backgroundColor == ColorValue.black.cgColor)
    }
}
