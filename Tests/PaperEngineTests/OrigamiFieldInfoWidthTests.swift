import Testing
import PaperModel
@testable import PaperEngine

/// The iOS Text Field component (ios.TextField.diamond) finds whether its text overflows by
/// comparing Text Size widths with the Text Container's width from a Layer Info. Layer Info
/// reads the last layout, so on the frame the field is first laid out it reads 0: Component_Text
/// Input's reference draws "..." in the empty field on frame 0 only.
@Suite struct OrigamiFieldInfoWidthTests {
    let frame = 1.0 / 60.0

    func make() -> (Runtime, LayerID) {
        var field = Layer(name: "Text Field", kind: .textField, properties: [
            .position: .point(Point2(x: 20, y: 100)), .size: .size(Size2(width: 257, height: 120)),
            .clearButton: .text("While Editing"),
        ])
        field.set(.cursorColor, .color(ColorValue(red: 0.039, green: 0.518, blue: 1)))
        field.origamiTransform = true
        let runtime = Runtime(document: Document(screen: Layer(name: "Screen", kind: .screen, children: [field])))
        return (runtime, field.id)
    }

    @Test func theTextContainerWidthIsTheLastLayoutsAndZeroOnTheFirstFrame() {
        let (runtime, field) = make()
        func reported() -> Double? { runtime.resolved.find(field)?.fieldInfoWidth }
        func container() -> Double? { runtime.resolved.find(field)?.fieldContainerWidth }

        // The first frame reads 0 and asks for the frame that reads the laid-out width.
        #expect(runtime.tick(dt: frame))
        #expect(reported() == 0 && container() == 257)
        runtime.tick(dt: frame)
        #expect(reported() == 257)
        #expect(runtime.settle(within: 1))
        #expect(reported() == 257)

        // Typed text shows the clear button, whose column the Text Container gives up:
        // Layer Info reports the narrower container one frame later.
        runtime.send(.touchDown(Point2(x: 100, y: 150)))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(Point2(x: 100, y: 150)))
        runtime.tick(dt: frame)
        #expect(runtime.isEditingText)
        runtime.send(.text("Hello"))
        var frames = 0
        while container() != 225, frames < 5 {
            runtime.tick(dt: frame)
            frames += 1
        }
        #expect(container() == 225)
        #expect(reported() == 257)
        runtime.tick(dt: frame)
        #expect(reported() == 225)

        // A restart lays the field out anew, and its first frame reads 0 again.
        runtime.restart()
        runtime.tick(dt: frame)
        #expect(reported() == 0)
        runtime.tick(dt: frame)
        #expect(reported() == container())
    }
}
