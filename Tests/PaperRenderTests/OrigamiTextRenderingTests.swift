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
        let importedText = try #require(renderer.layer(for: imported.id) as? OrigamiTextLayer)
        let nativeText = try #require(renderer.layer(for: native.id) as? CATextLayer)
        #expect(importedText.masksToBounds)
        #expect(!nativeText.masksToBounds)
    }

    /// DRTextLayer spans the whole view. Tango insets native Middle-aligned text to where
    /// its lines start, but the clipped imported layer must cover the view: stopping short
    /// of its bottom edge (Logic_Math's Instructions) composites the card's translucent fill
    /// to (232,215,194) instead of (232,214,194), clip or no clip.
    @Test func importedMiddleAlignedTextCoversTheWholeView() throws {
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
        let importedText = try #require(renderer.layer(for: imported.id) as? OrigamiTextLayer)
        let nativeText = try #require(renderer.layer(for: native.id) as? CATextLayer)
        let viewTop = nativeText.frame.midY - 166.75 / 2
        #expect(nativeText.bounds.height < 166.75)
        #expect(abs(importedText.frame.minY - viewTop) < 1e-9)
        #expect(abs(importedText.frame.maxY - (viewTop + 166.75)) < 1e-9)
    }

    /// Loop_Sum's labels size themselves. Origami's layout asks DTTextBuilder, whose lines
    /// are DTFontLineHeight tall: 66 and 84 points in the reference, where Core Text's own
    /// line, which native text keeps, is 65 and 83.
    @Test func importedAutoTextIsAsTallAsDTTextBuilderLaysItOut() {
        for (size, height) in [(55.0, 66.0), (70.0, 84.0)] {
            #expect(TextMeasurer.measure("0", fontSize: size, weight: 700, maxWidth: nil, origami: true).height == height)
            #expect(TextMeasurer.measure("0", fontSize: size, weight: 700, maxWidth: nil).height == height - 1)
        }
    }

    /// The vertical middle of the ink between each pair of x positions, in points from the
    /// top of the screen.
    private func inkMiddles(_ screen: Layer, width: Double, height: Double, spans: [(Double, Double)]) throws -> [Double] {
        let renderer = LayerRenderer()
        renderer.contentsScale = 2
        renderer.render(ResolvedLayer(screen))
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        func display(_ layer: CALayer) {
            layer.displayIfNeeded()
            layer.sublayers?.forEach(display)
        }
        display(renderer.rootLayer)
        let columns = Int(width * 2), rows = Int((height * 2).rounded(.up))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.scaleBy(x: 2, y: 2)
        renderer.rootLayer.render(in: context)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func middle(_ span: (Double, Double)) -> Double {
            var sum = 0.0, weighted = 0.0
            for row in 0..<rows {
                for column in Int(span.0 * 2)..<Int(span.1 * 2) {
                    let alpha = Double(pixels[row * columns * 4 + column * 4 + 3]) / 255
                    sum += alpha
                    weighted += alpha * (Double(row) + 0.5)
                }
            }
            return weighted / sum / 2
        }
        // A mark at the top left of the screen tells which way the rows run.
        let mark = middle((0, 2))
        return spans.map { mark < height / 2 ? middle($0) : height - middle($0) }
    }

    private func pair(_ text: String, size: Double, width: Double, height: Double, face: String?) -> Layer {
        func label(imported: Bool, x: Double) -> Layer {
            var label = Layer(kind: .text, properties: [
                .text: .text(text), .fontSize: .number(size), .fontWeight: .number(700), .textColor: .color(.black),
                .position: .point(Point2(x: x, y: 0)), .size: .size(Size2(width: width, height: height)),
                .textAlignment: .text("Center"), .textVerticalAlignment: .text("Middle"),
            ])
            if imported {
                label.origamiTransform = true
                if let face {
                    label.set(.textStyles, .array([.array([
                        .number(0), .number(Double(text.utf16.count)), .text(face), .number(size), .color(.black),
                        .color(.clear), .color(.black), .number(0), .number(-10000), .number(0), .number(0),
                    ])]))
                }
            }
            return label
        }
        let mark = Layer(kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 2, height: 2)), .fill: .color(.black),
        ])
        return Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 2 + width * 2, height: height)), .fill: .color(.clear),
        ], children: [mark, label(imported: false, x: 2), label(imported: true, x: 2 + width)])
    }

    /// DRTextLayer draws DTTextBuilder's frame, moved by the vertical alignment, where
    /// CATextLayer put its first line at the top of a box as tall as the text. In the
    /// reference captures (frame 0), Logic_Math's System-Bold 45 “1” sits 0.49 points lower
    /// than Tango's CATextLayer drew it, and Logic_Counter's SFProRounded-Bold 120 count,
    /// whose face DTFontLineHeight gives lines 1.25 times its size, 3.75 points higher.
    @Test func importedTextSitsWhereDRTextLayerDrawsIt() throws {
        let cases: [(text: String, size: Double, width: Double, height: Double, face: String?, shift: Double)] = [
            ("1", 45, 100, 100, nil, 0.49),
            ("0", 120, 375, 182.3333282470703, "SFProRounded-Bold", -3.75),
        ]
        for item in cases {
            let screen = pair(item.text, size: item.size, width: item.width, height: item.height, face: item.face)
            let middles = try inkMiddles(screen, width: 2 + item.width * 2, height: item.height,
                                         spans: [(2, 2 + item.width), (2 + item.width, 2 + item.width * 2)])
            #expect(abs(middles[1] - middles[0] - item.shift) < 0.1, "\(item.text) at \(item.size)")
        }
    }

    /// A fractional group height stretches the text backing store. Clipping it with
    /// a shape layer instead of a plain layer changes the antialiasing by one level.
    @Test func importedTextInAClippingGroupCompositesLikeOrigamisGroupLayer() throws {
        var text = Layer(kind: .text, properties: [
            .text: .text("0"), .fontSize: .number(110), .fontWeight: .number(700),
            .textColor: .color(ColorValue(red: 234.0 / 255, green: 169.0 / 255, blue: 93.0 / 255)),
            .position: .point(.zero), .size: .size(Size2(width: 375, height: 166.75)),
            .textAlignment: .text("Center"), .textVerticalAlignment: .text("Middle"),
        ])
        text.origamiTransform = true
        var group = Layer(name: "Result", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: 375, height: 166.75)),
            .fill: .color(.clear), .clips: .bool(true),
        ], children: [text])
        group.origamiTransform = true
        let root = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 375, height: 200)), .fill: .color(.white),
        ], children: [group])

        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: 375, height: 200)
        let screenLayer = try #require(renderer.layer(for: root.id))
        let groupLayer = try #require(renderer.layer(for: group.id))
        let textLayer = try #require(renderer.layer(for: text.id) as? OrigamiTextLayer)
        let layout = try #require(textLayer.layout)
        let tango = try OrigamiTestCompositor.composite(renderer.rootLayer, width: 375, height: 200)

        // Origami's tree for the same layers: DRCALayers for the artboard and the group,
        // and a DRTextLayer that keeps RenderLayer's clipping default.
        let origami = CALayer()
        origami.frame = renderer.rootLayer.frame
        origami.isGeometryFlipped = renderer.rootLayer.isGeometryFlipped
        let artboard = CALayer()
        artboard.frame = try #require(screenLayer.superlayer).convert(screenLayer.frame, to: renderer.rootLayer)
        artboard.backgroundColor = screenLayer.backgroundColor
        artboard.masksToBounds = true
        let plainGroup = CALayer()
        plainGroup.frame = try #require(groupLayer.superlayer).convert(groupLayer.frame, to: screenLayer)
        plainGroup.masksToBounds = true
        let drText = OrigamiTextLayer()
        drText.contentsScale = 1
        drText.frame = try #require(textLayer.superlayer).convert(textLayer.frame, to: groupLayer)
        drText.masksToBounds = true
        drText.show(AnyHashable(0), alignment: textLayer.alignment, vertical: textLayer.vertical) { layout }
        plainGroup.addSublayer(drText)
        artboard.addSublayer(plainGroup)
        origami.addSublayer(artboard)
        let reference = try OrigamiTestCompositor.composite(origami, width: 375, height: 200)

        #expect(reference.elementsEqual(tango))
    }

    /// A group becomes a shape when it starts trimming its stroke, and a group again when
    /// the trim is undone. The clipper its shadow needs hangs off the layer itself, so it
    /// must move with the text it holds each time.
    @Test func importedGroupChangesClassForATrimAndKeepsItsText() throws {
        var text = Layer(kind: .text, properties: [
            .text: .text("0"), .fontSize: .number(40), .size: .size(Size2(width: 80, height: 60)),
        ])
        text.origamiTransform = true
        var group = Layer(kind: .view, properties: [
            .size: .size(Size2(width: 80, height: 60)), .fill: .color(.clear), .clips: .bool(true),
            .strokeColor: .color(.black), .strokeWidth: .number(2),
            .shadowColor: .color(.black), .shadowRadius: .number(3),
        ], children: [text])
        group.origamiTransform = true
        var root = Layer(kind: .screen, properties: [.size: .size(Size2(width: 100, height: 100))], children: [group])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(root))
        let textLayer = try #require(renderer.layer(for: text.id))
        func holdsText(_ layer: CALayer) -> Bool {
            var ancestor = textLayer.superlayer
            while let current = ancestor {
                if current === layer { return true }
                ancestor = current.superlayer
            }
            return false
        }
        func onScreen(_ layer: CALayer) -> Bool {
            renderer.layer(for: root.id)?.sublayers?.contains { $0 === layer } == true
        }

        let plain = try #require(renderer.layer(for: group.id))
        #expect(!(plain is CAShapeLayer))
        #expect(holdsText(plain) && textLayer.superlayer !== plain)

        root.children[0].set(.strokeEnd, .number(0.5))
        renderer.render(ResolvedLayer(root))
        let shape = try #require(renderer.layer(for: group.id) as? CAShapeLayer)
        #expect(shape.path != nil)
        #expect(shape.strokeEnd == 0.5)
        #expect(renderer.layer(for: text.id) === textLayer)
        #expect(holdsText(shape) && onScreen(shape) && !onScreen(plain))

        root.children[0].set(.strokeEnd, .number(1))
        renderer.render(ResolvedLayer(root))
        let again = try #require(renderer.layer(for: group.id))
        #expect(!(again is CAShapeLayer))
        #expect(holdsText(again) && onScreen(again) && !onScreen(shape))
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

    private struct ImportedField {
        let container: CALayer
        let caret: CALayer
        /// The Placeholder text while there is no text, and the Display Text otherwise.
        let text: OrigamiTextLayer
        let display: OrigamiTextLayer
        let clear: CALayer
    }

    private func importedField(width: Double, fontSize: Double, clearButton: String = "While Editing") -> Layer {
        var field = Layer(kind: .textField, properties: [
            .placeholder: .text("Enter text here"), .placeholderColor: .color(.init(white: 1, alpha: 0.4)),
            .textColor: .color(.white), .padding: .number(0), .fontSize: .number(fontSize), .fontWeight: .number(400),
            .cursorColor: .color(.init(red: 0.039, green: 0.518, blue: 1)), .clearButton: .text(clearButton),
            .size: .size(.init(width: width, height: 120)),
        ])
        field.origamiTransform = true
        return field
    }

    private func render(_ field: Layer, _ text: String, editing: Bool, pressed: Bool = false, infoWidth: Double? = nil,
                        in renderer: LayerRenderer) throws -> ImportedField {
        var field = field
        field.set(.text, .text(text))
        var resolved = ResolvedLayer(Layer(kind: .screen, children: [field]))
        resolved.children[0].isEditing = editing
        resolved.children[0].isClearPressed = pressed
        resolved.children[0].fieldInfoWidth = infoWidth
        renderer.render(resolved)
        let parts = try #require(renderer.layer(for: field.id)?.sublayers)
        let row = try #require(parts.first?.sublayers)
        #expect(row.count == 3)
        let display = try #require(row[1] as? OrigamiTextLayer)
        let placeholder = try #require(row[2] as? OrigamiTextLayer)
        #expect(placeholder.isHidden == !text.isEmpty)
        return ImportedField(container: parts[0], caret: row[0], text: text.isEmpty ? placeholder : display,
                             display: display, clear: parts[1])
    }

    private func importedWidth(_ string: String, fontSize: Double) -> Double {
        TextMeasurer.measure(string, fontSize: fontSize, weight: 400, maxWidth: nil, origami: true).width
    }

    /// Origami's iOS Text Field is a component (ios.TextField.diamond): a Text Container with
    /// 2 points of padding each side holds the Display Text and, after it, the Cursor, centered
    /// on the text's end; while editing with text, a 32-point Clear column takes the trailing
    /// edge. Component_Text Input draws Hello at x 2, its cursor at 90 and the glyph at 232.5.
    @Test func importedIOSFieldLaysOutTextCursorAndClearButtonAsTheComponent() throws {
        let field = importedField(width: 257, fontSize: 40)
        let renderer = LayerRenderer()

        let empty = try render(field, "", editing: true, in: renderer)
        #expect(empty.text.frame.minX == 2)
        #expect(empty.text.layout?.string.string == "Enter text here")
        #expect(empty.caret.frame.midX == 2 && empty.caret.frame.midY == 60 && empty.caret.frame.height == 52)
        #expect(empty.clear.isHidden)

        let typing = try render(field, "Hello", editing: true, in: renderer)
        let hello = importedWidth("Hello", fontSize: 40)
        #expect(typing.text.frame.minX == 2 && typing.text.frame.width == hello && typing.text.frame.midY == 60)
        #expect(typing.caret.frame.midX == typing.text.frame.maxX)
        #expect(!typing.clear.isHidden && typing.clear.frame == CGRect(x: 232.5, y: 51.5, width: 17, height: 17))
        #expect(typing.container.bounds.width == 225)

        let done = try render(field, "Hello", editing: false, in: renderer)
        #expect(done.caret.isHidden && done.clear.isHidden)
        #expect(done.container.bounds.width == 257)
        #expect(done.text.frame.minX == 2)
    }

    @Test func importedFieldWithoutStoredCursorStillDrawsItsClearTarget() throws {
        var field = importedField(width: 257, fontSize: 40)
        field.properties[.cursorColor] = nil
        let renderer = LayerRenderer()
        let typing = try render(field, "Hello", editing: true, in: renderer)
        #expect(!typing.clear.isHidden && typing.container.bounds.width == 225)
        let tint = try #require((typing.caret as? CAShapeLayer)?.fillColor)
        #expect(tint.components?.map { Double($0) } == [10.0 / 255, 132.0 / 255, 1, 1])
        let empty = try render(field, "", editing: true, in: renderer)
        #expect(empty.clear.isHidden && empty.container.bounds.width == 257)
    }

    /// Clear Button (tag 28600) says when the glyph shows: 0 Never, 1 While Editing (with
    /// text), 2 Unless Editing (with text), 3 Always. While it shows, the Text Container
    /// loses the 32-point Clear column; a held finger turns the glyph 10% black.
    @Test func importedIOSFieldShowsItsClearButtonAsItsSettingSaysAndTintsItWhilePressed() throws {
        let renderer = LayerRenderer()
        let states: [(text: String, editing: Bool)] = [("", false), ("", true), ("Hi", false), ("Hi", true)]
        let expected: [String: [Bool]] = [
            "Never": [false, false, false, false],
            "While Editing": [false, false, false, true],
            "Unless Editing": [true, true, true, false],
            "Always": [true, true, true, true],
        ]
        for (mode, shown) in expected {
            let field = importedField(width: 257, fontSize: 40, clearButton: mode)
            for (state, shows) in zip(states, shown) {
                let drawn = try render(field, state.text, editing: state.editing, in: renderer)
                #expect(drawn.clear.isHidden == !shows, "\(mode) \(state)")
                #expect(drawn.container.bounds.width == (shows ? 225 : 257), "\(mode) \(state)")
            }
        }
        // A number from a cable picks the choice the component's Option Picker would.
        #expect(ResolvedLayer.clearButtonMode(.number(2.7)) == 2)
        #expect(ResolvedLayer.clearButtonMode(.text("3")) == 3)
        #expect(ResolvedLayer.clearButtonMode(.number(9)) == 3)
        #expect(ResolvedLayer.clearButtonMode(.number(-1)) == 0)

        let field = importedField(width: 257, fontSize: 40)
        let idle = try render(field, "Hello", editing: true, in: renderer)
        let rest = try #require((idle.clear as? CAShapeLayer)?.fillColor)
        let idleTint: [CGFloat] = [84.0 / 255, 84.0 / 255, 88.0 / 255, 0.65]
        #expect(rest.components == idleTint)
        let held = try render(field, "Hello", editing: true, pressed: true, in: renderer)
        let pressed = try #require((held.clear as? CAShapeLayer)?.fillColor)
        #expect(pressed.components == [0, 0, 0, 0.1])
        // A Tango field holding no Clear Button never shows one.
        var native = field
        native.properties[.clearButton] = nil
        #expect(try render(native, "Hello", editing: true, in: renderer).clear.isHidden)
    }

    /// Text wider than the field stays pinned to the end while it is typed; once editing
    /// ends it is cut to the longest start that fits, less 2 characters, and "..." added.
    @Test func importedIOSFieldCutsOverflowingTextOnlyOnceEditingEnds() throws {
        let full = "The quick brown fox jumps over the lazy dog"
        let field = importedField(width: 160, fontSize: 17)
        let renderer = LayerRenderer()

        let typing = try render(field, full, editing: true, in: renderer)
        #expect(typing.text.layout?.string.string == full)
        // The clear column leaves a 128-point Text Container, whose padding ends at 126.
        #expect(typing.text.frame.maxX == 126 && typing.caret.frame.midX == 126)

        let done = try render(field, full, editing: false, in: renderer)
        let cut = try #require(done.text.layout?.string.string)
        #expect(cut.hasSuffix("..."))
        let kept = cut.count - 3
        #expect(String(full.prefix(kept)) + "..." == cut)
        #expect(importedWidth(String(full.prefix(kept + 2)), fontSize: 17) <= 160)
        #expect(importedWidth(String(full.prefix(kept + 3)), fontSize: 17) > 160)
        #expect(done.text.frame.minX == 2)
    }

    /// The component measures its text against the Text Container's width from a Layer
    /// Info, which reads 0 until the Text Container has been laid out. So on Component_Text
    /// Input's first frame the empty text (width 0) overflows and, as editing is off, the
    /// Display Text is "..." in the Placeholder Color beside the placeholder: the reference
    /// draws it 27 by 48 at x 2, y 36. The next frame reads 257 and the dots go.
    @Test func importedIOSFieldDrawsAnEllipsisUntilItsTextContainerHasBeenLaidOut() throws {
        let field = importedField(width: 257, fontSize: 40)
        let renderer = LayerRenderer()
        let foreground = { (layer: OrigamiTextLayer) in
            (layer.layout?.string.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.cgColor.components
        }

        let first = try render(field, "", editing: false, infoWidth: 0, in: renderer)
        #expect(!first.display.isHidden && first.display.layout?.string.string == "...")
        let dots = importedWidth("...", fontSize: 40)
        #expect(first.display.frame.minX == 2 && first.display.frame.width == dots && first.display.frame.midY == 60)
        #expect(first.text.layout?.string.string == "Enter text here" && first.text.frame.minX == 2)
        #expect(foreground(first.display) != nil && foreground(first.display) == foreground(first.text))
        // The Cursor follows the Display Text in the row.
        #expect(abs(first.caret.frame.midX - (2 + dots)) < 1e-9)

        let laidOut = try render(field, "", editing: false, infoWidth: 257, in: renderer)
        #expect(laidOut.display.isHidden)
        #expect(laidOut.text.layout?.string.string == "Enter text here" && laidOut.text.frame.minX == 2)
        #expect(laidOut.caret.frame.midX == 2)

        // While editing the text is never cut, so nothing is drawn for it, and the overflow
        // pins the row to the end of the Text Container.
        let editing = try render(field, "", editing: true, infoWidth: 0, in: renderer)
        #expect(editing.display.isHidden)
        #expect(abs(editing.text.frame.maxX - 255) < 1e-9)

        // Typed text is cut to the longest start that fits in 0, less 2 characters: "...".
        let typed = try render(field, "Hello", editing: false, infoWidth: 0, in: renderer)
        #expect(typed.text.layout?.string.string == "..." && typed.text.frame.minX == 2)
        let settled = try render(field, "Hello", editing: false, infoWidth: 257, in: renderer)
        #expect(settled.text.layout?.string.string == "Hello")
        // Secure Text leaves the And that adds "...": no start fits, so nothing is drawn.
        var secure = field
        secure.set(.secureText, .bool(true))
        #expect(try render(secure, "", editing: false, infoWidth: 0, in: renderer).display.isHidden)
        #expect(try render(secure, "Hello", editing: false, infoWidth: 0, in: renderer).display.isHidden)

        // Without a runtime (the Canvas) the field measures against the Text Container it has.
        #expect(try render(field, "", editing: false, in: renderer).display.isHidden)
    }

    /// The Animated Cursor's fade comes from the runtime's clock, so a replay or a snapshot
    /// draws the frame's opacity rather than a Core Animation blink on the wall clock.
    @Test func importedIOSFieldCursorTakesTheRuntimesOpacity() throws {
        var field = importedField(width: 257, fontSize: 40)
        field.set(.text, .text("Hello"))
        let renderer = LayerRenderer()
        var resolved = ResolvedLayer(Layer(kind: .screen, children: [field]))
        resolved.children[0].isEditing = true
        resolved.children[0].caretOpacity = 0.263888902777778
        renderer.render(resolved)
        let caret = try #require(renderer.layer(for: field.id)?.sublayers?.first?.sublayers?.first)
        #expect(!caret.isHidden)
        #expect(caret.opacity == Float(0.263888902777778))
        #expect(caret.animationKeys() == nil)

        resolved.children[0].caretOpacity = 1
        renderer.render(resolved)
        #expect(caret.opacity == 1)
    }
}
