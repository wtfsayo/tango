import AppKit
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// Option-3 to Option-0 leave fingers 3 to 10 resting where the pointer is, beside the
/// mouse's finger and Option's mirrored twin; the same shortcut lifts one, Escape all of them.
@Suite struct ViewerPinnedTouchTests {
    static let size = Size2(width: 390, height: 844)

    /// A screen with Origami's Touches, which lists every finger down, and a Keyboard patch
    /// for the 3 key.
    private func viewer(_ extra: [Layer] = [], patches: [PatchNode] = []) -> (ViewerView, PatchNode, PatchNode) {
        let (view, touches, three, _) = viewerAndStore(extra, patches: patches)
        return (view, touches, three)
    }

    private func viewerAndStore(_ extra: [Layer] = [], patches: [PatchNode] = []) -> (ViewerView, PatchNode, PatchNode, DocumentStore) {
        let touches = PatchNode(kind: "origamiTouches")
        let three = PatchNode(kind: "keyboard", position: .zero, inputs: ["key": .text("3")])
        var screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Self.size)])
        screen.children = extra
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [touches, three] + patches))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let view = ViewerView(store: store, sendsRequests: false)
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height)
        view.layoutSubtreeIfNeeded()
        view.advance(by: 1.0 / 60)
        return (view, touches, three, store)
    }

    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    /// A key as AppKit sends it: Option-3 types `£` on a US layout, the key code is the key's.
    private func key(
        _ keyCode: UInt16, _ characters: String, ignoring: String, _ flags: NSEvent.ModifierFlags = [.option],
        _ type: NSEvent.EventType = .keyDown, repeat isARepeat: Bool = false
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: isARepeat, keyCode: keyCode
        )!
    }

    private func optionThree(repeat isARepeat: Bool = false) -> NSEvent { key(20, "£", ignoring: "3", repeat: isARepeat) }
    private func optionZero() -> NSEvent { key(29, "º", ignoring: "0") }
    private func escape() -> NSEvent { key(53, "\u{1b}", ignoring: "\u{1b}", []) }

    private func run(_ views: [ViewerView], frames: Int = 2) {
        for _ in 0..<frames { for view in views { view.advance(by: 1.0 / 60) } }
    }

    /// The ids of the fingers Touches lists, in the order they came down.
    private func ids(_ view: ViewerView, _ touches: PatchNode) -> [Int] {
        guard case let .array(items)? = view.runtime.outputValue(PortRef(node: touches.id, port: "touches")) else { return [] }
        return items.compactMap { item in
            guard case let .object(fields) = item, case let .number(id)? = fields["id"] else { return nil }
            return Int(id)
        }
    }

    @Test func onlyTheExactShortcutsNameAFinger() {
        #expect(PinnedTouches.finger(keyCode: 20, modifiers: .option) == 3)
        #expect(PinnedTouches.finger(keyCode: 25, modifiers: .option) == 9)
        #expect(PinnedTouches.finger(keyCode: 29, modifiers: .option) == 10)
        #expect(PinnedTouches.finger(keyCode: 85, modifiers: [.option, .numericPad]) == 3)
        // Fingers 1 and 2 are the mouse's and Option's twin: those keys stay the prototype's.
        #expect(PinnedTouches.finger(keyCode: 18, modifiers: .option) == nil)
        #expect(PinnedTouches.finger(keyCode: 19, modifiers: .option) == nil)
        #expect(PinnedTouches.finger(keyCode: 20, modifiers: []) == nil)
        #expect(PinnedTouches.finger(keyCode: 20, modifiers: [.option, .shift]) == nil)
        #expect(PinnedTouches.finger(keyCode: 20, modifiers: [.option, .command]) == nil)
        #expect(PinnedTouches.finger(keyCode: 20, modifiers: [.option, .control]) == nil)
        #expect(PinnedTouches.finger(keyCode: 0, modifiers: .option) == nil)
        #expect(PinnedTouches.id(ofFinger: 10) == 9 && PinnedTouches.isPinned(9) && !PinnedTouches.isPinned(1))
        #expect(PinnedTouches.isEscape(keyCode: 53, modifiers: []))
        #expect(!PinnedTouches.isEscape(keyCode: 53, modifiers: .shift))
    }

    @Test func aRestingFingerStaysDownBesideTheMouseAndItsTwin() {
        let (view, touches, three) = viewer()
        view.mouseMoved(with: mouse(.mouseMoved, 100, 300))
        view.keyDown(with: optionThree())
        run([view])
        #expect(ids(view, touches) == [2])
        #expect(view.pinnedFingerPositions == [3: CGPoint(x: 100, y: 300)])
        // The shortcut is not a key the prototype hears, nor is its release or its repeat.
        #expect(view.runtime.outputValue(PortRef(node: three.id, port: "down"))?.boolValue != true)
        view.keyDown(with: optionThree(repeat: true))
        view.keyUp(with: key(20, "£", ignoring: "3", .option, .keyUp))
        run([view])
        #expect(ids(view, touches) == [2])

        // The mouse's finger drags beside it, and lifting leaves it resting.
        view.mouseDown(with: mouse(.leftMouseDown, 250, 500))
        view.mouseDragged(with: mouse(.leftMouseDragged, 260, 520))
        run([view])
        #expect(ids(view, touches) == [2, 0])
        view.mouseUp(with: mouse(.leftMouseUp, 260, 520))
        run([view])
        #expect(ids(view, touches) == [2])

        // Option's two fingers come down with it: three in all.
        view.mouseMoved(with: mouse(.mouseMoved, 250, 500, .option))
        view.mouseDown(with: mouse(.leftMouseDown, 250, 500, .option))
        run([view])
        #expect(ids(view, touches) == [2, 0, 1])
        view.mouseUp(with: mouse(.leftMouseUp, 250, 500, .option))

        // Finger 10 rests too; the same shortcut lifts finger 3 again, and Escape the rest.
        view.mouseMoved(with: mouse(.mouseMoved, 40, 60))
        view.keyDown(with: optionZero())
        run([view])
        #expect(ids(view, touches) == [2, 9])
        #expect(view.pinnedFingerPositions == [3: CGPoint(x: 100, y: 300), 10: CGPoint(x: 40, y: 60)])
        view.keyDown(with: optionThree())
        run([view])
        #expect(ids(view, touches) == [9])
        view.keyDown(with: escape())
        run([view])
        #expect(ids(view, touches).isEmpty && view.pinnedFingerPositions.isEmpty && !view.holdsInput)
    }

    @Test func theShortcutIsTheKeysWhenItCannotApply() throws {
        let (view, touches, three) = viewer()
        func held() -> Bool { view.runtime.outputValue(PortRef(node: three.id, port: "down"))?.boolValue == true }
        // No pointer over the screen: Option-3 is a key like any other.
        view.keyDown(with: optionThree())
        run([view])
        #expect(held() && ids(view, touches).isEmpty && view.pinnedFingerPositions.isEmpty)
        view.keyUp(with: key(20, "£", ignoring: "3", .option, .keyUp))
        run([view])
        #expect(!held())
        // Nor off the screen's edge, nor after the pointer left.
        view.mouseMoved(with: mouse(.mouseMoved, 100, 900))
        view.keyDown(with: optionThree())
        view.keyUp(with: key(20, "£", ignoring: "3", .option, .keyUp))
        view.mouseMoved(with: mouse(.mouseMoved, 100, 300))
        view.mouseExited(with: mouse(.mouseMoved, 100, 300))
        view.keyDown(with: optionThree())
        view.keyUp(with: key(20, "£", ignoring: "3", .option, .keyUp))
        run([view])
        #expect(view.pinnedFingerPositions.isEmpty && ids(view, touches).isEmpty)
    }

    @Test func nothingIsPinnedWhileATextFieldHasTheKeys() {
        let field = Layer(name: "Field", kind: .textField, properties: [.size: .size(Size2(width: 390, height: 60))])
        let input = PatchNode(kind: "textInput", position: .zero, layerID: field.id)
        let (view, touches, _) = viewer([field], patches: [input])
        view.runtime.send(.touchDown(Point2(x: 50, y: 30)))
        run([view], frames: 4)
        view.runtime.send(.touchUp(Point2(x: 50, y: 30)))
        run([view], frames: 4)
        #expect(view.runtime.isEditingText)
        view.mouseMoved(with: mouse(.mouseMoved, 100, 300))
        view.keyDown(with: optionThree())
        run([view])
        #expect(view.pinnedFingerPositions.isEmpty && ids(view, touches).isEmpty)
    }

    @Test func restingFingersNeverOutliveWhatHeldThem() {
        let (view, touches, _, store) = viewerAndStore()
        func pin() {
            view.mouseMoved(with: mouse(.mouseMoved, 100, 300))
            view.keyDown(with: optionThree())
            run([view])
            #expect(ids(view, touches) == [2])
        }
        // The keys going elsewhere.
        pin()
        _ = view.resignFirstResponder()
        run([view])
        #expect(ids(view, touches).isEmpty && view.pinnedFingerPositions.isEmpty)
        // A gesture cut short: the Viewer hidden or gone.
        pin()
        view.cancelTouches()
        run([view])
        #expect(ids(view, touches).isEmpty && view.pinnedFingerPositions.isEmpty)
        // The prototype starting over.
        pin()
        view.update(document: store.runtimeDocument, restartToken: store.restartToken + 1)
        run([view])
        #expect(ids(view, touches).isEmpty && view.pinnedFingerPositions.isEmpty)
        // The assistant does not replay over the person's fingers, and pinning ends its replay.
        pin()
        view.replay([.wait(0.2), .tap(Point2(x: 5, y: 5)), .wait(5)])
        #expect(!view.isReplaying && ids(view, touches) == [2])
        view.keyDown(with: escape())
        view.replay([.wait(0.2), .tap(Point2(x: 5, y: 5)), .wait(5)])
        #expect(view.isReplaying)
        view.mouseMoved(with: mouse(.mouseMoved, 100, 300))
        view.keyDown(with: optionThree())
        #expect(!view.isReplaying && view.pinnedFingerPositions.count == 1)
        view.keyDown(with: escape())
    }

    @Test func aRecordingShowsRestingFingersOnlyWhenItShowsTouches() async throws {
        let (view, _, _) = viewer()
        view.mouseMoved(with: mouse(.mouseMoved, 100, 300))
        view.keyDown(with: optionThree())
        for touches in [true, false] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("pinned-\(UUID().uuidString.prefix(8)).mov")
            defer { try? FileManager.default.removeItem(at: url) }
            try view.startRecording(to: url, wallClock: false, touches: touches)
            let resting = ViewerView.RecordedTouch(position: CGPoint(x: 100, y: 300), opacity: 1)
            #expect(view.recordedTouches(advancing: 0) == (touches ? [resting] : []))
            view.mouseDown(with: mouse(.leftMouseDown, 200, 400))
            #expect(view.recordedTouches(advancing: 0) == (touches ? [.init(position: CGPoint(x: 200, y: 400), opacity: 1), resting] : []))
            view.mouseUp(with: mouse(.leftMouseUp, 200, 400))
            run([view])
            // Its marker is the Viewer's and back once each picture is taken.
            #expect(view.pinnedFingerPositions == [3: CGPoint(x: 100, y: 300)])
            _ = await view.stopRecording()
        }
        view.keyDown(with: escape())
    }

    @Test func restingFingersAreMirroredWithTheirNumbers() {
        let (first, firstTouches, _) = viewer()
        let (second, secondTouches, _) = viewer()
        let mirror = TouchMirror()
        mirror.join(first)
        mirror.join(second)
        first.mouseMoved(with: mouse(.mouseMoved, 100, 300))
        first.keyDown(with: optionThree())
        run([first, second])
        #expect(second.mirroredFingers == [2] && ids(second, secondTouches) == [2])
        #expect(second.ghostFingerPositions == [CGPoint(x: 100, y: 300)])

        // The same finger cannot come down in the other while it rests there from here.
        second.mouseMoved(with: mouse(.mouseMoved, 200, 200))
        second.keyDown(with: optionThree())
        run([first, second])
        #expect(second.pinnedFingerPositions.isEmpty && ids(second, secondTouches) == [2] && ids(first, firstTouches) == [2])

        // A drag beside it is mirrored too, and its lift fades while the resting one stays.
        first.mouseDown(with: mouse(.leftMouseDown, 250, 500))
        run([first, second])
        #expect(ids(second, secondTouches) == [2, 0] && second.ghostFingerPositions.count == 2)
        first.mouseUp(with: mouse(.leftMouseUp, 250, 500))
        run([first, second], frames: 60)
        #expect(ids(second, secondTouches) == [2] && second.ghostFingerPositions == [CGPoint(x: 100, y: 300)])

        // Escape cancels them there as well.
        first.keyDown(with: escape())
        run([first, second], frames: 60)
        #expect(second.mirroredFingers.isEmpty && ids(second, secondTouches).isEmpty && second.ghostFingerPositions.isEmpty)
    }
}
