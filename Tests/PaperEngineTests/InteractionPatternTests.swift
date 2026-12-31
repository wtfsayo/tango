import Foundation
import Testing
import PaperModel
@testable import PaperEngine
import PaperGallery

@Suite struct InteractionPatternTests {
    private let frame = 1.0 / 60

    private func make(_ id: String, layer name: String) throws -> (Runtime, LayerID) {
        let item = try #require(Gallery.item(id))
        let document = try item.load().document
        let layer = try #require(document.screen.flattened.first { $0.name == name })
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        return (runtime, layer.id)
    }

    private func move(_ runtime: Runtime, from: Point2, to: Point2, steps: Int = 8) {
        runtime.send(.touchDown(from))
        runtime.tick(dt: frame)
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            runtime.send(.touchMoved(Point2(x: from.x + (to.x - from.x) * t,
                                           y: from.y + (to.y - from.y) * t)))
            runtime.tick(dt: frame)
        }
    }

    private func tap(_ runtime: Runtime, at point: Point2) {
        runtime.send(.touchDown(point)); runtime.tick(dt: frame)
        runtime.send(.touchUp(point)); runtime.tick(dt: frame)
    }

    @Test func sheetTracksAndSettlesAtAProjectedDetent() throws {
        let (runtime, sheet) = try make("detents", layer: "Sheet")
        let start = Point2(x: 200, y: 490), end = Point2(x: 200, y: 220)
        move(runtime, from: start, to: end)
        let during = try #require(runtime.resolved.find(sheet)).position.y
        #expect(during < 350)
        runtime.send(.touchUp(end)); runtime.tick(dt: frame)
        runtime.settle(within: 4)
        let final = try #require(runtime.resolved.find(sheet)).position.y
        #expect(abs(final - 180) < 1)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func sheetCanBeCaughtWhileSettling() throws {
        let (runtime, sheet) = try make("detents", layer: "Sheet")
        let start = Point2(x: 200, y: 490), end = Point2(x: 200, y: 300)
        move(runtime, from: start, to: end)
        runtime.send(.touchUp(end)); runtime.tick(dt: frame)
        runtime.advance(seconds: 0.05)
        let y = try #require(runtime.resolved.find(sheet)).position.y
        let grab = Point2(x: 200, y: y + 30)
        runtime.send(.touchDown(grab)); runtime.tick(dt: frame)
        runtime.advance(seconds: 0.1)
        #expect(abs(try #require(runtime.resolved.find(sheet)).position.y - y) < 0.01)
        runtime.send(.touchMoved(Point2(x: grab.x, y: grab.y + 20))); runtime.tick(dt: frame)
        let caught = try #require(runtime.resolved.find(sheet)).position.y
        #expect(abs(caught - y - 20) < 0.01)
        runtime.send(.touchCancelled(id: 0)); runtime.tick(dt: frame)
        runtime.settle(within: 4)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func swipeCardOpensAndCloses() throws {
        let (runtime, card) = try make("swipe-card", layer: "Card")
        let left = Point2(x: 100, y: 300)
        move(runtime, from: Point2(x: 220, y: 300), to: left)
        #expect(try #require(runtime.resolved.find(card)).position.x < 0)
        runtime.send(.touchUp(left)); runtime.tick(dt: frame)
        runtime.settle(within: 4)
        #expect(abs(try #require(runtime.resolved.find(card)).position.x - -78) < 1)
        let right = Point2(x: 260, y: 300)
        move(runtime, from: Point2(x: 100, y: 300), to: right)
        runtime.send(.touchUp(right)); runtime.tick(dt: frame)
        runtime.settle(within: 4)
        #expect(abs(try #require(runtime.resolved.find(card)).position.x - 20) < 1)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func carouselSnapsAndDoesNotLeaveItsStops() throws {
        let (runtime, cards) = try make("snap-scroll", layer: "Cards")
        let end = Point2(x: 60, y: 360)
        move(runtime, from: Point2(x: 350, y: 360), to: end)
        runtime.send(.touchUp(end)); runtime.tick(dt: frame)
        runtime.settle(within: 4)
        let x = try #require(runtime.resolved.find(cards)).position.x
        #expect([-584.0, -282.0, 20.0].contains { abs($0 - x) < 1 })
        #expect(x < 20)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func navigationPushesAndReturns() throws {
        let (runtime, coast) = try make("animated-nav", layer: "Coast")
        #expect(runtime.resolved.find(coast) == nil)
        tap(runtime, at: Point2(x: 200, y: 325))
        runtime.settle(within: 4)
        #expect(runtime.resolved.find(coast) != nil)
        tap(runtime, at: Point2(x: 200, y: 675))
        runtime.settle(within: 4)
        #expect(runtime.resolved.find(coast) == nil)
        #expect(!runtime.needsAnotherFrame)
    }
}
