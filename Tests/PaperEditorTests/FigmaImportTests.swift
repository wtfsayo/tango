import Foundation
import Testing
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct FigmaImportTests {
    @Test func restFileImportsEditableNestedViews() throws {
        let data = Data(#"""
        {"name":"Design","document":{"type":"DOCUMENT","children":[{"type":"CANVAS","children":[
          {"type":"FRAME","name":"Card","absoluteBoundingBox":{"x":100,"y":200,"width":240,"height":100},"layoutMode":"HORIZONTAL","itemSpacing":8,"paddingLeft":12,"children":[
            {"type":"TEXT","name":"Title","absoluteBoundingBox":{"x":112,"y":210,"width":80,"height":20},"characters":"Hello","style":{"fontFamily":"Inter","fontSize":16,"fontWeight":600},"fills":[{"type":"SOLID","color":{"r":1,"g":0,"b":0,"a":1}}]},
            {"type":"RECTANGLE","name":"Box","absoluteBoundingBox":{"x":200,"y":210,"width":20,"height":20},"fills":[{"type":"SOLID","color":{"r":0,"g":0,"b":1}}]}
          ]}]}]}}
        """#.utf8)
        let result = try FigmaImport.load(data)
        let store = DocumentStore(package: result.package)
        let card = try #require(store.document.screen.children.first)
        let title = try #require(card.children.first)
        #expect(card.value(.position).pointValue == .zero)
        #expect(card.value(.layout).textValue == "Stack")
        #expect(card.value(.spacing).numberValue == 8)
        #expect(title.value(.position).pointValue == Point2(x: 12, y: 10))
        #expect(title.value(.text).textValue == "Hello")
        #expect(title.value(.textColor).colorValue.red == 1)
        #expect(store.document.graph.viewNode(layer: title.id) != nil)
        store.setProperty(.text, of: title.id, to: .text("Edited"))
        #expect(store.document.layer(title.id)?.value(.text).textValue == "Edited")
    }

    @Test func pluginImagesAndVectorPreviewRemainInPackage() throws {
        let data = Data(#"""
        {"selection":[{"type":"VECTOR","name":"Icon","x":-20,"y":10,"width":24,"height":24,"rasterImageRef":"v","vectorPaths":[{"data":"M0 0 L24 24","windingRule":"NONZERO"}]}],"images":{"v":"aGVsbG8="}}
        """#.utf8)
        let result = try FigmaImport.load(data)
        let store = DocumentStore(package: result.package)
        let icon = try #require(store.document.screen.children.first)
        #expect(icon.kind == .image)
        #expect(store.assets[icon.value(.image).textValue] == Data("hello".utf8))
        #expect(icon.source?.contains("M0 0 L24 24") == true)
        #expect(result.warnings.contains { $0.contains("not editable") })
    }

    @Test func nodeResponseReportsMissingImageAndUnsupportedFidelity() throws {
        let data = Data(#"""
        {"nodes":{"1:1":{"document":{"type":"RECTANGLE","name":"Photo","x":0,"y":0,"width":30,"height":20,"fills":[{"type":"IMAGE","imageRef":"missing"}],"isMask":true}}}}
        """#.utf8)
        let result = try FigmaImport.load(data)
        let store = DocumentStore(package: result.package)
        #expect(store.document.screen.children.first?.name == "Photo")
        #expect(result.warnings.contains { $0.contains("image data is missing") })
        #expect(result.warnings.contains { $0.contains("masks") })
    }

    @Test func rejectsUnrelatedAndExcessivelyNestedInput() throws {
        #expect(throws: FigmaImport.ImportError.self) { try FigmaImport.load(Data("{}".utf8)) }
        var node = "{\"type\":\"RECTANGLE\"}"
        for _ in 0..<130 { node = "{\"type\":\"GROUP\",\"children\":[\(node)]}" }
        #expect(throws: FigmaImport.ImportError.self) { try FigmaImport.load(Data(node.utf8)) }
    }
}
