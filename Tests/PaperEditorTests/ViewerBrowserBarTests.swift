import AppKit
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct ViewerBrowserBarTests {
    @Test func browserButtonsFollowTheLiveGraphAndOnlySendEnabledPulses() throws {
        _ = NSApplication.shared
        let chrome = PatchNode(kind: "origamiBrowserChrome", inputs: [
            "enabled": .bool(true), "url": .text("example.test/items"),
            "enableBack": .bool(true), "enableForward": .bool(false),
        ])
        let buttons = PatchNode(kind: "origamiBrowserButtons")
        // A Back pulse makes Forward available, without any edit or restart.
        let history = PatchNode(kind: "switch")
        var graph = Graph(nodes: [buttons, history, chrome])
        graph.connect(from: .init(node: buttons.id, port: "back"), to: .init(node: history.id, port: "flip"))
        graph.connect(from: .init(node: history.id, port: "on"), to: .init(node: chrome.id, port: "enableForward"))
        let doc = PaperModel.Document(graph: graph)
        let store = DocumentStore(package: DocumentPackage(document: doc))
        let viewer = ViewerView(store: store, sendsRequests: false)
        defer { viewer.stop() }
        let cell = ViewerDeckCell(id: nil, viewer: viewer, documentStore: store)
        cell.frame = NSRect(x: 0, y: 0, width: 300, height: 560)
        cell.layoutSubtreeIfNeeded()
        func bar() -> ViewerBrowserBar? { cell.subviews.compactMap { $0 as? ViewerBrowserBar }.first }
        func frame(back: Bool = false, forward: Bool = false) {
            viewer.advance(by: ViewerSnapshot.frameLength)
            cell.layoutSubtreeIfNeeded()
            #expect(viewer.runtime.outputValue(.init(node: buttons.id, port: "back")) == .pulse(back))
            #expect(viewer.runtime.outputValue(.init(node: buttons.id, port: "forward")) == .pulse(forward))
        }
        func applyEdit() {
            viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
            frame()
        }

        let first = try #require(bar())
        #expect(first.address.stringValue == "example.test/items")
        #expect(!first.address.isEditable && !first.address.isSelectable)
        #expect(first.back.isEnabled && !first.forward.isEnabled)
        first.back.performClick(nil)
        frame(back: true)
        frame()
        #expect(bar()?.forward.isEnabled == true)

        let address = "https://example.test/a/long/path/that/does/not/fit/inside/the/field"
        store.setLiteral(.text(address), node: chrome.id, port: "url")
        store.setLiteral(.bool(false), node: chrome.id, port: "enableBack")
        applyEdit()
        let updated = try #require(bar())
        #expect(updated.address.stringValue == address)
        #expect(!updated.back.isEnabled && updated.forward.isEnabled)
        // Even an action sent directly to the target must respect the graph's flags.
        updated.back.sendAction(updated.back.action, to: updated.back.target)
        updated.forward.performClick(nil)
        frame(forward: true)
        frame()

        store.setLiteral(.bool(false), node: chrome.id, port: "enabled")
        applyEdit()
        #expect(bar() == nil)
        #expect(cell.stageRect == cell.bounds)
        updated.forward.sendAction(updated.forward.action, to: updated.forward.target)
        frame()
        store.setLiteral(.bool(true), node: chrome.id, port: "enabled")
        applyEdit()
        #expect(bar()?.address.stringValue == address)
        store.deletePatches([chrome.id])
        applyEdit()
        #expect(bar() == nil)
        #expect(cell.stageRect == cell.bounds)
    }

    @Test func barReservesSpaceAboveTheWholeScreenAndKeepsClicksOutOfThePrototype() throws {
        var doc = PaperModel.Document.blank(for: .iPhone18Pro)
        _ = doc.graph.add(PatchNode(kind: "origamiBrowserChrome", inputs: [
            "enabled": .bool(true), "enableBack": .bool(true),
        ]))
        let store = DocumentStore(package: DocumentPackage(document: doc))
        let viewer = ViewerView(store: store, sendsRequests: false)
        defer { viewer.stop() }
        viewer.fillsWindow = true
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 850))
        let cell = ViewerDeckCell(id: nil, viewer: viewer, documentStore: store)
        root.addSubview(cell)
        for framed in [false, true] {
            _ = cell.setDocumentFrame(document: store.fullDocument, scope: nil,
                                      showsDeviceFrame: framed, showsDynamicIsland: false)
            cell.isTiltMode = framed
            #expect((cell.frameKind == .iPhone18Pro) == framed)
            for width in [CGFloat(180), 400] {
                cell.frame = NSRect(x: 10, y: 10, width: width, height: 640)
                root.layoutSubtreeIfNeeded()
                let bar = try #require(cell.subviews.compactMap { $0 as? ViewerBrowserBar }.first)
                let stage = try #require(cell.stageRect)
                #expect(stage.maxY == bar.frame.minY && bar.frame.maxY == cell.bounds.maxY)
                #expect(bar.forward.frame.maxX <= bar.address.frame.minX && bar.address.frame.maxX <= bar.bounds.maxX)
                let point = bar.convert(NSPoint(x: bar.back.frame.midX, y: bar.back.frame.midY), to: root)
                #expect(cell.hitTest(point) === bar.back)
                let screen = viewer.host.screenSize
                #expect(viewer.host.origin.x >= -0.01 && viewer.host.origin.y >= -0.01)
                #expect(viewer.host.origin.x + screen.width * viewer.host.scale <= viewer.bounds.width + 0.01)
                #expect(viewer.host.origin.y + screen.height * viewer.host.scale <= viewer.bounds.height + 0.01)
                #expect(viewer.convert(viewer.bounds, to: cell).maxY <= bar.frame.minY + 0.01)
            }
        }
    }
}
