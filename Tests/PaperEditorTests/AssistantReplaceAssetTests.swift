import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// `replace_asset`: every typed use of one of the document's files points at another of its
/// files, on the screens and in this document's components, as one undoable step that never
/// touches the files themselves, words that only read like the name, or other files' uses.
@MainActor
@Suite struct AssistantReplaceAssetTests {
    struct Fixture {
        var store: DocumentStore
        var hero: Layer, caption: Layer, lens: Layer, clip: Layer, room: Layer, avatarUse: Layer, guest: Layer
        var badge: Layer, nested: Layer
        var avatar: ComponentDefinition, row: ComponentDefinition
        var photo: PatchNode, label: PatchNode, heroSource: PatchNode, bannerSource: PatchNode
        var sound: PatchNode, kit: PatchNode
    }

    private static let files: [String: Data] = [
        "photo.png": Data([1]), "other.jpg": Data([2]), "guest.png": Data([3]), "banner.png": Data([4]),
        "unused.png": Data([5]), "clip.mov": Data([6]), "alt.mp4": Data([7]), "tap.wav": Data([8]),
        "click.wav": Data([9]), "ding.m4a": Data([10]), "chair.usdz": Data([11]), "stool.obj": Data([12]),
        "sky.hdr": Data([13]),
    ]

    private func fixture(library: String? = nil) -> Fixture {
        // Avatar: a Photo input that reaches its picture, a Label input that reaches nothing,
        // and a badge that shows the file itself.
        let picture = Layer.new(.image, name: "Picture")
        var badge = Layer.new(.image, name: "Badge")
        badge.set(.image, .text("photo.png"))
        let pictureView = PatchNode.view(of: picture.id)
        let photo = PatchNode(kind: PatchKind.componentInput, name: "Photo", inputs: ["value": .text("photo.png")], valueType: .text)
        let label = PatchNode(kind: PatchKind.componentInput, name: "Label", inputs: ["value": .text("photo.png")], valueType: .text)
        var avatarGraph = Graph(nodes: [pictureView, PatchNode.view(of: badge.id), photo, label])
        avatarGraph.connect(from: PortRef(node: photo.id, port: "value"), to: PortRef(node: pictureView.id, port: "image"))
        let avatar = ComponentDefinition(name: "Avatar", root: Layer(name: "Avatar", kind: .view, children: [picture, badge]),
                                         graph: avatarGraph, library: library)
        let overrides: [String: Value] = [photo.id.uuidString: .text("photo.png"), label.id.uuidString: .text("photo.png")]
        // Row, made in this document: an Avatar inside another component.
        let nested = avatar.instance(inputs: overrides)
        let row = ComponentDefinition(name: "Row", root: Layer(name: "Row", kind: .view, children: [nested]))

        var hero = Layer.new(.image, name: "Hero")
        hero.set(.image, .text("photo.png"))
        var caption = Layer.new(.text, name: "Caption")
        caption.set(.text, .text("photo.png"))
        var lens = Layer.new(.shader, name: "Lens")
        lens.shader = ShaderUse(source: "struct Inputs { texture photo; };\nfloat4 shader(Frame frame, Inputs in) { return float4(1); }",
                                inputs: ["photo": .text("photo.png")])
        var clip = Layer.new(.video, name: "Clip")
        clip.set(.video, .text("clip.mov"))
        let banner = Layer.new(.image, name: "Banner")
        let bannerCaption = Layer.new(.text, name: "Banner caption")
        var home = Layer.new(.view, name: "Home")
        home.page = true
        home.children = [hero, caption, lens, clip, banner, bannerCaption]

        var room = Layer.new(.scene, name: "Room")
        room.scene = SceneUse(objects: [
            SceneObject(id: "crate", name: "Crate", shape: .box, values: ["texture": .text("photo.png")]),
            SceneObject(id: "chair", name: "Chair", shape: .model, model: "chair.usdz"),
        ], values: ["environment": .text("sky.hdr")])
        let avatarUse = avatar.instance(name: "Profile", inputs: overrides)
        let guest = avatar.instance(name: "Guest", inputs: [photo.id.uuidString: .text("guest.png")])
        var gallery = Layer.new(.view, name: "Gallery")
        gallery.page = true
        gallery.children = [room, avatarUse, guest]

        var screen = Layer.new(.screen)
        screen.children = [home, gallery]
        let heroView = PatchNode.view(of: hero.id), captionView = PatchNode.view(of: caption.id)
        let bannerView = PatchNode.view(of: banner.id), bannerCaptionView = PatchNode.view(of: bannerCaption.id)
        let heroSource = PatchNode(kind: "value", name: "Hero source", inputs: ["value": .text("photo.png")], valueType: .text)
        let captionSource = PatchNode(kind: "value", name: "Caption source", inputs: ["value": .text("photo.png")], valueType: .text)
        // One value shown as a picture and as words: which file it names is not all it is.
        let bannerSource = PatchNode(kind: "value", name: "Banner source", inputs: ["value": .text("banner.png")], valueType: .text)
        let sound = PatchNode(kind: "playSound", inputs: ["sound": .text("tap.wav")])
        let kit = PatchNode(kind: OrigamiSoundKit.kind, inputs: ["sounds": .array([.text("tap.wav"), .text("click.wav"), .text("tap.wav")])])
        var graph = Graph(nodes: [heroView, captionView, bannerView, bannerCaptionView, heroSource, captionSource, bannerSource, sound, kit])
        graph.connect(from: PortRef(node: heroSource.id, port: "value"), to: PortRef(node: heroView.id, port: "image"))
        graph.connect(from: PortRef(node: captionSource.id, port: "value"), to: PortRef(node: captionView.id, port: "text"))
        graph.connect(from: PortRef(node: bannerSource.id, port: "value"), to: PortRef(node: bannerView.id, port: "image"))
        graph.connect(from: PortRef(node: bannerSource.id, port: "value"), to: PortRef(node: bannerCaptionView.id, port: "text"))
        var document = PaperModel.Document(screen: screen, graph: graph)
        document.components = [avatar, row]
        let store = DocumentStore(package: DocumentPackage(document: document, assets: Self.files))
        return Fixture(store: store, hero: hero, caption: caption, lens: lens, clip: clip, room: room,
                       avatarUse: avatarUse, guest: guest, badge: badge, nested: nested, avatar: avatar, row: row,
                       photo: photo, label: label, heroSource: heroSource, bannerSource: bannerSource, sound: sound, kit: kit)
    }

    private func replace(_ asset: String, _ replacement: String) -> [String: Any] {
        ["op": "replace_asset", "asset": asset, "replacement": replacement]
    }

    private func uses(_ name: String, _ document: PaperModel.Document, _ store: DocumentStore) -> Int {
        AssetUsage(of: name, in: document, registry: store.registry).references.count
    }

    /// Saves the store's package and reads it back, as closing and opening the file does.
    private func reopened(_ store: DocumentStore) throws -> DocumentPackage {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tango")
        defer { try? FileManager.default.removeItem(at: url) }
        try store.package.write(to: url)
        return try DocumentPackage(contentsOf: url)
    }

    @Test func everyPictureUseMovesAcrossScreensAndLocalComponentsThroughUndoAndReopen() throws {
        let f = fixture()
        let store = f.store
        let toolbox = AssistantToolbox(store: store)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let before = store.fullDocument
        #expect(uses("photo.png", before, store) == 8)

        undo.beginUndoGrouping()
        let result = toolbox.call("edit_document", input: ["operations": [replace("photo.png", "other.jpg")]])
        undo.endUndoGrouping()
        #expect(!result.isError, "\(result.text)")

        let jpg = Value.text("other.jpg")
        var expected = before
        expected.screen.update(f.hero.id) { $0.properties[.image] = jpg }
        expected.screen.update(f.lens.id) { $0.shader?.inputs["photo"] = jpg }
        expected.screen.update(f.room.id) { $0.scene?.objects[0].values["texture"] = jpg }
        expected.screen.update(f.avatarUse.id) { $0.component?.inputs[f.photo.id.uuidString] = jpg }
        expected.graph.update(f.heroSource.id) { $0.inputs["value"] = jpg }
        let avatar = try #require(expected.components.firstIndex { $0.id == f.avatar.id })
        expected.components[avatar].root.update(f.badge.id) { $0.properties[.image] = jpg }
        expected.components[avatar].graph.update(f.photo.id) { $0.inputs["value"] = jpg }
        let row = try #require(expected.components.firstIndex { $0.id == f.row.id })
        expected.components[row].root.update(f.nested.id) { $0.component?.inputs[f.photo.id.uuidString] = jpg }
        #expect(store.fullDocument == expected)
        // The files stay byte for byte, the old one included.
        #expect(store.assets == Self.files)
        // Words that read like the file, and an input that reaches no picture, are not uses.
        let after = store.fullDocument
        #expect(after.screen.find(f.caption.id)?.properties[.text] == .text("photo.png"))
        #expect(after.screen.find(f.avatarUse.id)?.component?.inputs[f.label.id.uuidString] == .text("photo.png"))
        #expect(after.component(f.avatar.id)?.graph.node(f.label.id)?.inputs["value"] == .text("photo.png"))
        #expect(uses("photo.png", after, store) == 0 && uses("other.jpg", after, store) == 8)

        undo.undo()
        #expect(store.fullDocument == before)
        undo.redo()
        #expect(store.fullDocument == expected)

        let package = try reopened(store)
        #expect(package.assets == Self.files)
        #expect(package.document.screen == expected.screen)
        #expect(package.document.graph == expected.graph)
        #expect(package.document.components == expected.components)
        #expect(uses("photo.png", package.document, store) == 0 && uses("other.jpg", package.document, store) == 8)
    }

    @Test func storedAndCabledEnvironmentsTravelWithTheirPictures() throws {
        var room = Layer.new(.scene, name: "Room")
        room.scene = SceneUse(values: ["environment": .text("sky.hdr")])
        let view = PatchNode.view(of: room.id)
        let sky = PatchNode(kind: "value", inputs: ["value": .text("other.jpg")], valueType: .text)
        var graph = Graph(nodes: [view, sky])
        graph.connect(from: .init(node: sky.id, port: "value"), to: .init(node: view.id, port: SceneUse.portID("environment")))
        let document = PaperModel.Document(screen: Layer(kind: .screen, children: [room]), graph: graph)
        let store = DocumentStore(package: DocumentPackage(document: document, assets: Self.files))
        store.selectedNodes = [view.id, sky.id]
        let fragment = store.fragmentOfSelectedPatches()
        #expect(fragment.assets?["other.jpg"] == Self.files["other.jpg"])
        let target = DocumentStore()
        target.addAsset(Data([99]), named: "other.jpg")
        #expect(target.insert(fragment))
        let copied = try #require(target.document.graph.nodes.first { $0.kind == "value" }?.inputs["value"]?.textValue)
        #expect(copied != "other.jpg" && target.assets[copied] == Self.files["other.jpg"])

        let toolbox = AssistantToolbox(store: store)
        try toolbox.replaceAsset("sky.hdr", with: "other.jpg")
        #expect(uses("other.jpg", store.fullDocument, store) == 2)
        try toolbox.replaceAsset("other.jpg", with: "photo.png")
        let saved = try reopened(store)
        #expect(saved.document.layer(room.id)?.scene?.environmentFile == "photo.png")
        #expect(saved.document.graph.node(sky.id)?.inputs["value"] == .text("photo.png"))
    }

    @Test func ambiguousLossyMisnamedAndWrongScopeReplacementsChangeNothing() throws {
        let f = fixture()
        let store = f.store
        let toolbox = AssistantToolbox(store: store)
        let undo = UndoManager()
        store.undoManager = undo
        let before = store.fullDocument, revision = store.documentRevision
        let refused: [[String: Any]] = [
            replace("photo.png", "clip.mov"), // A movie can't be shown as a picture.
            replace("photo.png", "tap.wav"),
            replace("photo.png", "sky.hdr"),
            replace("sky.hdr", "clip.mov"),
            replace("chair.usdz", "other.jpg"),
            replace("clip.mov", "other.jpg"),
            replace("tap.wav", "clip.mov"),
            replace("banner.png", "other.jpg"), // The same value is also a label's words.
            replace("photo.png", "nope.png"), replace("photo.png", "OTHER.JPG"),
            replace("unused.png", "other.jpg"), replace("PHOTO.PNG", "other.jpg"), replace("photo", "other.jpg"),
            replace("photo.png", "photo.png"),
            replace("photo.png", "assets/other.jpg"), replace("../photo.png", "other.jpg"), replace("photo.png", ".."),
            replace("photo.png", ""), replace("photo.png", String(repeating: "a", count: 252) + ".jpg"),
            ["op": "replace_asset", "asset": "photo.png"],
            ["op": "replace_asset", "asset": "photo.png", "replacement": 7],
            ["op": "replace_asset", "asset": "photo.png", "replacement": "other.jpg", "component": "Avatar"],
        ]
        for operation in refused {
            let result = toolbox.call("edit_document", input: ["operations": [operation]])
            #expect(result.isError, "\(operation)")
            #expect(store.fullDocument == before && store.assets == Self.files && store.documentRevision == revision)
        }
        #expect(!undo.canUndo)

        // Inside a component, a document-wide change is refused; outside, the same step applies.
        store.enterComponent(f.avatar.id)
        let inside = toolbox.call("edit_document", input: ["operations": [replace("photo.png", "other.jpg")]])
        #expect(inside.isError)
        #expect(inside.text.contains("exit_component"))
        #expect(store.fullDocument == before && store.documentRevision == revision)
        store.exitComponent()
        let outside = toolbox.call("edit_document", input: ["operations": [replace("photo.png", "other.jpg")]])
        #expect(!outside.isError, "\(outside.text)")
        #expect(uses("photo.png", store.fullDocument, store) == 0)
    }

    @Test func aLibraryComponentKeepsItsDefinitionWhileTheDocumentsOwnUsesMove() throws {
        let f = fixture(library: "iOS")
        let store = f.store
        let toolbox = AssistantToolbox(store: store)
        let before = store.fullDocument, revision = store.documentRevision
        // photo.png is also inside the library's Avatar: refused whole, screens included.
        let refused = toolbox.call("edit_document", input: ["operations": [replace("photo.png", "other.jpg")]])
        #expect(refused.isError)
        #expect(refused.text.contains("Avatar"))
        #expect(store.fullDocument == before && store.documentRevision == revision)

        // guest.png is only an instance's input: the instance is the document's to change.
        let moved = toolbox.call("edit_document", input: ["operations": [replace("guest.png", "other.jpg")]])
        #expect(!moved.isError, "\(moved.text)")
        var expected = before
        expected.screen.update(f.guest.id) { $0.component?.inputs[f.photo.id.uuidString] = .text("other.jpg") }
        #expect(store.fullDocument == expected)
        #expect(store.fullDocument.component(f.avatar.id) == before.component(f.avatar.id))
        #expect(store.assets == Self.files)
    }

    @Test func aTransactionMovesSoundsModelsAndMoviesAllOrNothing() throws {
        let f = fixture()
        let store = f.store
        let toolbox = AssistantToolbox(store: store)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let before = store.fullDocument, revision = store.documentRevision

        // A good step followed by a refused one commits neither.
        #expect(throws: AssistantToolbox.Problem.self) {
            try toolbox.editTransaction(["documentRevision": revision, "scopeGuard": toolbox.scopeGuard, "operations": [
                replace("tap.wav", "ding.m4a"), replace("photo.png", "clip.mov"),
            ]])
        }
        #expect(store.fullDocument == before && store.assets == Self.files && store.documentRevision == revision)
        #expect(!undo.canUndo)

        undo.beginUndoGrouping()
        let answer = try toolbox.editTransaction(["documentRevision": revision, "scopeGuard": toolbox.scopeGuard, "operations": [
            replace("tap.wav", "ding.m4a"), replace("chair.usdz", "stool.obj"), replace("clip.mov", "alt.mp4"),
        ]])
        undo.endUndoGrouping()
        #expect(answer["documentRevision"] as? Int == revision + 1)
        var expected = before
        expected.graph.update(f.sound.id) { $0.inputs["sound"] = .text("ding.m4a") }
        expected.graph.update(f.kit.id) { $0.inputs["sounds"] = .array([.text("ding.m4a"), .text("click.wav"), .text("ding.m4a")]) }
        // The chair's file, wherever the object keeps it.
        expected.screen.update(f.room.id) { layer in
            guard var chair = layer.scene?.objects[1] else { return }
            if chair.model == "chair.usdz" { chair.model = "stool.obj" }
            if chair.values["model"] == .text("chair.usdz") { chair.values["model"] = .text("stool.obj") }
            layer.scene?.objects[1] = chair
        }
        #expect(before.screen.find(f.room.id)?.scene?.objects[1] != expected.screen.find(f.room.id)?.scene?.objects[1])
        expected.screen.update(f.clip.id) { $0.properties[.video] = .text("alt.mp4") }
        #expect(store.fullDocument == expected)
        #expect(store.assets == Self.files)

        undo.undo()
        #expect(store.fullDocument == before)
        undo.redo()
        #expect(store.fullDocument == expected)

        let package = try reopened(store)
        #expect(package.assets == Self.files)
        #expect(package.document.graph == expected.graph)
        #expect(package.document.screen == expected.screen)
        for old in ["tap.wav", "chair.usdz", "clip.mov"] { #expect(uses(old, package.document, store) == 0) }
        #expect(uses("ding.m4a", package.document, store) == 3)
    }
}
