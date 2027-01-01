import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's Clone Layer (builtin 7026): a live mirror of another view in the clone's own
/// frame, one clone per copy of that view.
@Suite struct OrigamiCloneTests {
    let frame = 1.0 / 60.0
    static let red = ColorValue(red: 1, green: 0, blue: 0)

    static func box(_ name: String, x: Double = 0, size: Double = 20) -> Layer {
        var layer = Layer(name: name, kind: .view, properties: [
            .position: .point(Point2(x: x, y: 0)), .size: .size(Size2(width: size, height: size)), .fill: .color(red),
        ])
        layer.origamiTransform = true
        return layer
    }

    static func clone(_ name: String, of source: LayerID?, x: Double = 200) -> Layer {
        var layer = Layer(name: name, kind: .view, properties: [
            .position: .point(Point2(x: x, y: 0)), .size: .size(Size2(width: 40, height: 40)),
        ])
        layer.origamiTransform = true
        layer.origamiClone = true
        if let source { layer.set(.cloneLayer, .text(source.uuidString)) }
        return layer
    }

    static func screen(_ children: [Layer]) -> Layer {
        Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 400, height: 400))], children: children)
    }

    func copy(_ id: LayerID, instance: Int = 0, in tree: ResolvedLayer) -> ResolvedLayer? {
        if tree.id == id, tree.instance == instance { return tree }
        for child in tree.children {
            if let found = copy(id, instance: instance, in: child) { return found }
        }
        return nil
    }

    func drawn(_ layer: ResolvedLayer) -> Int {
        1 + layer.children.reduce(0) { $0 + drawn($1) } + layer.cloneMirror.reduce(0) { $0 + drawn($1) }
    }

    @Test func theMirrorShowsTheSourceAtTheClonesCornerUnderItsOwnIDs() throws {
        var card = Self.box("Card", x: 30)
        card.set(.scale, .number(2))
        card.set(.rotation, .number(45))
        card.set(.opacity, .number(0.5))
        let clone = Self.clone("Clone", of: card.id, x: 100)
        let tree = ResolvedLayer(Self.screen([card, clone])).laidOut()
        let linked = tree.linkingClones()
        let mirror = try #require(copy(clone.id, in: linked)?.cloneMirror.first)
        #expect(mirror.id == OrigamiClone.mirrorID(of: card.id, in: .init(layer: clone.id, instance: 0)))
        #expect(mirror.id != card.id && mirror.isMirrored)
        #expect(mirror.origin == .zero && mirror.scale == 1 && mirror.rotation == 0)
        // What the source shows comes along: its fill, size and opacity.
        #expect(mirror.value(.fill) == .color(Self.red) && mirror.size == Size2(width: 20, height: 20) && mirror.opacity == 0.5)
        // The source stays where it is, and only it and the clone take touches.
        #expect(copy(card.id, in: linked)?.position == Point2(x: 30, y: 0))
        #expect(linked.hitTest(Point2(x: 105, y: 5)).first == clone.id)
        // The same frame made again gives the mirror the same IDs, so what drew it is kept.
        #expect(tree.linkingClones() == linked)
        // A tree without a clone is left as it is.
        let plain = ResolvedLayer(Self.screen([card])).laidOut()
        #expect(plain.linkingClones() == plain)
    }

    @Test func noneItselfMissingAndLoopingChainsShowNothing() throws {
        let card = Self.box("Card")
        let none = Self.clone("None", of: nil)
        var itself = Self.clone("Itself", of: nil)
        itself.set(.cloneLayer, .text(itself.id.uuidString))
        let missing = Self.clone("Missing", of: UUID())
        var first = Self.clone("A", of: nil)
        let second = Self.clone("B", of: first.id)
        first.set(.cloneLayer, .text(second.id.uuidString))
        // A chain that ends at a view is allowed: C shows D, which shows the card.
        let last = Self.clone("D", of: card.id)
        let chained = Self.clone("C", of: last.id)
        var hidden = Self.box("Hidden")
        hidden.set(.visible, .bool(false))
        let unrendered = Self.clone("Unrendered", of: hidden.id)
        let linked = ResolvedLayer(Self.screen([card, none, itself, missing, first, second, last, chained, hidden, unrendered]))
            .laidOut().linkingClones()
        for layer in [none, itself, missing, first, second, unrendered] {
            #expect(copy(layer.id, in: linked)?.cloneMirror.isEmpty == true, "\(layer.name)")
        }
        let shown = try #require(copy(chained.id, in: linked)?.cloneMirror.first)
        #expect(shown.isClone && shown.id == OrigamiClone.mirrorID(of: last.id, in: .init(layer: chained.id, instance: 0)))
        let inner = try #require(shown.cloneMirror.first)
        #expect(inner.value(.fill) == .color(Self.red) && inner.isMirrored)
    }

    @Test func aCloneInsideWhatItMirrorsShowsNothingThere() throws {
        var group = Layer(name: "Group", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        group.origamiTransform = true
        let card = Self.box("Card")
        let clone = Self.clone("Clone", of: group.id, x: 40)
        group.children = [card, clone]
        let linked = ResolvedLayer(Self.screen([group])).laidOut().linkingClones()
        let mirror = try #require(copy(clone.id, in: linked)?.cloneMirror.first)
        #expect(mirror.children.count == 2)
        #expect(mirror.children.last?.isClone == true && mirror.children.last?.cloneMirror.isEmpty == true)
    }

    /// Each level holds two clones of the level below, so what is drawn would double every
    /// level; the mirrors stop at `mostMirroredViews` and the nearest levels still show.
    @Test func nestedFanoutStaysWithinTheBudget() throws {
        var levels: [Layer] = []
        var below = Self.box("Level 0")
        levels.append(below)
        for level in 1..<30 {
            var group = Layer(name: "Level \(level)", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
            group.origamiTransform = true
            group.children = [Self.clone("Left \(level)", of: below.id, x: 0), Self.clone("Right \(level)", of: below.id, x: 50)]
            levels.append(group)
            below = group
        }
        let tree = ResolvedLayer(Self.screen(levels)).laidOut()
        let linked = tree.linkingClones()
        #expect(drawn(linked) <= drawn(tree) + OrigamiClone.mostMirroredViews)
        let near = try #require(copy(levels[2].children[0].id, in: linked)?.cloneMirror.first)
        #expect(near.children.allSatisfy { !$0.cloneMirror.isEmpty })
        // Some level's mirror did not fit and shows nothing.
        #expect((1..<30).contains { copy(levels[$0].children[0].id, in: linked)?.cloneMirror.isEmpty == true })
    }

    @Test func cloneRepeatsOncePerSourceCopyAndReadsItsLoopsPerCopy() throws {
        let card = Self.box("Card")
        let clone = Self.clone("Clone", of: card.id)
        let xs = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(100), "value2": .number(200)],
                           valueType: .number, inputCount: 3)
        let shown = PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(true), "value1": .bool(false)],
                              valueType: .bool, inputCount: 2)
        // A longer loop of its own does not add clones.
        let ys = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(10), "value1": .number(20), "value2": .number(30), "value3": .number(40)],
                           valueType: .number, inputCount: 4)
        var doc = Document(screen: Self.screen([card, clone]), graph: Graph(nodes: [xs, shown, ys]))
        let cardView = try #require(doc.graph.viewNode(layer: card.id))
        let cloneView = try #require(doc.graph.viewNode(layer: clone.id))
        doc.graph.connect(from: .init(node: xs.id, port: "loop"), to: .init(node: cardView.id, port: "x"))
        doc.graph.connect(from: .init(node: shown.id, port: "loop"), to: .init(node: cloneView.id, port: "visible"))
        doc.graph.connect(from: .init(node: ys.id, port: "loop"), to: .init(node: cloneView.id, port: "y"))
        let runtime = Runtime(document: doc)
        runtime.tick(dt: frame)
        let copies = runtime.resolved.children.filter { $0.id == clone.id }
        #expect(copies.map(\.instance) == [0, 2])
        #expect(copies.map(\.position.y) == [10, 30])
        let linked = runtime.resolved.linkingClones()
        let mirror = try #require(copy(clone.id, instance: 2, in: linked)?.cloneMirror.first)
        #expect(mirror.instance == 2 && mirror.id == OrigamiClone.mirrorID(of: card.id, in: .init(layer: clone.id, instance: 2)))
    }

    @Test func aCableChoosesTheSourceAndAHiddenSourceKeepsTheCount() throws {
        let looped = Self.box("Looped")
        let single = Self.box("Single", x: 100)
        let clone = Self.clone("Clone", of: nil)
        let xs = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(50)], valueType: .number, inputCount: 2)
        let name = PatchNode(kind: "value", inputs: ["value": .text(looped.id.uuidString)], valueType: .text)
        var doc = Document(screen: Self.screen([looped, single, clone]), graph: Graph(nodes: [xs, name]))
        let loopedView = try #require(doc.graph.viewNode(layer: looped.id))
        let cloneView = try #require(doc.graph.viewNode(layer: clone.id))
        doc.graph.connect(from: .init(node: xs.id, port: "loop"), to: .init(node: loopedView.id, port: "x"))
        doc.graph.connect(from: .init(node: name.id, port: "value"), to: .init(node: cloneView.id, port: LayerProperty.cloneLayer.rawValue))
        let runtime = Runtime(document: doc)
        runtime.tick(dt: frame)
        func count() -> Int { runtime.resolved.children.filter { $0.id == clone.id }.count }
        #expect(count() == 2)
        #expect(copy(clone.id, instance: 1, in: runtime.resolved.linkingClones())?.cloneMirror.first?.instance == 1)

        // Hidden, the view is not there: the clone keeps its count and shows nothing.
        var hidden = doc
        hidden.screen.update(looped.id) { $0.set(.visible, .bool(false)) }
        runtime.update(document: hidden)
        runtime.tick(dt: frame)
        #expect(count() == 2)
        #expect(runtime.resolved.linkingClones().children.filter { $0.id == clone.id }.allSatisfy { $0.cloneMirror.isEmpty })

        var other = doc
        let index = try #require(other.graph.nodes.firstIndex { $0.id == name.id })
        other.graph.nodes[index].inputs["value"] = .text(single.id.uuidString)
        runtime.update(document: other)
        runtime.tick(dt: frame)
        #expect(count() == 1)
        #expect(runtime.resolved.linkingClones().children.first { $0.id == clone.id }?.cloneMirror.first?.value(.position)
            == .point(.zero))
    }

    @Test func eachComponentInstanceMirrorsItsOwnCopy() throws {
        let outside = Self.box("Outside")
        let card = Self.box("Card")
        var root = Layer(name: "Root", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        let inner = Self.clone("Inner", of: card.id)
        let away = Self.clone("Away", of: outside.id)
        root.children = [card, inner, away]
        let definition = ComponentDefinition(name: "Tile", root: root)
        let first = Layer(name: "First", kind: .component, component: ComponentUse(id: definition.id))
        let second = Layer(name: "Second", kind: .component, component: ComponentUse(id: definition.id))
        var doc = Document(screen: Self.screen([outside, first, second]))
        doc.components = [definition]
        let expanded = ComponentExpansion.expand(doc)
        for instance in [first.id, second.id] {
            let clone = try #require(expanded.screen.find(ComponentExpansion.derive(instance, inner.id)))
            #expect(clone.cloneSource == ComponentExpansion.derive(instance, card.id))
            #expect(expanded.screen.find(ComponentExpansion.derive(instance, away.id))?.cloneSource == outside.id)
        }
    }

    @Test func copiesRemapAndTheCloneSurvivesSaving() throws {
        let card = Self.box("Card")
        let elsewhere = Self.box("Elsewhere")
        var group = Layer(name: "Group", kind: .view, children: [card, Self.clone("Clone", of: card.id), Self.clone("Far", of: elsewhere.id)])
        let copied = LayerID()
        group.remapCloneSources { $0 == card.id ? copied : nil }
        #expect(group.children[1].cloneSource == copied)
        #expect(group.children[2].cloneSource == elsewhere.id)

        let clone = group.children[1]
        #expect(clone.applicable.contains(.cloneLayer) && !clone.applicable.contains(.fill))
        #expect(!card.applicable.contains(.cloneLayer))
        let reopened = try Document.decode(from: Document(screen: Self.screen([group])).encoded())
        let back = try #require(reopened.screen.find(clone.id))
        #expect(back.isClone && back.cloneSource == copied)
    }
}
