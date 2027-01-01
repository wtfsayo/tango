import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiOpenURLTests {
    private struct Rig {
        let runtime: Runtime
        let open: PatchNode
        let addresses: PatchNode
        let point = Point2(x: 50, y: 50)
        var result: [Value] { runtime.outputValues(PortRef(node: open.id, port: "result")) }

        init(links: [String] = ["https://example.org/page"]) {
            let card = Layer(name: "Card", kind: .view, properties: [
                .position: .point(.zero), .size: .size(Size2(width: 300, height: 300)),
            ])
            var screen = Layer(name: "Screen", kind: .screen)
            screen.children = [card]
            let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
            open = PatchNode(kind: OrigamiOpenURL.kind)
            addresses = PatchNode(kind: "loopOverArray", inputs: ["array": .array(links.map(Value.text))], valueType: .text)
            var graph = Graph(nodes: [touch, addresses, open])
            graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: open.id, port: "open"))
            graph.connect(from: PortRef(node: addresses.id, port: "value"), to: PortRef(node: open.id, port: "url"))
            runtime = Runtime(document: PaperModel.Document(screen: screen, graph: graph))
            runtime.tick(dt: 0)
        }

        func tick() { runtime.tick(dt: 1 / 60) }

        func click() {
            // Both events before one display callback. The up is processed a frame later.
            runtime.sendFromViewer(.touchDown(point))
            runtime.sendFromViewer(.touchUp(point))
            tick()
            tick()
        }
    }

    @Test func onlyViewerInputCanRequestReviewAndApprovalIsOneShot() throws {
        let rig = Rig()
        let runtime = rig.runtime
        runtime.send(.touchDown(rig.point))
        runtime.send(.touchUp(rig.point))
        rig.tick()
        rig.tick()
        #expect(runtime.openURLs.review == nil)
        #expect(rig.result == [.pulse(false)])

        rig.click()
        let first = try #require(runtime.openURLs.review)
        #expect(first.address == "https://example.org/page")
        #expect(rig.result == [.pulse(false)])
        rig.tick()
        rig.tick()
        #expect(!runtime.needsAnotherFrame)
        rig.click()
        #expect(runtime.openURLs.review == first)
        #expect(rig.result == [.pulse(false)])
        runtime.completeOpenURL(first, opened: false)
        runtime.completeOpenURL(first, opened: true)
        rig.tick()
        #expect(rig.result == [.pulse(false)])

        rig.click()
        let second = try #require(runtime.openURLs.review)
        #expect(first != second)
        runtime.completeOpenURL(first, opened: true)
        rig.tick()
        #expect(runtime.openURLs.review == second)
        #expect(rig.result == [.pulse(false)])
        runtime.completeOpenURL(second, opened: true)
        #expect(runtime.needsAnotherFrame)
        #expect(rig.result == [.pulse(false)])
        rig.tick()
        #expect(rig.result == [.pulse(true)])
        rig.tick()
        #expect(rig.result == [.pulse(false)])
    }

    @Test func onlyMatchingRowsHearTheWinningAddress() throws {
        let rig = Rig(links: ["https://example.org/one", "https://example.org/two", "https://example.org/one", ""])
        rig.click()
        let request = try #require(rig.runtime.openURLs.review)
        #expect(request.address == "https://example.org/one")
        rig.tick()
        rig.runtime.completeOpenURL(request, opened: true)
        rig.tick()
        #expect(rig.result == [.pulse(true), .pulse(false), .pulse(true), .pulse(false)])
        rig.tick()
        #expect(rig.result == Array(repeating: .pulse(false), count: 4))
        let empty = Rig(links: [""])
        empty.click()
        #expect(empty.runtime.openURLs.review == nil)
        #expect(empty.result == [.pulse(false)])
    }

    @Test func aLiveCableCannotRetargetTheReviewAndRemovingItsRowCancelsIt() throws {
        let session = OrigamiOpenURL.Session()
        var rows: [[Value]] = []
        var states: [(any Sendable)?] = []
        func frame(_ urls: [Value], pulse: Bool) {
            if pulse {
                session.markInput(at: 0)
                session.consumed(1)
            }
            _ = session.evaluate([[.pulse(pulse)], urls], rows: &rows, states: &states)
            session.endFrame()
        }
        frame([.text("https://example.org/first")], pulse: true)
        let first = try #require(session.review)
        frame([.text("https://example.org/second")], pulse: true)
        #expect(session.review?.address == "https://example.org/first")
        #expect(session.complete(first, opened: true))
        frame([.text("https://example.org/second")], pulse: false)
        #expect(rows == [[.pulse(true)]])
        frame([.text("https://example.org/second")], pulse: true)
        let second = try #require(session.review)
        frame([], pulse: false)
        #expect(session.review == nil)
        #expect(!session.complete(second, opened: true))
        #expect(rows.isEmpty)
    }

    @Test func competingPatchesShareOneReviewWithoutCrossingReplies() throws {
        let rig = Rig()
        var document = rig.runtime.document
        let input = PortRef(node: rig.open.id, port: "open")
        let tap = try #require(document.graph.connection(into: input)?.from)
        let other = PatchNode(kind: OrigamiOpenURL.kind, inputs: ["url": .text("https://example.org/other")])
        document.graph.add(other)
        document.graph.connect(from: tap, to: PortRef(node: other.id, port: "open"))
        let otherResult = PortRef(node: other.id, port: "result")
        rig.runtime.update(document: document)
        rig.tick()
        rig.click()
        let request = try #require(rig.runtime.openURLs.review)
        rig.runtime.completeOpenURL(request, opened: true)
        rig.tick()
        #expect(rig.result == [.pulse(request.address == "https://example.org/page")])
        #expect(rig.runtime.outputValue(otherResult) == .pulse(request.address == "https://example.org/other"))
        #expect(rig.runtime.openURLs.review == nil)
        rig.tick()
        #expect(rig.result == [.pulse(false)])
        #expect(rig.runtime.outputValue(otherResult) == .pulse(false))
    }

    @Test func editsAndRestartInvalidateOldReplies() throws {
        let rig = Rig()
        rig.click()
        let before = try #require(rig.runtime.openURLs.review)
        var document = rig.runtime.document
        _ = document.graph.update(rig.addresses.id) { $0.inputs["array"] = .array([.text("https://example.org/new")]) }
        rig.runtime.update(document: document)
        #expect(rig.runtime.openURLs.review == nil)
        rig.runtime.completeOpenURL(before, opened: true)
        rig.tick()
        #expect(rig.result == [.pulse(false)])
        rig.click()
        let after = try #require(rig.runtime.openURLs.review)
        #expect(after.address == "https://example.org/new")
        rig.runtime.restart()
        rig.runtime.completeOpenURL(after, opened: true)
        rig.tick()
        #expect(rig.result == [.pulse(false)])
        #expect(rig.runtime.openURLs.review == nil)
    }
}
