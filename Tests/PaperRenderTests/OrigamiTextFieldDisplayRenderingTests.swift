import CoreText
import QuartzCore
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

/// What Origami's iOS Text Field (ios.TextField.diamond) draws from its Secure Text, Character
/// Spacing and second (Display Text) Background.
@MainActor
@Suite struct OrigamiTextFieldDisplayRenderingTests {
    private func field(width: Double, _ properties: [LayerProperty: Value] = [:]) -> Layer {
        var field = Layer(kind: .textField, properties: [
            .placeholder: .text("Password"), .textColor: .color(.black), .padding: .number(0),
            .fontSize: .number(17), .fontWeight: .number(400), .clearButton: .text("Never"),
            .cursorColor: .color(.init(red: 0.039, green: 0.518, blue: 1)), .size: .size(.init(width: width, height: 44)),
        ])
        field.origamiTransform = true
        for (property, value) in properties { field.set(property, value) }
        return field
    }

    private func drawn(_ field: Layer, _ text: String, editing: Bool, in renderer: LayerRenderer) throws
        -> (shown: ResolvedLayer, text: OrigamiTextLayer) {
        var field = field
        field.set(.text, .text(text))
        var resolved = ResolvedLayer(Layer(kind: .screen, children: [field]))
        resolved.children[0].isEditing = editing
        renderer.render(resolved)
        // The Text Container's row: the Cursor, the Display Text, the Placeholder Group.
        let row = try #require(renderer.layer(for: field.id)?.sublayers?.first?.sublayers)
        return (resolved.children[0], try #require(row[text.isEmpty ? 2 : 1] as? OrigamiTextLayer))
    }

    private func width(_ string: String, spacing: Double = OrigamiTextSize.autoCharacterSpacing) -> Double {
        TextMeasurer.measure(string, fontSize: 17, weight: 400, maxWidth: nil, origami: true,
                             typography: .init(characterSpacing: spacing)).width
    }

    /// The Option Picker shows a bullet for each character; the Text stays as typed. Once
    /// editing ends, bullets that overflow keep the longest start that fits, with no "...".
    @Test func secureTextDrawsBulletsWithoutChangingTheText() throws {
        let renderer = LayerRenderer()
        let secure = field(width: 160, [.secureText: .bool(true)])
        let typing = try drawn(secure, "hunter2", editing: true, in: renderer)
        #expect(typing.shown.value(.text) == .text("hunter2"))
        #expect(typing.text.layout?.string.string == "•••••••")
        let bulletWidth = CGFloat(width("•••••••"))
        #expect(typing.text.frame.width == bulletWidth)

        let long = String(repeating: "secret", count: 20)
        let done = try drawn(secure, long, editing: false, in: renderer)
        let cut = try #require(done.text.layout?.string.string)
        #expect(!cut.contains(".") && cut.allSatisfy { $0 == "•" })
        #expect(width(cut) <= 160 && width(cut + "•") > 160)
        #expect(done.shown.value(.text) == .text(long))

        // The cap is the component's five joined strings of 100 bullets.
        let endless = String(repeating: "x", count: 600)
        #expect(try drawn(secure, endless, editing: true, in: renderer).shown.fieldDisplayText.count == 500)

        // Off, the same text is drawn as typed and cut with "...".
        let plain = try drawn(field(width: 160), long, editing: false, in: renderer)
        #expect(plain.text.layout?.string.string.hasSuffix("...") == true)
    }

    /// Character Spacing spaces the Display Text and the Placeholder text alike, and the
    /// field measures the spaced text.
    @Test func characterSpacingSpacesTypedAndPlaceholderText() throws {
        let renderer = LayerRenderer()
        let spaced = field(width: 300, [.characterSpacing: .number(6)])
        let typed = try drawn(spaced, "Hello", editing: true, in: renderer)
        let spacedWidth = CGFloat(width("Hello", spacing: 6))
        #expect(typed.text.frame.width == spacedWidth)
        #expect(width("Hello", spacing: 6) > width("Hello"))
        let kern = NSAttributedString.Key(kCTKernAttributeName as String)
        #expect(typed.text.layout?.string.attribute(kern, at: 0, effectiveRange: nil) as? CGFloat == 6)
        let empty = try drawn(spaced, "", editing: false, in: renderer)
        #expect(empty.text.layout?.string.string == "Password")
        #expect(empty.text.layout?.string.attribute(kern, at: 0, effectiveRange: nil) as? CGFloat == 6)
    }

    /// The second Background is the Display Text's: it is behind typed text, not the placeholder.
    @Test func textBackgroundIsBehindTypedTextOnly() throws {
        let renderer = LayerRenderer()
        let red = ColorValue(red: 1, green: 0, blue: 0)
        let tinted = field(width: 300, [.textBackground: .color(red), .fill: .color(.clear)])
        let key = NSAttributedString.Key(kCTBackgroundColorAttributeName as String)
        let typed = try drawn(tinted, "Hi", editing: false, in: renderer)
        let attribute = try #require(typed.text.layout?.string.attribute(key, at: 0, effectiveRange: nil))
        #expect((attribute as! CGColor).components == red.cgColor.components)
        // The field's own Background is a separate input.
        #expect(renderer.layer(for: tinted.id)?.backgroundColor?.alpha ?? 0 == 0)
        let empty = try drawn(tinted, "", editing: false, in: renderer)
        #expect(empty.text.layout?.string.attribute(key, at: 0, effectiveRange: nil) == nil)
    }
}
