import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct EffectImageAssetTests {
    private func effect(_ filter: String, id: String, binding: String? = nil) -> LayerEffect {
        var mask: [String: Value] = ["type": .number(7), "id": .text(id)]
        if let binding { mask["asset"] = .text(binding) }
        return LayerEffect(filter: filter, input: "", amount: 8, parameters: [
            (filter == "DiamondLuminanceMap" || filter == "DiamondLUT" ? "inputColorMap" : "inputMaskImage"): .object(mask), "annotation": .text("map.png"),
        ], enabled: false)
    }

    private func references(_ name: String, in store: DocumentStore) throws -> [[String: Any]] {
        let result = try AgentServer.assetUsage(store: store, input: ["asset": name])
        return try #require(result["references"] as? [[String: Any]])
    }

    @Test func storedMasksKeepTheirResourceIDsAndStackPositions() throws {
        let unresolved = effect("DiamondVariableBlur", id: "42")
        let unrelated = effect("DiamondMultiplyColor", id: "map.png")
        func chain(_ file: String) -> Value {
            LayerEffect.stored([unresolved, effect("DiamondVariableBlur", id: "77", binding: file),
                                unrelated, effect("DiamondDisplacementMap", id: file),
                                effect("DiamondLuminanceMap", id: "99", binding: file),
                                effect("DiamondChromaticAberrationMap", id: "88", binding: file),
                                effect("DiamondLUT", id: "101", binding: file)])
        }
        var card = Layer.new(.image, name: "Card")
        card.set(.effects, chain("map.png"))
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen), assets: [
            "map.png": Data([1]), "42": Data([2]), "next.jpg": Data([3]), "tone.wav": Data([4]),
        ]))
        store.selectedLayers = [card.id]
        let fragment = store.fragmentOfSelectedLayers()
        #expect(fragment.assets == ["map.png": Data([1])])
        let target = DocumentStore()
        target.addAsset(Data([9]), named: "map.png")
        #expect(target.insert(fragment))
        let local = try #require(target.assets.first { $0.value == Data([1]) }?.key)
        #expect(local != "map.png")
        #expect(target.document.screen.flattened.first { $0.name == "Card" }?.value(.effects) == chain(local))

        let rows = try references("map.png", in: store)
        #expect(rows.compactMap { $0["index"] as? Int } == [1, 3, 4, 5, 6])
        #expect(rows.compactMap { $0["parameter"] as? String } == ["inputMaskImage", "inputMaskImage", "inputColorMap", "inputMaskImage", "inputColorMap"])
        #expect(rows.allSatisfy { $0["property"] as? String == "effects" && $0["view"] as? String == card.id.uuidString })
        #expect(try references("42", in: store).isEmpty)
        let toolbox = AssistantToolbox(store: store)
        #expect(throws: AssistantToolbox.Problem.self) { try toolbox.replaceAsset("map.png", with: "tone.wav") }
        #expect(store.document.layer(card.id)?.value(.effects) == chain("map.png"))
        try toolbox.replaceAsset("map.png", with: "next.jpg")
        let saved = try DocumentPackage(archive: store.package.archived())
        #expect(saved.document.layer(card.id)?.value(.effects) == chain("next.jpg"))
    }

    @Test func fallbackAndMaskCablesTravelWithTheirValuesNotURLOrMetadata() throws {
        let card = Layer.new(.image, name: "Poster")
        let info = PatchNode(kind: "origamiImageInfo", inputs: [
            "image": .text("fallback.png"), "url": .text("fallback.png"),
            "pictures": .object(["caption": .text("fallback.png")]),
        ], layerID: card.id)
        let blur = PatchNode(kind: "origamiVariableBlurEffect", inputs: ["maskImage": .text("blur.png")])
        let map = PatchNode(kind: "origamiDisplacementMapEffect", inputs: ["maskImage": .text("map.png")])
        let grade = PatchNode(kind: "origamiLuminanceMapEffect", inputs: ["colorMap": .text("grade.png")])
        let lut = PatchNode(kind: "origamiLUTEffect", inputs: ["colorMap": .text("lut.png")])
        let source = PatchNode(kind: "value", inputs: ["value": .text("wired.png")], valueType: .text)
        let words = PatchNode(kind: "value", inputs: ["value": .text("words.png")], valueType: .text)
        let view = PatchNode.view(of: card.id)
        let split = PatchNode(kind: "origamiChromaticAberrationMapEffect", inputs: ["maskImage": .text("split.png")])
        var graph = Graph(nodes: [view, info, blur, map, grade, split, lut, source, words])
        graph.connect(from: .init(node: source.id, port: "value"), to: .init(node: lut.id, port: "colorMap"))
        graph.connect(from: .init(node: source.id, port: "value"), to: .init(node: split.id, port: "maskImage"))
        graph.connect(from: .init(node: source.id, port: "value"), to: .init(node: grade.id, port: "colorMap"))
        graph.connect(from: .init(node: source.id, port: "value"), to: .init(node: map.id, port: "maskImage"))
        graph.connect(from: .init(node: source.id, port: "value"), to: .init(node: info.id, port: "image"))
        graph.connect(from: .init(node: words.id, port: "value"), to: .init(node: info.id, port: "url"))
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        let pictures = ["fallback.png": Data([1]), "blur.png": Data([2]), "map.png": Data([3]),
                        "wired.png": Data([4]), "grade.png": Data([7]), "split.png": Data([8]), "lut.png": Data([10])]
        var files = pictures
        files["words.png"] = Data([5])
        files["sound.wav"] = Data([6])
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen, graph: graph), assets: files))
        store.selectedNodes = Set(graph.nodes.map(\.id))
        let fragment = store.fragmentOfSelectedPatches()
        #expect(fragment.assets == pictures)
        let target = DocumentStore()
        for file in pictures.keys { target.addAsset(Data([9]), named: file) }
        #expect(target.insert(fragment))
        let reopened = try DocumentPackage(archive: target.package.archived())
        for (node, key, file) in [(info, "image", "fallback.png"), (blur, "maskImage", "blur.png"),
                                  (map, "maskImage", "map.png"), (grade, "colorMap", "grade.png"),
                                  (split, "maskImage", "split.png"), (lut, "colorMap", "lut.png")] {
            let port = try #require(store.registry.ports(for: node).input(key))
            let options = store.options(for: port, of: node)
            #expect(options.contains(file))
            #expect(!options.contains("sound.wav"))
            let pasted = try #require(reopened.document.graph.nodes.first { $0.kind == node.kind })
            let local = try #require(pasted.inputs[key]?.textValue)
            #expect(local != file)
            #expect(reopened.assets[local] == pictures[file])
        }
        let wired = try #require(reopened.assets.first { $0.value == Data([4]) }?.key)
        #expect(reopened.document.graph.nodes.contains { $0.kind == "value" && $0.inputs["value"] == .text(wired) })
        #expect(try references("words.png", in: store).isEmpty)
        #expect(try references("wired.png", in: store).count == 1)
        let toolbox = AssistantToolbox(store: store)
        for file in ["fallback.png", "blur.png", "wired.png", "grade.png", "split.png", "lut.png"] { try toolbox.replaceAsset(file, with: "map.png") }
        let edited = try DocumentPackage(archive: store.package.archived()).document.graph
        #expect(edited.node(info.id)?.inputs["image"] == .text("map.png"))
        #expect(edited.node(info.id)?.inputs["url"] == info.inputs["url"])
        #expect(edited.node(info.id)?.inputs["pictures"] == info.inputs["pictures"])
        #expect(edited.node(blur.id)?.inputs["maskImage"] == .text("map.png"))
        #expect(edited.node(split.id)?.inputs["maskImage"] == .text("map.png"))
        #expect(edited.node(grade.id)?.inputs["colorMap"] == .text("map.png"))
        #expect(edited.node(lut.id)?.inputs["colorMap"] == .text("map.png"))
        #expect(edited.node(source.id)?.inputs["value"] == .text("map.png"))
    }

    @Test func publishedMaskDefaultsAndInstanceOverridesFollowLibraryCollisions() throws {
        let input = PatchNode(kind: PatchKind.componentInput, name: "Mask", inputs: ["value": .text("default.png")], valueType: .text)
        let blur = PatchNode(kind: "origamiVariableBlurEffect")
        var graph = Graph(nodes: [input, blur])
        graph.connect(from: .init(node: input.id, port: "value"), to: .init(node: blur.id, port: "maskImage"))
        let lens = ComponentDefinition(name: "Lens", root: Layer.new(.view), graph: graph)
        let instance = lens.instance(inputs: [input.id.uuidString: .text("chosen.png")])
        let panel = ComponentDefinition(name: "Panel", root: Layer(name: "Panel", kind: .view, children: [instance]))
        var document = PaperModel.Document(screen: Layer.new(.screen))
        document.components = [lens, panel]
        document.designSystem = DesignSystem(name: "Masks")
        let library = try LibrarySnapshot(DocumentPackage(document: document, assets: ["default.png": Data([1]), "chosen.png": Data([2])]))
        var assets = ["default.png": Data([8]), "chosen.png": Data([9])]
        let localLens = library.adopting(lens, assets: &assets)
        let localPanel = library.adopting(panel, assets: &assets)
        let base = try #require(localLens.graph.node(input.id)?.inputs["value"]?.textValue)
        let chosen = try #require(localPanel.root.find(instance.id)?.component?.inputs[input.id.uuidString]?.textValue)
        #expect(assets[base] == Data([1]))
        #expect(assets[chosen] == Data([2]))
        #expect(assets["default.png"] == Data([8]))
        #expect(assets["chosen.png"] == Data([9]))
    }
}
