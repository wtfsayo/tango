import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// The outside agent's `asset_usage`: where a document, as stored, names one of its files,
/// on its screens and inside its components, and never where text only reads like a file.
@Suite struct AssetUsageTests {
    /// What the fixture is made of, to say which ids each reference should carry.
    struct Fixture {
        var store: DocumentStore
        var home: Layer, gallery: Layer, hero: Layer, caption: Layer, room: Layer, avatarUse: Layer, badge: Layer
        var avatar: ComponentDefinition, row: ComponentDefinition
        var photo: PatchNode, label: PatchNode, heroSource: PatchNode, captionSource: PatchNode
        var sound: PatchNode, kit: PatchNode
    }

    private func fixture() -> Fixture {
        // Avatar: a published Photo input that reaches its picture, a Label input that
        // reaches nothing, and a badge that shows the file itself.
        let picture = Layer.new(.image, name: "Picture")
        var badge = Layer.new(.image, name: "Badge")
        badge.set(.image, .text("photo.png"))
        let pictureView = PatchNode.view(of: picture.id)
        let photo = PatchNode(kind: PatchKind.componentInput, name: "Photo", inputs: ["value": .text("photo.png")], valueType: .text)
        let label = PatchNode(kind: PatchKind.componentInput, name: "Label", inputs: ["value": .text("photo.png")], valueType: .text)
        var avatarGraph = Graph(nodes: [pictureView, PatchNode.view(of: badge.id), photo, label])
        avatarGraph.connect(from: PortRef(node: photo.id, port: "value"), to: PortRef(node: pictureView.id, port: "image"))
        let avatar = ComponentDefinition(name: "Avatar", root: Layer(name: "Avatar", kind: .view, children: [picture, badge]), graph: avatarGraph)
        let overrides: [String: Value] = [photo.id.uuidString: .text("photo.png"), label.id.uuidString: .text("photo.png")]
        // Row: an Avatar inside another component.
        let row = ComponentDefinition(name: "Row", root: Layer(name: "Row", kind: .view, children: [avatar.instance(inputs: overrides)]))

        var hero = Layer.new(.image, name: "Hero")
        hero.set(.image, .text("photo.png"))
        var caption = Layer.new(.text, name: "Caption")
        caption.set(.text, .text("photo.png"))
        var backup = Layer.new(.image, name: "Backup")
        backup.set(.image, .text("photo.png.bak"))
        var ghost = Layer.new(.image, name: "Ghost")
        ghost.set(.image, .text("ghost.png"))
        var home = Layer.new(.view, name: "Home")
        home.page = true
        home.children = [hero, caption, backup, ghost]

        var room = Layer.new(.scene, name: "Room")
        room.scene = SceneUse(objects: [SceneObject(id: "crate", name: "Crate", shape: .box, values: ["texture": .text("photo.png")])])
        let avatarUse = avatar.instance(name: "Profile", inputs: overrides)
        var gallery = Layer.new(.view, name: "Gallery")
        gallery.page = true
        gallery.children = [room, avatarUse]

        var screen = Layer.new(.screen)
        screen.children = [home, gallery]
        let heroView = PatchNode.view(of: hero.id)
        let captionView = PatchNode.view(of: caption.id)
        let heroSource = PatchNode(kind: "value", name: "Hero source", inputs: ["value": .text("photo.png")], valueType: .text)
        let captionSource = PatchNode(kind: "value", name: "Caption source", inputs: ["value": .text("photo.png")], valueType: .text)
        let sound = PatchNode(kind: "playSound", inputs: ["sound": .text("tap.wav")])
        let kit = PatchNode(kind: OrigamiSoundKit.kind, inputs: ["sounds": .array([.text("tap.wav"), .text("photo.png"), .text("tap.wav")])])
        var graph = Graph(nodes: [heroView, captionView, heroSource, captionSource, sound, kit])
        graph.connect(from: PortRef(node: heroSource.id, port: "value"), to: PortRef(node: heroView.id, port: "image"))
        graph.connect(from: PortRef(node: captionSource.id, port: "value"), to: PortRef(node: captionView.id, port: "text"))
        var document = PaperModel.Document(screen: screen, graph: graph)
        document.components = [avatar, row]
        let assets = ["photo.png": Data([1]), "photo.png.bak": Data([2]), "unused.png": Data([3]), "tap.wav": Data([4])]
        let store = DocumentStore(package: DocumentPackage(document: document, assets: assets))
        return Fixture(store: store, home: home, gallery: gallery, hero: hero, caption: caption, room: room,
                       avatarUse: avatarUse, badge: badge, avatar: avatar, row: row, photo: photo, label: label,
                       heroSource: heroSource, captionSource: captionSource, sound: sound, kit: kit)
    }

    private func server(_ stores: (String, DocumentStore)...) -> AgentServer {
        let documents = OpenDocuments()
        for (name, store) in stores { documents.open(store, name: name) }
        return AgentServer(documents: documents)
    }

    private func call(_ server: AgentServer, _ arguments: [String: Any]) throws -> (text: String, isError: Bool) {
        let message: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "asset_usage", "arguments": arguments]]
        let answer = try #require(server.handle(try JSONSerialization.data(withJSONObject: message)))
        let reply = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let text = (result["content"] as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
        return (text, result["isError"] as? Bool ?? false)
    }

    private func usage(_ server: AgentServer, _ arguments: [String: Any]) throws -> [String: Any] {
        let result = try call(server, arguments)
        #expect(!result.isError, "\(result.text)")
        return try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
    }

    private func references(_ fields: [String: Any]) -> [[String: Any]] { fields["references"] as? [[String: Any]] ?? [] }

    /// A reference as the fields that say where it is.
    private func place(_ row: [String: Any]) -> String {
        ["scope", "component", "screen", "where", "view", "patch", "property", "object", "port", "portName", "index"]
            .map { key in row[key].map { "\(key)=\($0)" } ?? "" }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    @Test func aFileIsFoundOnEveryScreenAndInsideEveryComponentButNotInLabels() throws {
        let f = fixture()
        let server = server(("Doc", f.store))
        let uuid: (UUID) -> String = { $0.uuidString }
        let fields = try usage(server, ["asset": "photo.png", "limit": 200])
        #expect(fields["asset"] as? String == "photo.png" && fields["exists"] as? Bool == true)
        #expect(fields["documentRevision"] as? Int == f.store.documentRevision)
        #expect(fields["next"] == nil)
        let found = Set(references(fields).map(place))
        let expected: Set<String> = [
            "scope=document screen=\(uuid(f.home.id)) where=view view=\(uuid(f.hero.id)) property=image",
            "scope=document screen=\(uuid(f.gallery.id)) where=view view=\(uuid(f.room.id)) property=texture object=crate",
            "scope=document screen=\(uuid(f.gallery.id)) where=instanceInput view=\(uuid(f.avatarUse.id)) port=\(f.photo.id.uuidString) portName=Photo",
            "scope=document where=patchInput patch=\(uuid(f.heroSource.id)) port=value" + portName(f, f.heroSource, "value"),
            // A sound kit's items are files whatever they are called.
            "scope=document where=patchInput patch=\(uuid(f.kit.id)) port=sounds" + portName(f, f.kit, "sounds") + " index=1",
            "scope=component component=\(uuid(f.avatar.id)) where=view view=\(uuid(f.badge.id)) property=image",
            "scope=component component=\(uuid(f.avatar.id)) where=patchInput patch=\(uuid(f.photo.id)) port=value" + portName(f, f.photo, "value"),
            "scope=component component=\(uuid(f.row.id)) where=instanceInput view=\(uuid(f.row.root.children[0].id)) port=\(f.photo.id.uuidString) portName=Photo",
        ]
        #expect(found == expected)
        #expect(fields["total"] as? Int == expected.count)
        let rows = references(fields)
        #expect(rows.contains { $0["screenName"] as? String == "Gallery" && $0["objectName"] as? String == "Crate" && $0["viewName"] as? String == "Room" })
        #expect(rows.contains { $0["componentName"] as? String == "Avatar" && $0["patchKind"] as? String == PatchKind.componentInput && $0["patchName"] as? String == "Photo" })
        #expect(rows.contains { $0["instanceOf"] as? String == uuid(f.avatar.id) && $0["scope"] as? String == "component" })
        // Words that read like the file, and the other Avatar input, are not references.
        let text = try call(server, ["asset": "photo.png", "limit": 200]).text
        for id in [f.caption.id, f.captionSource.id, f.label.id] { #expect(!text.contains(uuid(id))) }
    }

    @Test func similarNamesMissingAndUnusedFilesAreToldApart() throws {
        let f = fixture()
        let server = server(("Doc", f.store))
        let backup = try usage(server, ["asset": "photo.png.bak"])
        #expect(backup["exists"] as? Bool == true && backup["total"] as? Int == 1)
        #expect(references(backup).first?["viewName"] as? String == "Backup")

        let ghost = try usage(server, ["asset": "ghost.png"])
        #expect(ghost["exists"] as? Bool == false && ghost["total"] as? Int == 1)
        #expect(references(ghost).first?["viewName"] as? String == "Ghost")

        let unused = try usage(server, ["asset": "unused.png"])
        #expect(unused["exists"] as? Bool == true && unused["total"] as? Int == 0 && references(unused).isEmpty)

        let shouted = try usage(server, ["asset": "PHOTO.PNG"])
        #expect(shouted["exists"] as? Bool == false && shouted["total"] as? Int == 0)

        let partial = try usage(server, ["asset": "photo"])
        #expect(partial["exists"] as? Bool == false && partial["total"] as? Int == 0)

        let sounds = try usage(server, ["asset": "tap.wav"])
        #expect(Set(references(sounds).map(place)) == [
            "scope=document where=patchInput patch=\(f.sound.id.uuidString) port=sound" + portName(f, f.sound, "sound"),
            "scope=document where=patchInput patch=\(f.kit.id.uuidString) port=sounds" + portName(f, f.kit, "sounds") + " index=0",
            "scope=document where=patchInput patch=\(f.kit.id.uuidString) port=sounds" + portName(f, f.kit, "sounds") + " index=2",
        ])
    }

    private func portName(_ f: Fixture, _ node: PatchNode, _ port: String) -> String {
        f.store.registry.ports(for: node).inputs.first { $0.id == port }.map { " portName=\($0.name)" } ?? ""
    }

    @Test func pagesFollowOneOrderAndEndWithoutNext() throws {
        let f = fixture()
        let server = server(("Doc", f.store))
        let all = references(try usage(server, ["asset": "photo.png", "limit": 200])).map(place)
        var paged: [String] = []
        var offset: Int? = 0
        var calls = 0
        while let start = offset {
            let page = try usage(server, ["asset": "photo.png", "limit": 3, "offset": start])
            #expect(page["total"] as? Int == all.count)
            let rows = references(page)
            #expect(rows.count <= 3)
            paged += rows.map(place)
            offset = page["next"] as? Int
            calls += 1
        }
        #expect(paged == all && calls == 3)
        #expect(references(try usage(server, ["asset": "photo.png", "limit": 200])).map(place) == all)
        let past = try usage(server, ["asset": "photo.png", "offset": 100])
        #expect(references(past).isEmpty && past["next"] == nil && past["total"] as? Int == all.count)
        #expect(references(try usage(server, ["asset": "photo.png"])).count == all.count, "the default limit covers a small document")
    }

    @Test func eachCallReadsOnlyItsOwnDocumentAndChangesNothing() throws {
        let f = fixture()
        var other = Layer.new(.image, name: "Elsewhere")
        other.set(.image, .text("photo.png"))
        var screen = Layer.new(.screen)
        screen.children = [other]
        let otherStore = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen), assets: ["ghost.png": Data([9])]))
        let server = server(("Doc", f.store), ("Other", otherStore))
        let before = (f.store.fullDocument, f.store.documentRevision, f.store.assets)

        let mine = try usage(server, ["document": "Doc", "asset": "photo.png", "limit": 200])
        let theirs = try usage(server, ["document": "Other", "asset": "photo.png"])
        #expect(mine["total"] as? Int == 8)
        #expect(theirs["total"] as? Int == 1 && theirs["exists"] as? Bool == false)
        #expect(references(theirs).first?["view"] as? String == other.id.uuidString)
        #expect(!references(mine).contains { $0["view"] as? String == other.id.uuidString })
        // The same name is a file of the other document only.
        #expect(try usage(server, ["document": "Other", "asset": "ghost.png"])["exists"] as? Bool == true)
        #expect(try usage(server, ["document": "Doc", "asset": "ghost.png"])["exists"] as? Bool == false)
        // A query about one file says nothing of another.
        #expect(!(try call(server, ["document": "Doc", "asset": "tap.wav"]).text.contains("photo.png")))

        #expect(f.store.fullDocument == before.0 && f.store.documentRevision == before.1 && f.store.assets == before.2)
        #expect(f.store.runtime == nil, "static: no Viewer is needed or started")
    }

    @Test func badArgumentsAreRefusedAndNothingButTheNamesIsReturned() throws {
        let f = fixture()
        let server = server(("Doc", f.store))
        let refused: [[String: Any]] = [
            [:], ["asset": ""], ["asset": 7], ["asset": "../photo.png"], ["asset": "assets/photo.png"],
            ["asset": "/tmp/photo.png"], ["asset": ".."], ["asset": String(repeating: "é", count: 128)],
            ["asset": "photo.png", "limit": 0], ["asset": "photo.png", "limit": 201], ["asset": "photo.png", "limit": 2.5],
            ["asset": "photo.png", "limit": true], ["asset": "photo.png", "offset": -1], ["asset": "photo.png", "offset": "x"],
            ["asset": "photo.png", "limit": "2"], ["asset": "photo.png", "offset": false],
            ["asset": "photo.png", "offset": 1_000_001], ["asset": "photo.png", "path": "/tmp"],
        ]
        for arguments in refused {
            #expect(try call(server, arguments).isError, "\(arguments)")
        }
        #expect(!(try call(server, ["asset": String(repeating: "a", count: 255)]).isError))
        let fields = try usage(server, ["asset": "photo.png"])
        #expect(Set(fields.keys) == ["asset", "exists", "documentRevision", "total", "references"])
        let allowed: Set<String> = [
            "scope", "component", "componentName", "screen", "screenName", "where", "view", "viewName", "property",
            "shaderInput", "object", "objectName", "instanceOf", "port", "portName", "patch", "patchKind", "patchName", "index",
        ]
        for row in references(fields) { #expect(Set(row.keys).isSubset(of: allowed), "\(row)") }
    }

    @Test func theToolIsListedReadOnlyWithItsLimits() throws {
        let server = server(("Doc", fixture().store))
        let message: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [:] as [String: Any]]
        let answer = try #require(server.handle(try JSONSerialization.data(withJSONObject: message)))
        let reply = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
        let tools = try #require((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let tool = try #require(tools.first { $0["name"] as? String == "asset_usage" })
        #expect((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true)
        let schema = try #require(tool["inputSchema"] as? [String: Any])
        #expect(schema["required"] as? [String] == ["asset"])
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["asset", "offset", "limit", "document", "variation"])
        #expect((properties["limit"] as? [String: Any])?["maximum"] as? Int == AgentServer.assetUsageLimit)
        #expect((properties["asset"] as? [String: Any])?["maxLength"] as? Int == AgentServer.assetNameLimit)
    }
}
