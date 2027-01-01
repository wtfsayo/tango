import AppKit
import QuartzCore
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

@MainActor
@Suite struct OrigamiTextRenderingTests {
    private func style(_ start: Double, face: String = "System-Regular", size: Double = 81,
                       decoration: Double = 0, transform: Double = 0) -> Value {
        .array([.number(start), .number(1), .text(face), .number(size), .color(.black), .color(.clear),
                .color(.black), .number(0), .number(-10000), .number(decoration), .number(transform)])
    }

    @Test func styleBuilderDoubleUnderlineAndItalicSurviveRendering() throws {
        let styles = [style(0, face: "System-Bold"), style(1, face: "System-RegularItalic", transform: 1),
                      style(2, decoration: 2)]
        let label = Layer(kind: .text, properties: [
            .text: .text("BiU"), .fontSize: .number(81), .textStyles: .array(styles),
            .size: .size(.init(width: 320, height: 240)), .textVerticalAlignment: .text("Middle"),
            .textAlignment: .text("Center"),
        ])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [label])))
        let text = try #require(renderer.layer(for: label.id) as? CATextLayer)
        let string = try #require(text.string as? NSAttributedString)
        #expect(string.string == "BIU")
        let italic = try #require(string.attribute(.font, at: 1, effectiveRange: nil) as? NSFont)
        #expect(italic.fontDescriptor.symbolicTraits.contains(.italic))
        #expect(string.attribute(.underlineStyle, at: 2, effectiveRange: nil) as? Int == NSUnderlineStyle.double.rawValue)
        #expect(string.attribute(.strikethroughStyle, at: 2, effectiveRange: nil) == nil)
        #expect(text.alignmentMode == .center)
        #expect(text.frame.midY == 120)
        #expect(text.bounds.height < 240)
    }

    /// Origami's Text Layer has no Masks To Bounds port, so DRTextLayer keeps RenderLayer's
    /// clipping default. Left unclipped, the translucent card fill behind imported text
    /// (Logic_Math's Instructions) composites to (232,215,194) instead of (232,214,194).
    @Test func importedTextClipsToItsBoundsAsOrigamiDoesAndNativeTextDoesNot() throws {
        func label(imported: Bool) -> Layer {
            var text = Layer(kind: .text, properties: [
                .text: .text("Text"), .fontSize: .number(70),
                .size: .size(.init(width: 375, height: 166.75)), .textVerticalAlignment: .text("Middle"),
            ])
            if imported { text.origamiTransform = true }
            return text
        }
        let imported = label(imported: true)
        let native = label(imported: false)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [imported, native])))
        let importedText = try #require(renderer.layer(for: imported.id) as? CATextLayer)
        let nativeText = try #require(renderer.layer(for: native.id) as? CATextLayer)
        #expect(importedText.masksToBounds)
        #expect(!nativeText.masksToBounds)
    }

    /// DRTextLayer spans the whole view. Tango insets Middle-aligned text to where its
    /// lines start, but the clipped imported layer must still reach the view's bottom
    /// edge: stopping short of it (Logic_Math's Instructions) composites the card's
    /// translucent fill to (232,215,194) instead of (232,214,194), clip or no clip.
    @Test func importedMiddleAlignedTextClipReachesTheViewsBottomEdge() throws {
        func label(imported: Bool) -> Layer {
            var text = Layer(kind: .text, properties: [
                .text: .text("Text"), .fontSize: .number(70),
                .size: .size(.init(width: 375, height: 166.75)), .textVerticalAlignment: .text("Middle"),
            ])
            if imported { text.origamiTransform = true }
            return text
        }
        let imported = label(imported: true)
        let native = label(imported: false)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [imported, native])))
        let importedText = try #require(renderer.layer(for: imported.id) as? CATextLayer)
        let nativeText = try #require(renderer.layer(for: native.id) as? CATextLayer)
        let viewTop = nativeText.frame.midY - 166.75 / 2
        #expect(nativeText.bounds.height < 166.75)
        #expect(importedText.frame.minY > viewTop)
        #expect(abs(importedText.frame.maxY - (viewTop + 166.75)) < 1e-9)
    }

    @Test func expandingCaseConversionKeepsLaterUTF16RangesAndChangesAutoWidth() throws {
        let styles = [style(2, transform: 1), style(3, size: 120, transform: 1)]
        let content = "\u{1F600}ßi"
        let attributed = TextMeasurer.styledText(content, styles: styles, font: TextMeasurer.font(size: 17, weight: 400))
        #expect(attributed.string == "\u{1F600}SSI")
        let finalFont = try #require(attributed.attribute(.font, at: 4, effectiveRange: nil) as? NSFont)
        #expect(finalFont.pointSize == 120)
        let plain = TextMeasurer.measure(content, fontSize: 17, weight: 400, maxWidth: nil)
        let styled = TextMeasurer.measure(content, fontSize: 17, weight: 400, styles: styles, maxWidth: nil)
        #expect(styled.width > plain.width)
        #expect(styled.height > plain.height)
    }

    @Test func placeholderColorIsIndependentOfTypedText() throws {
        var field = Layer(kind: .textField, properties: [
            .placeholder: .text("Enter text here"), .placeholderColor: .color(.init(white: 1, alpha: 0.4)),
            .textColor: .color(.white), .padding: .number(0), .fontSize: .number(40),
            .cursorColor: .color(.black),
            .size: .size(.init(width: 257, height: 120)),
        ])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [field])))
        let clip = try #require(renderer.layer(for: field.id)?.sublayers?.first)
        let text = try #require(clip.sublayers?.first as? CATextLayer)
        #expect(clip.bounds.width == 257)
        let placeholder = try #require(text.foregroundColor)
        #expect(abs(placeholder.alpha - 0.4) < 0.001)
        field.set(.text, .text("hello world!"))
        var editing = ResolvedLayer(Layer(kind: .screen, children: [field]))
        editing.children[0].isEditing = true
        renderer.render(editing)
        let caret = try #require(renderer.layer(for: field.id)?.sublayers?.last)
        #expect(caret.bounds.height == 52)
        #expect(caret.animation(forKey: "blink")?.duration == 1)
        #expect(text.string as? String == "hello world!")
        #expect(text.foregroundColor?.alpha == 1)
    }
}
