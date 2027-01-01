import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiSliderImportTests {
    private func reopen(_ edits: [String: Value]) throws -> (Runtime, ResolvedLayer, PortRef) {
        let folder = try #require(try OrigamiFixture.stockFolders()["ios.Slider"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches.first { $0.value.prototype == "ios.Slider" })
        var edited = imported
        for (name, value) in edits {
            let index = try #require(instance.value.inputs.firstIndex { $0.name == name })
            let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
            let slot = try #require(edited.graph.nodes.firstIndex { $0.id == driver.id })
            edited.graph.nodes[slot].inputs["value"] = value
        }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: edited.encoded()))
        for _ in 0..<3 { runtime.tick(dt: 1 / 60) }
        let id = try #require(source.layers[instance.key]?.id)
        let slider = try #require(runtime.resolved.find(id))
        let output = try #require(instance.value.outputs.first { $0.name == "Progress" })
        let progress = try #require(source.routedOutputs[instance.key]?[output.id])
        return (runtime, slider, progress)
    }

    @Test func positionAndGlyphsDetermineTheVisibleTrack() throws {
        let offset = Point2(x: 13, y: -11)
        let (_, slider, _) = try reopen(["Position": .point(offset), "Min Glyph": .text("quiet.png"),
                                         "Max Glyph": .text("loud.png")])
        #expect(slider.position == offset)
        let minimum = try #require(slider.children.first { $0.name == "Min Glyph" })
        let maximum = try #require(slider.children.first { $0.name == "Max Glyph" })
        #expect(minimum.kind == .image && minimum.value(.image) == .text("quiet.png"))
        #expect(maximum.kind == .image && maximum.value(.image) == .text("loud.png"))
        #expect(minimum.size == Size2(width: 24, height: 24) && maximum.size == minimum.size)
        #expect(minimum.origin == Point2(x: 16, y: 10))
        #expect(maximum.origin == Point2(x: 260, y: 10))
        let rail = try #require(slider.children.first { $0.name == "Slider Track" })
        #expect(rail.origin.x == 48 && rail.size.width == 204)
        let (_, empty, _) = try reopen([:])
        #expect(empty.children.map(\.name) == ["Slider Track"])
        #expect(empty.children.first?.size.width == 268)
    }

    @Test func thumbKeepsItsOuterStrokeAndIndependentShadowsAfterResizing() throws {
        let (_, slider, _) = try reopen(["Thumb Size": .number(32)])
        let rail = try #require(slider.children.first { $0.name == "Slider Track" })
        let target = try #require(rail.children.first { $0.name == "Thumb Touch Target" })
        let shadow = try #require(target.children.first)
        let thumb = try #require(shadow.children.first)
        #expect(shadow.size == Size2(width: 32, height: 32) && thumb.size == shadow.size)
        #expect(shadow.origamiBorderPosition == .center)
        #expect(thumb.origamiBorderPosition == .outside)
        #expect(thumb.origamiRectangle && !thumb.value(.smoothing).boolValue)
        #expect(shadow.value(.shadowOpacity) == .number(0.15))
        #expect(thumb.value(.shadowOpacity) == .number(0.06))
    }

    @Test func trackTapUsesTheLocalPositionBeforeReleaseAndRespectsBothSwitches() throws {
        for (tap, disabled) in [(true, false), (false, false), (true, true)] {
            let (runtime, slider, progress) = try reopen([
                "Position": .point(.init(x: 12, y: 20)), "Min Glyph": .text("quiet.png"),
                "Tap to Set": .bool(tap), "Disabled": .bool(disabled),
            ])
            let rail = try #require(slider.children.first { $0.name == "Slider Track" })
            let center = try #require(ViewerSnapshot.center(of: rail.id, in: runtime.resolved))
            // One glyph leaves 236 points of rail and 208 of thumb travel.
            let point = Point2(x: center.x + 52, y: center.y)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(progress) == .number(0.5))
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1 / 60)
            runtime.advance(seconds: 0.1)
            if tap && !disabled {
                let moving = try #require(runtime.outputValue(progress)?.numberValue)
                #expect(moving > 0.5 && moving < 0.75)
            }
            runtime.advance(seconds: 0.45)
            #expect(runtime.outputValue(progress) == .number(tap && !disabled ? 0.75 : 0.5))
        }
    }
}
