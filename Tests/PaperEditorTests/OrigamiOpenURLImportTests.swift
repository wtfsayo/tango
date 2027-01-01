import AppKit
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiOpenURLImportTests {
    @MainActor @Test func onlyUnambiguousHTTPSAddressesAreReviewable() throws {
        let address = "https://example.org:443/a%20page?item=1&next=%2Fdocs#part-2"
        #expect(ViewerURLReview.destination(address)?.absoluteString == address)
        for rejected in [
            "", "http://example.org", "file:///tmp/test", "tango://install", "javascript:alert(0)",
            "https://", "https://user@example.org", "https://user:secret@example.org",
            "https://example.org@other.org", "https://example.org:444", "https://example.org:",
            "https://ex%61mple.org", "https://example.org\\@other.org", "https://example.org/a b",
            "https://localhost", "https://home.local", "https://127.1", "https://[::1]", "https://0x7f000001",
            "https://example.org/\u{202E}elpmaxe", "https://example.org/\npath", "https://example.org/%ZZ",
            "https://example.org/" + String(repeating: "x", count: 4096),
        ] {
            #expect(ViewerURLReview.destination(rejected) == nil)
        }
    }

    @MainActor @Test func reviewShowsTheFullAddressAsPlainTextAndDefaultsToCancel() throws {
        _ = NSApplication.shared
        let address = "https://example.org/" + String(repeating: "a", count: 1200) + "?last=1#end"
        let url = try #require(ViewerURLReview.destination(address))
        let alert = ViewerURLReview.alert(for: url)
        let text = try #require((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)
        #expect(text.string == address)
        #expect(!text.isEditable && !text.isAutomaticLinkDetectionEnabled && !text.isAutomaticDataDetectionEnabled)
        #expect(alert.buttons.first?.title == "Cancel")
        #expect(alert.buttons.last?.keyEquivalent == "")
    }

    @Test func importedStartAndResultCablesSurviveEditingWithoutAuthority() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        #expect(!PatchRegistry.standard.library.contains { $0.kind == OrigamiOpenURL.kind })
        #expect(PatchGuide.patch(OrigamiOpenURL.kind) != nil)
        var document = imported.package.document
        let start = try #require(document.graph.nodes.first { $0.kind == "startPulse" })
        let tagged = try #require(document.graph.nodes.first { $0.kind == OrigamiOpenURL.kind && $0.name == "Read" })
        let legacy = try #require(document.graph.nodes.first { $0.kind == OrigamiOpenURL.kind && $0.name == "Next" })
        #expect(tagged.inputs["url"] == .text("https://example.org/read"))
        #expect(legacy.inputs["url"] == .text("https://example.org/next"))
        #expect(tagged.inputs["open"] == nil)
        let result = PortRef(node: tagged.id, port: "result")
        _ = document.graph.update(tagged.id) { $0.inputs["url"] = .text("https://example.org/edited") }
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: document, assets: [:]).fileWrapper())
        let reopened = try PaperModel.Document.decode(from: package.document.encoded())
        #expect(reopened.graph.nodes.first { $0.id == tagged.id }?.inputs["url"] == .text("https://example.org/edited"))
        #expect(reopened.graph.connection(into: PortRef(node: tagged.id, port: "open"))?.from == PortRef(node: start.id, port: "pulse"))
        #expect(reopened.graph.connection(into: PortRef(node: legacy.id, port: "open"))?.from == result)
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: start.id, port: "pulse")) == .pulse(true))
        #expect(runtime.openURLs.review == nil)
        #expect(runtime.outputValue(result) == .pulse(false))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.openURLs.review == nil)
        #expect(runtime.outputValue(PortRef(node: legacy.id, port: "result")) == .pulse(false))
    }

    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let nodes = b.vector(3)
        b.link(b.slot(graph, 9), nodes)
        typealias Port = (id: UInt64, tag: UInt64, url: String?)
        func patch(_ id: UInt64, _ name: String, _ inputs: [Port], _ output: Port) {
            let node = b.table(7, [0, id == 3 ? 2 : 1, 4, 5, 6])
            b.link(nodes + Int(id) * 4, node)
            b.number(b.slot(node, 0), id, 8)
            if id == 3 {
                let prototype = b.string("builtin.open.url")
                b.link(b.slot(node, 2), prototype)
            } else {
                b.number(b.slot(node, 1), id == 1 ? 4021 : 11006, 2)
            }
            let title = b.string(name)
            b.link(b.slot(node, 4), title)
            for (side, ports) in [(5, inputs), (6, [output])] {
                let vector = b.vector(ports.count)
                b.link(b.slot(node, side), vector)
                for (index, spec) in ports.enumerated() {
                    let port = b.table(5, spec.url == nil ? [0, 1, 3] : [0, 1, 3, 4])
                    b.link(vector + (index + 1) * 4, port)
                    b.number(b.slot(port, 0), spec.id, 8)
                    b.number(b.slot(port, 1), spec.tag, 8)
                    let type = OrigamiFixture.typeInfo(&b, type: spec.url == nil ? 5 : 11, subtype: spec.url == nil ? 1 : 0)
                    b.link(b.slot(port, 3), type)
                    if let url = spec.url {
                        let stored = b.table(9, [0, 8])
                        b.link(b.slot(port, 4), stored)
                        b.number(b.slot(stored, 0), 11, 1)
                        let text = b.string(url)
                        b.link(b.slot(stored, 8), text)
                    }
                }
            }
        }
        patch(1, "Start", [], (11, 100, nil))
        patch(2, "Read", [(21, 101, "https://example.org/read"), (22, 100, nil)], (23, 200, nil))
        patch(3, "Next", [(31, 0, nil), (32, 0, "https://example.org/next")], (33, 0, nil))
        let cables = b.vector(2)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 11), to: (2, 22))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (2, 23), to: (3, 31))
        return b.data
    }
}
