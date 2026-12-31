import CoreGraphics
import QuartzCore
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

@Suite struct OrigamiShimmerRenderingTests {
    private func view(progress: Double, slope: Double = 190) -> Layer {
        Layer(kind: .view, properties: [
            .size: .size(Size2(width: 380, height: 667)),
            .fill: .color(.black),
            .clips: .bool(true),
            .shimmer: .number(progress),
            .shimmerWidth: .number(slope),
        ])
    }

    @Test func bandUsesTheSourceGradientAndTravel() throws {
        let layer = view(progress: 0.5)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [layer])))
        let host = try #require(renderer.layer(for: layer.id))
        let band = try #require(host.sublayers?.last as? CAGradientLayer)
        #expect(band.frame == CGRect(x: 190, y: 0, width: 380, height: 667))
        #expect(band.colors?.count == 3)
        #expect(band.locations?.map(\.doubleValue) == [0, 0.5, 1])
        #expect(band.startPoint == CGPoint(x: 0, y: 0.5))
        #expect(band.endPoint == CGPoint(x: 1, y: 0.5))
        #expect(host.masksToBounds)
    }

    @Test func bandStartsOffTheLeftAndDisappearsWithoutShimmer() throws {
        let idle = view(progress: 0)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [idle])))
        let host = try #require(renderer.layer(for: idle.id))
        let band = try #require(host.sublayers?.last as? CAGradientLayer)
        #expect(band.frame == CGRect(x: -380, y: 0, width: 380, height: 667))

        let unshimmered = view(progress: -1)
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [unshimmered])))
        let sublayers = renderer.layer(for: unshimmered.id)?.sublayers ?? []
        #expect(sublayers.isEmpty)
    }
}
