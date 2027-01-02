import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Exercise the serialized instance interface, before layer aliases and navigation split
/// the ports between the outer view, its content, and the presentation graph.
@MainActor
@Suite struct OrigamiScreenTagTests {
    @Test(arguments: ["desktop.Screen", "ios.Screen", "material.Screen"], [false, true])
    func renamedScreenReopensWithItsOwnPresentationAndLayout(_ prototype: String, nested: Bool) throws {
        try exercise(prototype, nested: nested, legacy: false)
    }

    @Test func untaggedScreenStillUsesPublishedNames() throws {
        try exercise("ios.Screen", nested: false, legacy: true)
    }

    private func exercise(_ prototype: String, nested: Bool, legacy: Bool) throws {
        var outputs: [UInt64: PortRef]?
        let imported = try OrigamiImport.load(file(prototype, nested: nested, legacy: legacy), sourceProfile: .sRGB, preview: nil) {
            outputs = $0.routedOutputs[2]
        }
        let showing = try #require(outputs?[800])
        let progress = try #require(outputs?[801])
        var document = try PaperModel.Document.decode(from: imported.package.document.encoded())
        let card = try #require(document.screen.flattened.first { $0.name == "Card" })
        let content = try #require(card.children.first { $0.screenContent == true })
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(showing) == .bool(true))
        #expect(runtime.navigation.current == (nested ? document.screen.pages.first?.id : card.id))
        let visible = try #require(runtime.resolved.find(content.id))
        #expect(visible.value(.layout) == .text("Wrap"))
        #expect(visible.value(.axis) == .text("Horizontal"))
        #expect(visible.value(.paddingLeft) == .number(12))
        #expect(visible.value(.fill) == .color(.black))
        #expect(visible.value(.sublayerStacking) == .number(1))
        #expect(visible.value(.capBaseline) == .bool(true))
        if prototype == "material.Screen" { #expect(visible.value(.scale) == .number(0.75)) }
        if prototype == "ios.Screen" {
            if nested {
                #expect(card.value(.position).pointValue.x == 17)
            } else {
                #expect(card.value(.pageOffsetX) == .number(17))
                let show = try #require(document.graph.nodes.first { $0.kind == PatchKind.navigate && $0.layerID == card.id })
                #expect(runtime.inputValue(.init(node: show.id, port: "edgeSwipe")) == .bool(false))
            }
        }

        // Rising edges on the two imported Value patches must act in the tagged direction.
        // Transition 2 is instant in both mobile libraries. Desktop is always instant.
        for (driver, expected) in [("Close card", false), ("Open card", true)] {
            let id = try #require(document.graph.nodes.first { $0.name == driver }).id
            document.graph.update(id) { $0.inputs["value"] = .number(1) }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(showing) == .bool(expected))
            #expect(runtime.outputValue(progress)?.numberValue == (expected ? 1 : 0))
            #expect(runtime.navigation.move == nil)
            if nested {
                #expect(runtime.navigation.stack.count == 1)
            } else {
                #expect(runtime.navigation.presented(of: card.id) == expected)
            }
        }
    }

    private struct Port {
        let tag: UInt64
        let published: String
        let label: String?
        let type: UInt64
        let value: Double?

        init(_ tag: UInt64, _ published: String, _ label: String?, type: UInt64 = 0, value: Double? = nil) {
            self.tag = tag
            self.published = published
            self.label = label
            self.type = type
            self.value = value
        }
    }

    private func file(_ prototype: String, nested: Bool, legacy: Bool) -> Data {
        var b = OrigamiFixture.Builder()
        let file = b.file()
        let root = b.table(11, [3, 9, 10])
        b.link(b.slot(file, 4), root)
        let hierarchy = b.table(2, [1])
        b.link(b.slot(root, 3), hierarchy)
        let children = b.vector(nested ? 1 : 2)
        b.link(b.slot(hierarchy, 1), children)
        let home = b.table(2, nested ? [0, 1] : [0])
        b.link(children + 4, home)
        b.number(b.slot(home, 0), 1, 8)
        let parent: Int
        if nested {
            let inner = b.vector(1)
            b.link(b.slot(home, 1), inner)
            parent = inner + 4
        } else {
            parent = children + 8
        }
        let card = b.table(1, [0])
        b.link(parent, card)
        b.number(b.slot(card, 0), 2, 8)

        let start: UInt64 = prototype == "desktop.Screen" ? 103 : prototype == "ios.Screen" ? 105 : 104
        var inputs: [Port] = [
            Port(101, "Present", "Dismiss", type: 5), Port(102, "Dismiss", nil, type: 5),
            Port(start, "Start State", "Transition", type: 6),
        ]
        var drivers: [(String, Double)] = [("Open card", 0), ("Close card", 0), ("Initially open", 1)]
        if prototype != "desktop.Screen" {
            inputs.append(Port(103, "Transition", "Start State", type: 6))
            drivers.append(("Style", 2))
        }
        inputs += [
            Port(1, "Enable", "Visible group", type: 5, value: 1),
            Port(408, "Layout", "Enable", type: 5, value: 1), Port(401, "Direction", nil, type: 6, value: 2),
            Port(406, "Padding", "Background", type: 3, value: 12), Port(6, "Background", "Padding", type: 3, value: 0),
            Port(41, "Stack", "Direction", type: 6, value: 1), Port(417, "Cap & Baseline", nil, type: 5, value: 1),
        ]
        if prototype == "ios.Screen" {
            inputs += [Port(104, "Edge Swipe", "Swipe back", type: 5, value: 0), Port(106, "X Offset", nil, value: 17)]
        } else if prototype == "material.Screen" {
            inputs.append(Port(105, "Scale", "Start State", value: 0.75))
        }

        let patches = b.vector(2 + drivers.count)
        let cables = b.vector(drivers.count)
        b.link(b.slot(root, 9), patches)
        b.link(b.slot(root, 10), cables)
        func patch(_ id: UInt64, _ builtin: UInt64, _ kind: String, _ name: String) -> Int {
            let patch = b.table(7, [0, 1, 2, 4, 5, 6])
            b.link(patches + Int(id) * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            b.link(b.slot(patch, 2), b.string(kind))
            b.link(b.slot(patch, 4), b.string(name))
            return patch
        }
        func ports(_ patch: Int, _ field: Int, _ first: UInt64, _ ports: [Port]) {
            let vector = b.vector(ports.count)
            b.link(b.slot(patch, field), vector)
            for (index, entry) in ports.enumerated() {
                let name = legacy ? entry.published : entry.label
                var fields = [0, 3]
                if !legacy && entry.tag != 0 { fields.append(1) }
                if name != nil { fields.append(2) }
                if entry.value != nil { fields.append(4) }
                let port = b.table(5, fields)
                b.link(vector + 4 + 4 * index, port)
                b.number(b.slot(port, 0), first + UInt64(index), 8)
                if !legacy { b.number(b.slot(port, 1), entry.tag, 8) }
                if let name { b.link(b.slot(port, 2), b.string(name)) }
                let subtype: UInt64 = switch entry.tag {
                case 101, 102: 1
                case 6: 4
                case 406: 12
                default: 0
                }
                let info = OrigamiFixture.typeInfo(&b, type: entry.type, subtype: subtype)
                b.link(b.slot(port, 3), info)
                if let value = entry.value {
                    let literal: Int
                    if entry.type == 3 {
                        // Legacy Float4: black with opaque alpha or four equal padding edges.
                        literal = b.table(8, [0, 4])
                        b.number(b.slot(literal, 0), 3, 1)
                        for axis in 0..<4 {
                            let component = subtype == 4 && axis == 3 ? 1.0 : value
                            b.number(b.slot(literal, 4) + axis * 8, component.bitPattern, 8)
                        }
                    } else if entry.type == 5 {
                        literal = b.table(7, [0, 6])
                        b.number(b.slot(literal, 0), 5, 1)
                        b.number(b.slot(literal, 6), value == 0 ? 0 : 1, 1)
                    } else {
                        literal = OrigamiFixture.numberValue(&b, value)
                    }
                    b.link(b.slot(port, 4), literal)
                }
            }
        }
        let base = patch(1, 7000, "desktop.Screen", "Home")
        ports(base, 5, 100, [])
        ports(base, 6, 200, [])
        let detail = patch(2, 7000, prototype, "Card")
        ports(detail, 5, 300, inputs)
        ports(detail, 6, 800, [Port(1002, "Presented", "Progress", type: 5), Port(1001, "Progress", nil)])
        for (index, driver) in drivers.enumerated() {
            let id = UInt64(index) + 3
            let value = patch(id, 4001, "builtin.splitter", driver.0)
            ports(value, 5, 400 + id, [Port(0, "Value", "Value", value: driver.1)])
            ports(value, 6, 500 + id, [Port(0, "Value", "Value")])
            OrigamiFixture.cable(&b, vector: cables, index: index, from: (id, 500 + id), to: (2, 300 + UInt64(index)))
        }
        return b.data
    }
}
