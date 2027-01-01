import Foundation
import QuartzCore
import Testing
import PaperModel
import PaperEngine
import PaperRender
@testable import PaperEditor

@MainActor
@Suite struct OrigamiBlendModeTests {
    @Test func reusedLayerClearsItsFilterAndNativeViewsNeverOptIn() throws {
        // Ellipses use the same Core Animation class on both sides of an import.
        var ellipse = Layer.new(.ellipse)
        ellipse.origamiTransform = true
        let renderer = LayerRenderer()
        func draw(_ layer: Layer) throws -> CALayer {
            let document = PaperModel.Document(screen: Layer(kind: .screen, children: [layer]))
            let runtime = Runtime(document: document)
            runtime.tick(dt: 1 / 60)
            renderer.render(runtime.resolved)
            return try #require(renderer.layer(for: layer.id))
        }

        ellipse.set(.blendMode, .number(264))
        let original = try draw(ellipse)
        #expect(original.compositingFilter as? String == "softLightBlendMode")
        for code in [0, 16, 17, 18, 255, -1] {
            ellipse.set(.blendMode, .number(2.75))
            let multiplied = try draw(ellipse)
            #expect(multiplied.compositingFilter as? String == "multiplyBlendMode")
            ellipse.set(.blendMode, .number(Double(code)))
            let cleared = try draw(ellipse)
            #expect(cleared === original)
            #expect(cleared.compositingFilter == nil)
        }
        ellipse.set(.blendMode, .number(2))
        ellipse.set(.effects, LayerEffect.stored([LayerEffect.Kind.invert.effect(0)]))
        let filtered = try draw(ellipse)
        #expect(filtered.compositingFilter == nil)
        #expect(filtered.superlayer?.compositingFilter as? String == "multiplyBlendMode")
        ellipse.set(.blendMode, .number(0))
        let normal = try draw(ellipse)
        #expect(normal.superlayer?.compositingFilter == nil)
        ellipse.set(.effects, .array([]))
        ellipse.set(.blendMode, .number(15))
        let blended = try draw(ellipse)
        #expect(blended.compositingFilter as? String == "luminosityBlendMode")
        ellipse.origamiTransform = nil
        #expect(!ellipse.applicable.contains(.blendMode))
        let native = try draw(ellipse)
        #expect(native === original)
        #expect(native.compositingFilter == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func stockBackgroundEffectDrivesItsPrivateBlurAfterReopening() throws {
        let (source, imported) = try OrigamiFixture.stock("origami.BackgroundEffect")
        #expect(!source.warnings.contains { $0.contains("Blend Mode") }, "\(source.warnings)")
        let patch = try #require(source.patches.first { $0.value.builtin == 7009 })
        let blur = try #require(source.layers[patch.key])
        var document = try PaperModel.Document.decode(from: imported.encoded())
        let input = try #require(document.graph.nodes.firstIndex {
            $0.kind == PatchKind.componentInput && $0.name?.hasSuffix("Blend Mode") == true
        })
        let renderer = LayerRenderer()
        for (number, expected) in [(7.0, "overlayBlendMode" as String?), (16, nil)] {
            document.graph.nodes[input].inputs["value"] = .number(number)
            let runtime = Runtime(document: document)
            runtime.advance(seconds: 0.1)
            #expect(runtime.resolved.find(blur.id)?.value(.blendMode) == .number(number))
            renderer.render(runtime.resolved)
            let layer = try #require(renderer.layer(for: blur.id))
            #expect(layer.compositingFilter as? String == expected)
        }
    }
}
