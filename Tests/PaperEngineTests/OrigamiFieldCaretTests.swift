import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// The Animated Cursor of an imported iOS Text Field (ios.TextField.diamond): a mirrored
/// Repeating Animation of 0.5 seconds along Quadratic Out, reset when Editing turns on,
/// through a Transition from -0.5 to 2 and a Clip to 0...1. Component_Text Input's
/// reference capture (clear64) gives the opacities; its clock steps 0.016666667 a frame,
/// which is why they differ from these by up to 2e-7.
@Suite struct OrigamiFieldCaretTests {
    let frame = 1.0 / 60.0

    func make(imported: Bool) -> (Runtime, LayerID) {
        var field = Layer(name: "Text Field", kind: .textField, properties: [
            .position: .point(Point2(x: 20, y: 100)), .size: .size(Size2(width: 300, height: 60)),
        ])
        if imported {
            field.set(.cursorColor, .color(ColorValue(red: 0.039, green: 0.518, blue: 1)))
            field.origamiTransform = true
        }
        let runtime = Runtime(document: Document(screen: Layer(name: "Screen", kind: .screen, children: [field])))
        runtime.tick(dt: frame)
        return (runtime, field.id)
    }

    /// Taps the field: the lift is the frame Editing turns on.
    func tap(_ runtime: Runtime) {
        runtime.send(.touchDown(Point2(x: 100, y: 120)))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(Point2(x: 100, y: 120)))
        runtime.tick(dt: frame)
    }

    /// The cursor's opacity on each frame from the one Editing turns on, `count` frames.
    func opacities(_ runtime: Runtime, _ field: LayerID, count: Int) -> [Double] {
        var seen: [Double] = []
        for index in 0..<count {
            if index > 0 { #expect(runtime.tick(dt: frame)) }
            seen.append(runtime.resolved.find(field)?.caretOpacity ?? .nan)
        }
        return seen
    }

    func expectReference(_ seen: [Double]) {
        // Frames after Editing turns on, and the reference's opacity there.
        let reference: [(Int, Double)] = [
            (0, 0), (3, 0), (4, 0.12222223377777788), (5, 0.263888902777778), (11, 0.9972222454444453),
            (12, 1), (30, 1), (48, 1), (49, 0.9972221187777788), (56, 0.12222206044444762),
            (57, 0), (63, 0), (64, 0.12222240711109669), (71, 0.9972223721110969), (72, 1),
        ]
        for (index, opacity) in reference {
            #expect(abs(seen[index] - opacity) < 1e-6, "frame \(index): \(seen[index]) vs \(opacity)")
        }
    }

    @Test func theCursorFadesAsTheComponentsRepeatingAnimationAndStartsOverEachTimeEditingBegins() {
        let (runtime, field) = make(imported: true)
        tap(runtime)
        #expect(runtime.isEditingText)
        expectReference(opacities(runtime, field, count: 73))

        // Editing ends part way up a fade; the next editing starts from a hidden cursor again.
        runtime.advance(seconds: 0.1)
        runtime.send(.submit)
        runtime.tick(dt: frame)
        #expect(!runtime.isEditingText && runtime.resolved.find(field)?.isEditing == false)
        runtime.advance(seconds: 0.3)
        tap(runtime)
        expectReference(opacities(runtime, field, count: 73))

        // A restart clears the clock with everything else.
        runtime.restart()
        runtime.tick(dt: frame)
        tap(runtime)
        expectReference(opacities(runtime, field, count: 73))
    }

    /// Tango's own fields blink with Core Animation and leave the prototype idle.
    @Test func aNativeFieldGetsNoOpacityAndLetsThePrototypeIdle() {
        let (runtime, field) = make(imported: false)
        tap(runtime)
        #expect(runtime.resolved.find(field)?.isEditing == true)
        #expect(runtime.settle(within: 1))
        #expect(runtime.resolved.find(field)?.isEditing == true)
        #expect(runtime.resolved.find(field)?.caretOpacity == nil)
    }
}
