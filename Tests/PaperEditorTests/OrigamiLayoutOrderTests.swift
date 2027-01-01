import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

// Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
struct OrigamiLayoutOrderTests {
    private func load(_ name: String) throws -> PaperModel.Document {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name + ".origami")
        return try OrigamiImport.load(Data(contentsOf: file)).package.document
    }

    private func opened(_ name: String) throws -> Runtime {
        let runtime = Runtime(document: try load(name))
        runtime.advance(seconds: 0.1)
        return runtime
    }

    private func named(_ name: String, in layer: ResolvedLayer) -> ResolvedLayer? {
        if layer.name == name { return layer }
        for child in layer.children {
            if let found = named(name, in: child) { return found }
        }
        return nil
    }

    private func named(_ name: String, in layer: Layer) -> Layer? {
        if layer.name == name { return layer }
        for child in layer.children {
            if let found = named(name, in: child) { return found }
        }
        return nil
    }

    /// The Sublayer Placeholder of an imported Screen, which holds the layers nested in it.
    private func content(_ screen: ResolvedLayer?) throws -> ResolvedLayer {
        try #require(screen?.children.first { $0.isScreenContent })
    }

    private func content(_ screen: Layer?) throws -> Layer {
        try #require(screen?.children.first { $0.screenContent == true })
    }

    private func contains(_ ancestor: ResolvedLayer, _ id: LayerID) -> Bool {
        if ancestor.id == id { return true }
        return ancestor.children.contains { contains($0, id) }
    }

    @Test func stackPlacementRunsOppositeThePaintOrder() throws {
        // Origami keeps children back to front and hands them to Yoga reversed, so the
        // last child in the file is the first one laid out: the top of a column stack.
        let logic = try opened("Logic_Math")
        let artboard = try content(logic.resolved.children.first)
        let names = artboard.children.map(\.name)
        let controlsIndex = try #require(names.firstIndex(of: "Controls"))
        let cardIndex = try #require(names.firstIndex(of: "Card"))
        #expect(controlsIndex < cardIndex, "Card is painted over Controls")
        let controls = try #require(named("Controls", in: artboard))
        let card = try #require(named("Card", in: artboard))
        #expect(card.origin.y < controls.origin.y, "Card is laid out above Controls")

        let shimmer = try opened("Component_Shimmer")
        let group = try #require(content(shimmer.resolved.children.first).children.first)
        #expect(group.children.map(\.name) == ["Button", "Frame"])
        let button = try #require(named("Button", in: group))
        let frame = try #require(named("Frame", in: group))
        #expect(frame.origin.y < button.origin.y, "Frame is laid out above Button")
    }

    @Test func wrapPlacesTheLastChildFirstAndKeepsLoopOrder() throws {
        let runtime = try opened("Logic_Math")
        let artboard = try #require(runtime.resolved.children.first)
        let controls = try #require(named("Controls", in: artboard))
        #expect(controls.children.count == 3)
        let page = try #require(runtime.document.screen.children.first)
        let document = try #require(named("Controls", in: page))
        // Paint order and the children array itself are untouched.
        #expect(controls.children.map(\.id) == document.children.map(\.id))
        // The first cell of the wrap is the last child in the file.
        let first = controls.children.min { a, b in
            a.origin.y == b.origin.y ? a.origin.x < b.origin.x : a.origin.y < b.origin.y
        }
        #expect(first?.id == controls.children.last?.id)

        // A loop repeats a card inside an imported wrap: the copies stay in loop order
        // (instance 0 first, as Origami's loop puts them) and instance 0 is laid out
        // first, top left, where Origami shows it. The first pulse selects the scalar
        // option; the next selects the six-card loop.
        let loop = try opened("Loop_Index")
        loop.advance(seconds: 1.1)
        let loopArtboard = try #require(loop.resolved.children.first)
        let loopLayout = try #require(named("Layout", in: loopArtboard))
        let cards = loopLayout.children.filter { $0.name == "Card" }
        #expect(cards.count > 1)
        #expect(cards.map(\.instance) == Array(0..<cards.count))
        let firstCard = cards.min { a, b in
            a.origin.y == b.origin.y ? a.origin.x < b.origin.x : a.origin.y < b.origin.y
        }
        #expect(firstCard?.instance == 0)
    }

    @Test func paintAndHitOrderKeepOrigamiFrontOnTop() throws {
        // Layers_Layout: Nav Bar sits after Layout in the file and is not absolute; its
        // Menu is inside it.
        let layoutDocument = try load("Layers_Layout")
        let artboard = try content(layoutDocument.screen.children.first)
        let names = artboard.children.map(\.name)
        let layoutIndex = try #require(names.firstIndex(of: "Layout"))
        let navIndex = try #require(names.firstIndex(of: "Nav Bar"))
        #expect(layoutIndex < navIndex, "Nav Bar is painted over Layout")
        let navBar = try #require(artboard.children.first { $0.name == "Nav Bar" })
        #expect(!navBar.value(.absolute).boolValue)
        #expect(navBar.children.map(\.name) == ["Menu"])

        // Layer_Flip: Front is painted over Back and is the hit target in the middle.
        let flip = try opened("Layer_Flip")
        let group = try #require(content(flip.resolved.children.first).children.first)
        #expect(group.children.map(\.name) == ["Back", "Front"])
        let front = try #require(named("Front", in: group))
        let back = try #require(named("Back", in: group))
        let center = try #require(ViewerSnapshot.center(of: front.id, in: flip.resolved))
        let hits = flip.resolved.hits(at: center, options: .editing).map(\.layer)
        let frontIndex = try #require(hits.firstIndex(of: front.id))
        let backIndex = try #require(hits.firstIndex(of: back.id))
        #expect(frontIndex < backIndex, "Front is hit before Back")
        let top = try #require(hits.first)
        #expect(contains(front, top), "the topmost hit is inside Front")

        // Component_Shimmer: Frame is painted over Button; they do not overlap, so each
        // is hit at its own center.
        let shimmer = try opened("Component_Shimmer")
        let shimmerGroup = try #require(content(shimmer.resolved.children.first).children.first)
        let button = try #require(named("Button", in: shimmerGroup))
        let frame = try #require(named("Frame", in: shimmerGroup))
        let frameCenter = try #require(ViewerSnapshot.center(of: frame.id, in: shimmer.resolved))
        let frameTop = try #require(shimmer.resolved.hits(at: frameCenter, options: .editing).first?.layer)
        #expect(contains(frame, frameTop), "Frame is hit at its center")
        #expect(frameTop != button.id)
        let buttonCenter = try #require(ViewerSnapshot.center(of: button.id, in: shimmer.resolved))
        let buttonTop = try #require(shimmer.resolved.hits(at: buttonCenter, options: .editing).first?.layer)
        #expect(buttonTop == button.id, "Button is hit at its center")
    }

    @Test func shownNavBarIsLaidOutAboveLayout() throws {
        let document = try load("Layers_Layout")
        let artboard = try content(document.screen.children.first)
        let navBar = try #require(artboard.children.first { $0.name == "Nav Bar" })
        var resolved = ResolvedLayer(document.screen, overrides: [navBar.id: [.visible: .bool(true)]])
        resolved = resolved.laidOut()
        let laidOutArtboard = try #require(resolved.children.first)
        let layout = try #require(named("Layout", in: laidOutArtboard))
        let menu = try #require(named("Menu", in: laidOutArtboard))
        let shownBar = try #require(named("Nav Bar", in: laidOutArtboard))
        #expect(menu.origin.y < layout.origin.y, "Menu is laid out first")
        #expect(shownBar.origin.y <= layout.origin.y, "Nav Bar is not below Layout")
    }

    @Test func oversizedCenteredStackCentersItsChildLikeOrigami() throws {
        // Layer_Pivot: Transition is a 375-wide horizontal centered stack whose single
        // child, the 750-wide Scroll View, is wider than it. Yoga centers content that
        // overflows, so the Scroll View starts at -187.5 and Destination (315 wide) lands
        // at x = 30, centered in the screen as Origami shows it.
        let pivot = try opened("Layer_Pivot")
        let artboard = try #require(pivot.resolved.children.first)
        let transition = try #require(named("Transition", in: artboard))
        let scroll = try #require(transition.children.first { $0.name == "Scroll View" })
        #expect(scroll.size.width > transition.size.width)
        #expect(abs(scroll.origin.x - (transition.size.width - scroll.size.width) / 2) < 1e-6)
        #expect(abs(scroll.origin.x + 187.5) < 1e-6)
        let destination = try #require(named("Destination", in: scroll))
        let destinationX = transition.origin.x + scroll.origin.x + destination.origin.x
        #expect(abs(destinationX - (transition.size.width - destination.size.width) / 2) < 1e-6)
        #expect(abs(destinationX - 30) < 1e-6)
    }
}
