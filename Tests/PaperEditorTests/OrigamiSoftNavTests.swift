import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_TEMPLATES"] != nil))
struct OrigamiSoftNavTests {
    @Test func externalNavigationBarFollowsTheViewportAndPublishesTouchesAfterReopening() throws {
        let folder = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_TEMPLATES"])
        let url = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("Android.origami")
        var graph: OrigamiGraph?
        let result = try PrototypeImport.load(url, sourceProfile: .sRGB) { graph = $0 }
        let losses = result.warnings.filter { $0.contains("connection") || $0.contains("omitted") || $0.contains("no supported target") }
        #expect(losses.isEmpty, "\(losses)")
        let source = try #require(graph)
        let bar = try #require(source.rootPatches.first { $0.value.prototype == "material.SoftNav" })
        let layer = try #require(source.layers[bar.key])
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let runtime = Runtime(document: document)
        let frame = 0.016666667
        runtime.tick(dt: 1.0 / 60)
        let nav = try #require(runtime.resolved.find(layer.id))
        #expect(nav.origin == Point2(x: 0, y: 592))
        #expect(nav.size == Size2(width: 360, height: 48))
        let background = try #require(nav.children.first { $0.name == "Background" })
        #expect(background.origin == .zero)
        #expect(background.size == nav.size)
        func output(_ name: String) throws -> PortRef {
            let port = try #require(bar.value.outputs.first { $0.name == name })
            return try #require(source.routedOutputs[bar.key]?[port.id])
        }
        for action in 1...3 {
            let down = try output("Action \(action) Down")
            let tap = try output("Action \(action) Tap")
            let point = Point2(x: Double(100 * action - 20), y: 616)
            runtime.send(.touchDown(point))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(down)?.boolValue == true)
            runtime.send(.touchUp(point))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(down)?.boolValue == false)
            #expect(runtime.outputValue(tap)?.pulseValue == true)
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(tap)?.pulseValue == false)
        }
        let held = try output("Action 2 Long Press")
        let center = Point2(x: 180, y: 616)
        runtime.send(.touchDown(center))
        for tick in 0..<34 {
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(held) == .bool(tick >= 30))
        }
        runtime.send(.touchUp(center))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(held) == .bool(false))
    }
}
