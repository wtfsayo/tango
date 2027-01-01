import Foundation
import PaperModel
import PaperEngine

/// Imports Origami's ORGM graph and ZIP container into an editable document (spec 7.9).
public nonisolated enum OrigamiImport {
    public enum Error: Swift.Error, LocalizedError {
        case invalidArchive, invalidGraph, missingGraph, multipleGraphs

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: "The Origami archive is damaged, unsupported, or too large."
            case .invalidGraph: "The Origami graph is damaged, unsupported, or too large."
            case .missingGraph: "The Origami archive does not contain a graph."
            case .multipleGraphs: "The Origami archive contains more than one graph."
            }
        }
    }

    /// Origami interprets color components in its display space or the user's sRGB preference.
    public enum SourceProfile: String, Sendable {
        case displayP3 = "display-p3"
        case sRGB = "srgb"
    }

    public static func load(_ data: Data, sourceProfile: SourceProfile = .displayP3) throws -> (package: DocumentPackage, warnings: [String]) {
        try load(data, sourceProfile: sourceProfile, preview: nil)
    }

    static func load(
        _ data: Data, sourceProfile: SourceProfile, preview: URL?,
        observer: ((OrigamiGraph) -> Void)? = nil
    ) throws -> (package: DocumentPackage, warnings: [String]) {
        guard data.count <= OrigamiArchive.limit else { throw Error.invalidArchive }
        // FlatBuffer and ZIP offsets are relative to the start of the supplied slice.
        let data = data.startIndex == 0 ? data : Data(data)
        var assets: [String: Data] = [:]
        var warnings: [String] = []
        let graph: Data
        if data.count >= 8, data.dropFirst(4).prefix(4).elementsEqual([79, 82, 71, 77]) {
            graph = data
        } else {
            let entries = try OrigamiArchive(data: data).read()
            let graphs = entries.keys.filter { $0.hasSuffix(".diamond/graph") }
            guard !graphs.isEmpty else { throw Error.missingGraph }
            guard graphs.count == 1 else { throw Error.multipleGraphs }
            graph = entries[graphs[0]]!
            let prefix = String(graphs[0].dropLast("graph".count))
            var assetNames = Set<String>()
            for path in entries.keys.sorted() where path.hasPrefix(prefix) && path != graphs[0] && !path.hasSuffix("/") {
                let name = String(path.split(separator: "/").last ?? "")
                guard !name.isEmpty else { continue }
                if !assetNames.insert(name.lowercased()).inserted {
                    warnings.append("Asset \(path) was omitted because another asset has the same filename.")
                } else {
                    assets[name] = entries[path]
                }
            }
        }
        var importer = OrigamiGraph(data: graph, assets: assets, sourceProfile: sourceProfile)
        let document = try importer.load(preview: preview, retainSource: observer != nil)
        observer?(importer)
        warnings.append(contentsOf: importer.warnings)
        return (DocumentPackage(document: document, assets: assets), warnings)
    }
}

nonisolated struct OrigamiGraph {
    let buffer: OrigamiFlatbuffer
    var sourceProfile: OrigamiImport.SourceProfile
    var warnings: [String] = []
    var patches: [UInt64: SourcePatch] = [:]
    var rootPatches: [UInt64: SourcePatch] = [:]
    var patchOrder: [UInt64] = []
    var values: [UInt64: Value] = [:]
    var valueTables: [UInt64: Int] = [:]
    var targets: [UInt64: UInt64] = [:]
    var resourceNames: [UInt64: String] = [:]
    let assets: [String: Data]
    var connections: [(UInt64, UInt64, UInt64, UInt64)] = []
    var visited = Set<Int>()
    var hierarchyVisited = Set<Int>()
    var hierarchyIDs = Set<UInt64>()
    var portCount = 0
    var layers: [UInt64: Layer] = [:]
    var nodes: [UInt64: PatchNode] = [:]
    var ports: [UInt64: [UInt64: String]] = [:]
    var comments: [GraphComment] = []
    var generated: [PatchNode] = []
    var routes: [UInt64: [NodeID]] = [:]
    var routedOutputs: [UInt64: [UInt64: PortRef]] = [:]
    var routedInputs: [UInt64: [UInt64: PortRef]] = [:]
    var imageInfoInputs: [UInt64: PortRef] = [:]
    var componentChildren: [UInt64: (table: Int, ids: [UInt64: UInt64])] = [:]
    var componentOutputs: [UInt64: [UInt64: (patch: UInt64, port: UInt64)]] = [:]
    var materialScreenLayers: [UInt64: (pushBackground: Layer, sublayer: Layer)] = [:]
    var materialScreenViews: [UInt64: (pushBackground: NodeID, sublayer: NodeID)] = [:]
    var dimensionModes = OrigamiDimensionModes()

    init(data: Data, assets: [String: Data], sourceProfile: OrigamiImport.SourceProfile = .displayP3) {
        buffer = OrigamiFlatbuffer(data: data)
        self.sourceProfile = sourceProfile
        self.assets = assets
    }

    struct SourcePort {
        var id: UInt64
        var name: String
        var defaultValue: Value?
        var defaultTable: Int?
        var type: UInt64? = nil
        var subtype: UInt64 = 0
        var tag: UInt64 = 0
    }
    struct SourcePatch {
        var builtin: UInt64
        var prototype: String
        var name: String
        var inputs: [SourcePort]
        var outputs: [SourcePort]
        var position: Point2?
        var componentRoot: UInt64?
        var valueBounds: ClosedRange<Double>?

        var isInterfaceOrientation: Bool { builtin == 5013 || prototype == "builtin.deviceOrientation" }
    }

    mutating func load(preview: URL? = nil, retainSource: Bool = false) throws -> PaperModel.Document {
        guard buffer.data.count >= 8, buffer.data.dropFirst(4).prefix(4).elementsEqual([79, 82, 71, 77]) else { throw OrigamiImport.Error.invalidGraph }
        let root = Int(try buffer.uint(0, 4))
        guard root >= 8, let patch = try buffer.table(root, 4) else { throw OrigamiImport.Error.invalidGraph }
        let documentComponents = try buffer.table(root, 11)
        let cachedComponents = try buffer.table(root, 12)
        let externalComponents = try buffer.vector(root, 14)
        var assetByID: [UInt64: String] = [:]
        for name in assets.keys.sorted() where !name.contains(".preview.") {
            if let prefix = name.split(separator: ".").first, let id = UInt64(prefix), assetByID[id] == nil {
                assetByID[id] = name
            }
        }
        // Embedded components have their own resource tables, but share the archive.
        resourceNames = assetByID
        for resource in try buffer.vector(root, 2) {
            let id = try buffer.scalar(resource, 0, 8)
            if let name = assetByID[id] {
                resourceNames[id] = name
            } else {
                warnings.append("Resource \(id) was not found in the archive.")
            }
        }
        try readValues(buffer.table(root, 3))
        if let preview, FileManager.default.fileExists(atPath: preview.path),
           let size = try viewportSize(device: buffer.selectedDevice(patch), selected: buffer.editorPair(patch, key: "selectedScreenSize")),
           let background = try screenBackground(patch),
           PrototypeImport.matchesSRGB(preview, background: background, size: size) {
            sourceProfile = .sRGB
        }
        try collect(patch, depth: 0, isRoot: true)
        // Component expansion replaces instance ports. Only source-level diagnostics need the originals.
        if retainSource { rootPatches = patches }
        try expandComponents(documentComponents, cached: cachedComponents, external: externalComponents)
        try createNodes()
        try prepareSpatial()
        try prepareScroll()
        for id in patchOrder where nodes[id]?.kind == "origamiOptionPicker" && nodes[id]?.valueType == .text {
            for (index, port) in (patches[id]?.inputs.dropFirst() ?? []).enumerated() where port.type == 13 {
                if let target = targets[port.id], let layer = layers[target] {
                    nodes[id]?.inputs["value\(index)"] = .text(layer.id.uuidString)
                } else {
                    warnings.append("Layer reference on option \(index) of patch \(id) was not found.")
                }
            }
        }
        var cables: [Connection] = []
        try prepareMedia()
        prepareSliders(cables: &cables)
        try prepareShapes()
        try prepareSignals()
        try applyDimensionModes()
        var children: [Layer] = []
        if let hierarchy = try buffer.table(patch, 3) {
            children = try hierarchyChildren(hierarchy, depth: 0)
        }
        var included = Set<UUID>()
        func gather(_ children: [Layer]) {
            for child in children {
                included.insert(child.id)
                gather(child.children)
            }
        }
        gather(children)
        for id in patchOrder where layers[id] != nil && !included.contains(layers[id]!.id) {
            children.append(layers[id]!)
            warnings.append("View “\(layers[id]!.name)” had no layer hierarchy entry and was placed at the root.")
        }
        let topPages = Set(children.filter(\.isPage).map(\.id))
        let initialPages = Set(patchOrder.compactMap { id -> LayerID? in
            guard let page = layers[id]?.id, topPages.contains(page), setting("Start State", on: id)?.boolValue == true else { return nil }
            return page
        })
        // Tango stops hit testing at the front screen. Shared controls must stay
        // above every page, not just the one that starts visible.
        if children.contains(where: \.isPage), children.contains(where: { !$0.isPage }) {
            children.sort { $0.isPage && !$1.isPage }
        }
        Self.stackStartScreens(&children, starting: initialPages)
        var screen = Layer(name: "Imported screen", kind: .screen, children: children)
        if let size = try viewportSize(device: buffer.selectedDevice(patch), selected: buffer.editorPair(patch, key: "selectedScreenSize")) {
            screen.set(.size, .size(size))
        }
        let viewport = screen.value(.size)
        func sizeNestedScreens(_ layer: inout Layer, depth: Int) {
            if depth > 1, layer.isPage {
                layer.page = nil
                layer.set(.size, viewport)
            }
            for index in layer.children.indices { sizeNestedScreens(&layer.children[index], depth: depth + 1) }
        }
        sizeNestedScreens(&screen, depth: 0)
        attachInputs(to: screen, cables: &cables)
        attachNavigation(to: screen, cables: &cables)
        try expandOperators(cables: &cables)
        try connectSpatial(screen: screen, cables: &cables)
        try connectScroll(screen: screen, cables: &cables)
        try connectMedia(screen: screen, cables: &cables)
        try connectShapes(screen: screen, cables: &cables)
        try connectSignals(screen: screen, cables: &cables)
        connectPresentation(cables: &cables)
        connectDimensionModes(cables: &cables)
        routeComponentOutputs()
        let registry = PatchRegistry.standard
        var portTypes: [NodeID: NodePorts] = [:]
        for node in nodes.values { portTypes[node.id] = registry.ports(for: node) }
        for node in generated { portTypes[node.id] = registry.ports(for: node) }
        // Tango's dependency walk follows node and cable order. Origami starts at
        // consumers and follows input port order, which decides where cycles read
        // the previous frame (Engine/topological_sort.cpp).
        var consumers = Set(connections.lazy.map { $0.2 })
        consumers.subtract(connections.lazy.map { $0.0 })
        var inputRank: [UInt64: Int] = [:]
        for id in patchOrder {
            for port in patches[id]?.inputs ?? [] { inputRank[port.id] = inputRank.count }
        }
        connections.sort { inputRank[$0.3, default: .max] < inputRank[$1.3, default: .max] }
        var risingEdges: [PortRef: PortRef] = [:]
        for (fromPatch, fromPort, toPatch, toPort) in connections {
            let output: PortRef?
            if let route = routedOutputs[fromPatch]?[fromPort] {
                output = route
            } else if let from = nodes[fromPatch], let port = ports[fromPatch]?[fromPort] {
                output = PortRef(node: from.id, port: port)
            } else {
                output = nil
            }
            let target = routedInputs[toPatch]?[toPort] ?? nodes[toPatch].flatMap { node in
                (ports[toPatch]?[toPort]).map { PortRef(node: node.id, port: $0) }
            }
            guard var output, let target,
                  let left = portTypes[output.node]?.output(output.port)?.type,
                  let right = portTypes[target.node]?.input(target.port)?.type else {
                warnings.append("A connection from patch \(fromPatch) to \(toPatch) could not be represented and was omitted. Ports: \(fromPort) → \(toPort).")
                continue
            }
            let origin = nodes[toPatch]?.position ?? .zero
            let sourcePort = patches[fromPatch]?.outputs.first { $0.id == fromPort }
            let targetPort = patches[toPatch]?.inputs.first { $0.id == toPort }
            if right == .json, nodes[fromPatch]?.kind == "origamiDrawing", sourcePort?.type == 13 {
                // The same published Drawing output feeds both PATH and UNSTRUCTURED inputs.
                output = .init(node: output.node, port: "structure")
            } else if right == .pulse, left == .bool || left == .number {
                if let edge = risingEdges[output] {
                    output = edge
                } else {
                    let pulse = PatchNode(kind: "origamiPulse", position: Point2(x: origin.x - 288, y: origin.y))
                    generated.append(pulse)
                    cables.append(Connection(from: output, to: PortRef(node: pulse.id, port: "value")))
                    let edge = PortRef(node: pulse.id, port: "turnedOn")
                    risingEdges[output] = edge
                    output = edge
                }
            } else if left == .size, right == .number,
                      patches[toPatch]?.inputs.contains(where: { $0.id == toPort && $0.type == 0 }) == true {
                // Origami reads the first component at a scalar input, before arithmetic.
                let split = PatchNode(kind: "splitPoint", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(split)
                cables.append(Connection(from: output, to: .init(node: split.id, port: "point")))
                output = .init(node: split.id, port: "x")
            } else if left == .number, right == .array, nodes[toPatch]?.kind == "add3D" {
                // Origami broadcasts a scalar to XYZ, unlike a point or size whose Z is zero.
                let vector = PatchNode(kind: "vector3D", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(vector)
                for axis in ["x", "y", "z"] {
                    cables.append(.init(from: output, to: .init(node: vector.id, port: axis)))
                }
                output = .init(node: vector.id, port: "vector")
            } else if left == .number && right == .array && patches[toPatch]?.inputs.contains(where: { $0.id == toPort && $0.name == "Rotation" }) == true {
                let rotation = PatchNode(kind: "vector3D", position: .init(x: origin.x - 576, y: origin.y))
                generated.append(rotation)
                cables.append(.init(from: output, to: .init(node: rotation.id, port: "z")))
                output = .init(node: rotation.id, port: "vector")
            } else if (left == .point || left == .size) && right == .array && patches[toPatch]?.inputs.contains(where: { $0.id == toPort && $0.type == 2 }) == true {
                output = bridgeVector(output, to3D: true, at: origin, cables: &cables)
            } else if left == .array && (right == .point || right == .size) && patches[fromPatch]?.outputs.contains(where: { $0.id == fromPort && $0.type == 2 }) == true {
                output = bridgeVector(output, to3D: false, at: origin, cables: &cables)
            } else if (targetPort?.isCornerRadius == true && right == .array && left == .number)
                        || (left == .array && right == .number && (sourcePort?.isCornerRadius == true || target.port == "cornerRadius")) {
                let bridge = PatchNode(kind: "origamiCornerRadii", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(bridge)
                cables.append(.init(from: output, to: .init(node: bridge.id, port: "value")))
                output = .init(node: bridge.id, port: right == .array ? "corners" : "radius")
                if target.port == "cornerRadius", portTypes[target.node]?.input("cornerMask") != nil {
                    // Each corner keeps its own radius, whichever of them the cable varies.
                    let outputs: [(String, LayerProperty)] = [("mask", .cornerMask), ("corners", .cornerRadii)]
                    for (port, property) in outputs {
                        let from = PortRef(node: bridge.id, port: port)
                        cables.append(.init(from: from, to: .init(node: target.node, port: property.rawValue)))
                        for route in routes[toPatch] ?? [] {
                            cables.append(.init(from: from, to: .init(node: route, port: property.rawValue)))
                        }
                    }
                }
            } else if left == .array, right == .number,
                      nodes[fromPatch]?.kind == "add3D" || (patches[fromPatch]?.builtin == 7100 && sourcePort?.tag == 1003) {
                // Scalar inputs read X from a vector sum or Layer Info's Scale.
                let split = PatchNode(kind: "split3D", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(split)
                cables.append(Connection(from: output, to: .init(node: split.id, port: "vector")))
                output = .init(node: split.id, port: "x")
            } else if !Value.canConnect(from: left, to: right) {
                warnings.append("A connection from patch \(fromPatch) to \(toPatch) requires \(left.rawValue) to \(right.rawValue) conversion and was omitted.")
                continue
            }
            cables.append(Connection(from: output, to: target))
            if target.port == LayerProperty.image.rawValue, let info = imageInfoInputs[toPatch] {
                cables.append(Connection(from: output, to: info))
            }
            // Feeding Enable back from Drag Position would delay translation by one frame.
            if patches[toPatch]?.prototype == "origami.Drag", target.port == "enabled",
               let interaction = nodes[toPatch], interaction.kind == PatchKind.interaction {
                cables.append(Connection(from: output, to: PortRef(node: interaction.id, port: "enabled")))
            }
            if let others = routes[toPatch] {
                guard cables.count + others.count <= 200_000 else { throw OrigamiImport.Error.invalidGraph }
                for route in others { cables.append(Connection(from: output, to: PortRef(node: route, port: target.port))) }
            }
        }
        guard generated.count <= 30_000, cables.count <= 200_000 else { throw OrigamiImport.Error.invalidGraph }
        warnings.append("Origami and Tango use different layout and rendering models; verify imported positions, sizing, masks, fonts, and effects.")
        var ordered = patchOrder.compactMap { consumers.contains($0) ? nodes[$0] : nil }
        for id in patchOrder where !consumers.contains(id) {
            if let node = nodes[id] { ordered.append(node) }
        }
        ordered.append(contentsOf: generated)
        var graph = Graph(nodes: ordered, connections: cables)
        if graph.connections.count != cables.count {
            warnings.append("\(cables.count - graph.connections.count) connections were replaced because more than one cable reached the same input.")
        }
        graph.comments = comments
        var document = PaperModel.Document(screen: screen, graph: graph)
        let unplaced = Set(layers.compactMap { id, layer in patches[id]?.position == nil ? layer.id : nil })
        document.arrangeViews(of: unplaced, measure: PatchRegistry.standard.height)
        return document
    }


    /// Visual Effect inputs that connectPresentation wires to the materialTint patch rather
    /// than to a layer property.
    static let visualEffectInputNames: Set<String> = ["material", "fade", "appearance"]

    /// Particle inputs whose values are passed to the generated particle settings patch
    /// rather than to a layer property, so the generic layer-property warning stays quiet.
    static let particleInputNames: Set<String> = [
        "birthrate", "lifetime", "velocity", "velocity variance", "angle", "angle range",
        "acceleration", "size range", "size delta", "color start", "color end",
        "random seed", "scale", "blend mode", "effects",
    ]

    /// Native viewport sizes for known Origami device keys, adapted from Origami's
    /// `DVDeviceFallbackInfoForDeviceKey` in `DVDeviceFallbackInfo.cpp`, copyright Meta Platforms,
    /// Inc. and affiliates and licensed under the Apache License 2.0 (see LICENSE-Origami).
    /// Source: xplat/diamond/ViewerCore/ViewerCore/DVDeviceFallbackInfo.cpp in
    /// https://github.com/facebookincubator/origami-oss.
    static let deviceFallbackSizes: [String: Size2] = [
        "AppleThunderbolt": Size2(width: 2560, height: 1440),
        "AppleWatch-38mm": Size2(width: 136, height: 170),
        "AppleWatch-42mm": Size2(width: 156, height: 195),
        "DellUltraSharpHD": Size2(width: 2560, height: 1440),
        "DellXPS15": Size2(width: 1920, height: 1080),
        "GalaxyNote5": Size2(width: 360, height: 640),
        "GalaxySDuos": Size2(width: 480, height: 800),
        "GalaxyY": Size2(width: 320, height: 427),
        "GooglePixel": Size2(width: 411, height: 731),
        "GooglePixelXL": Size2(width: 411.4859, height: 822.85718),
        "MacBookPro-15": Size2(width: 1440, height: 900),
        "MotoE": Size2(width: 360, height: 640),
        "MotoG": Size2(width: 360, height: 640),
        "Nexus5-3x": Size2(width: 360, height: 640),
        "Nexus5x": Size2(width: 411, height: 731),
        "Nexus9": Size2(width: 1024, height: 768),
        "SamsungGalaxyS8": Size2(width: 360, height: 740),
        "SonyTV": Size2(width: 1280, height: 720),
        "SonySmartWatch": Size2(width: 213, height: 213),
        "MacWindow": Size2(width: 1440, height: 900),
        "iPad": Size2(width: 1024, height: 768),
        "iPadPro": Size2(width: 1366, height: 1024),
        "iPhone6": Size2(width: 375, height: 667),
        "iPhone6Plus": Size2(width: 414, height: 736),
        "iPhone5": Size2(width: 320, height: 568),
        "iPhoneX": Size2(width: 375, height: 812),
        "iPhoneXS": Size2(width: 375, height: 812),
        "iPhoneXS Max": Size2(width: 414, height: 896),
        "iPhoneXR": Size2(width: 414, height: 896),
        "iPhone12Pro": Size2(width: 390, height: 844),
        "iPhone13": Size2(width: 390, height: 844),
        "iPhone13Pro": Size2(width: 390, height: 844),
        "iPhone13ProMax": Size2(width: 428, height: 926),
        "iPhone13Mini": Size2(width: 375, height: 812),
    ]

    /// Some keys were stored with different casing; the native lookup compares case-insensitively.
    private static let deviceFallbackSizesByKey: [String: Size2] = Dictionary(
        uniqueKeysWithValues: deviceFallbackSizes.map { ($0.key.lowercased(), $0.value) }
    )

    func viewportSize(device: String?, selected: Point2?) -> Size2? {
        let size = selected.flatMap { point in
            (1...8192).contains(point.x) && (1...8192).contains(point.y) ? Size2(width: point.x, height: point.y) : nil
        }
        // Origami historically omits the device key for its default phone.
        let key = device.flatMap { $0.isEmpty ? nil : $0 } ?? "iPhone6"
        // Unknown devices have no native dimensions to fall back to.
        guard let portrait = Self.deviceFallbackSizesByKey[key.lowercased()] else { return size }
        // selectedScreenSize can record an editor rotation, not a playback lock.
        // Only reinterpret a known device's native dimensions, never a custom canvas.
        let landscape = Size2(width: portrait.height, height: portrait.width)
        guard size == nil || size == portrait || size == landscape else { return size }

        var initial = portrait
        for id in patchOrder {
            guard let patch = patches[id], patch.isInterfaceOrientation else { continue }
            func input(_ tag: UInt64) -> Value? {
                guard let port = patch.inputs.first(where: { $0.tag == tag }) else { return nil }
                return values[port.id] ?? port.defaultValue
            }
            // Tags 102–105 follow Start In's enum order, not the visible port order.
            let start = (input(101)?.numberValue ?? 0).rounded(.towardZero).whole
            let allowed = (102...105).map { tag in input(UInt64(tag))?.boolValue ?? (tag != 105) }
            let orientation = allowed.indices.contains(start) && allowed[start] ? start : allowed.firstIndex(of: true) ?? 0
            initial = orientation == 1 || orientation == 2 ? landscape : portrait
            if start != -1 { break }
        }
        return initial
    }

    /// Origami opens with every Screen whose Start State is on presented, each over the
    /// ones before it in the layer list. The first becomes Tango's first screen, where the
    /// stack starts; the rest keep their order above it and are marked to start presented
    /// over it, so the last one shows and Dismiss uncovers the one beneath.
    static func stackStartScreens(_ children: inout [Layer], starting: Set<LayerID>) {
        let order = children.filter { $0.isPage && starting.contains($0.id) }.map(\.id)
        guard let base = order.first, let index = children.firstIndex(where: { $0.id == base }) else { return }
        children.insert(children.remove(at: index), at: 0)
        let presented = Set(order.dropFirst())
        for index in children.indices where presented.contains(children[index].id) {
            children[index].startsPresented = true
        }
    }

    func setting(_ name: String, on id: UInt64) -> Value? {
        guard let port = patches[id]?.inputs.first(where: { $0.name == name }) else { return nil }
        return values[port.id] ?? port.defaultValue
    }

    mutating func attachNavigation(to screen: Layer, cables: inout [Connection]) {
        let pages = Set(screen.pages.map(\.id))
        var connected: [UInt64: Set<UInt64>] = [:]
        for (from, output, to, input) in connections {
            if layers[from]?.isPage == true { connected[from, default: []].insert(output) }
            if layers[to]?.isPage == true { connected[to, default: []].insert(input) }
        }
        // Origami's screens report Progress (the transition's progress), Presented (on while
        // the screen is out) and, on ios.Screen, X Offset (−0.3 × (screen width × Progress)).
        // material.Screen reports Previous Screen Scale (1 → 0.85 under Push, 1 otherwise).
        func screenOutput(_ port: SourcePort, from source: SourcePatch) -> String? {
            switch port.tag {
            case 1001: return "progress"
            case 1002: return "showing"
            case 1003: return source.prototype == "material.Screen" ? "previousScreenScale" : "xOffset"
            default: break
            }
            switch port.name.lowercased().filter({ $0.isLetter || $0.isNumber }) {
            case "previousscreenscale" where source.prototype == "material.Screen": return "previousScreenScale"
            case "progress": return "progress"
            case "presented": return "showing"
            case "xoffset": return "xOffset"
            default: return nil
            }
        }
        var nestedViewport: (size: PortRef, offset: PortRef)?
        for id in patchOrder {
            guard let layer = layers[id], layer.isPage, let source = patches[id],
                  let node = nodes[id] else { continue }
            let origin = node.position
            let used = connected[id] ?? []
            if !pages.contains(layer.id) {
                guard source.prototype == "ios.Screen" else { continue }
                // Nested screens are ordinary views in their parent's layout, not entries
                // on the device's navigation stack. Only lower a static presentation.
                guard !source.inputs.contains(where: {
                    used.contains($0.id) && ["Present", "Dismiss", "Start State"].contains($0.name)
                }) else { continue }
                if nestedViewport == nil {
                    let size = PatchNode(kind: "layerSize", position: .init(x: origin.x - 1344, y: origin.y), layerID: screen.id)
                    let offset = PatchNode(kind: "multiply", position: .init(x: origin.x - 1008, y: origin.y),
                                           name: "Screen Parallax", inputs: ["b": .number(-Navigation.parallax)], valueType: .number)
                    generated += [size, offset]
                    cables.append(.init(from: .init(node: size.id, port: "width"), to: .init(node: offset.id, port: "a")))
                    nestedViewport = (.init(node: size.id, port: "size"), .init(node: offset.id, port: "result"))
                }
                if let nestedViewport {
                    let outputs = attachNestedScreen(id, source: source, view: node, layer: layer,
                                                     viewport: nestedViewport, cables: &cables)
                    for port in source.outputs {
                        if let name = screenOutput(port, from: source), let route = outputs[name] {
                            routedOutputs[id, default: [:]][port.id] = route
                        }
                    }
                }
                continue
            }
            let style: Navigation.Style
            if source.prototype == "desktop.Screen" {
                // desktop.Screen has no transition: Present and Dismiss show or hide it at once.
                style = .replace
            } else if source.prototype == "material.Screen" {
                // material.Screen's Transition enum is 0 Modal, 1 Push, 2 None.
                let transition = setting("Transition", on: id)?.numberValue ?? 1
                style = transition == 0 ? .modal : transition == 1 ? .push : .replace
            } else {
                let transition = setting("Transition", on: id)?.numberValue
                style = transition == 1 ? .modal : transition == 2 ? .replace : .push
            }
            var show = PatchNode(kind: PatchKind.navigate, position: .init(x: origin.x - 336, y: origin.y),
                                 inputs: ["style": .text(style.rawValue), "origamiTiming": .bool(true)], layerID: layer.id)
            if source.prototype == "material.Screen" {
                show.inputs["material"] = .bool(true)
                show.inputs["edgeSwipe"] = .bool(false)
            }
            let back = PatchNode(kind: PatchKind.navigateBack, position: .init(x: origin.x - 336, y: origin.y + 252))
            var usesShow = false, usesBack = false
            for port in source.inputs where port.name == "Present" || port.name == "Dismiss" {
                guard used.contains(port.id) else { continue }
                let present = port.name == "Present"
                if present { usesShow = true } else { usesBack = true }
                routedInputs[id, default: [:]][port.id] = .init(node: present ? show.id : back.id, port: "go")
            }
            for port in source.outputs {
                guard let name = screenOutput(port, from: source) else { continue }
                if used.contains(port.id) { usesShow = true }
                if name == "previousScreenScale" {
                    let scale = PatchNode(kind: "transition",
                                          position: .init(x: origin.x - 672, y: origin.y + 72),
                                          name: "Previous Screen Scale",
                                          inputs: ["start": .number(1), "end": .number(style == .push ? 0.85 : 1)],
                                          valueType: .number)
                    generated.append(scale)
                    cables.append(Connection(from: .init(node: show.id, port: "progress"),
                                             to: .init(node: scale.id, port: "progress")))
                    routedOutputs[id, default: [:]][port.id] = .init(node: scale.id, port: "value")
                } else {
                    routedOutputs[id, default: [:]][port.id] = .init(node: show.id, port: name)
                }
            }
            if let edge = source.inputs.first(where: { $0.name == "Edge Swipe" }) {
                if used.contains(edge.id) {
                    usesShow = true
                    routedInputs[id, default: [:]][edge.id] = .init(node: show.id, port: "edgeSwipe")
                } else {
                    show.inputs["edgeSwipe"] = .bool(setting("Edge Swipe", on: id)?.boolValue ?? true)
                }
            }
            if usesBack { show.origamiDismiss = back.id }
            generated.append(show)
            if usesBack { generated.append(back) }
            if let views = materialScreenViews[id] {
                let backdrop = PatchNode(kind: "transition",
                                         position: .init(x: origin.x - 672, y: origin.y - 72),
                                         name: "Push Background",
                                         inputs: ["start": .number(0), "end": .number(style == .push ? 0.8 : 0)],
                                         valueType: .number)
                generated.append(backdrop)
                cables.append(Connection(from: .init(node: show.id, port: "progress"),
                                         to: .init(node: backdrop.id, port: "progress")))
                cables.append(Connection(from: .init(node: backdrop.id, port: "value"),
                                         to: .init(node: views.pushBackground, port: LayerProperty.opacity.rawValue)))
            }
            if usesShow || usesBack {
                warnings.append("“\(layer.name)” uses the \(style.rawValue) transition. Dismiss goes back one screen.")
            }
        }
    }

    private mutating func attachNestedScreen(
        _ id: UInt64, source: SourcePatch, view: PatchNode, layer: Layer,
        viewport: (size: PortRef, offset: PortRef), cables: inout [Connection]
    ) -> [String: PortRef] {
        let origin = view.position
        let start = setting("Start State", on: id)?.boolValue ?? false
        let presented = PatchNode(kind: "value", position: .init(x: origin.x - 1008, y: origin.y + 216),
                                  name: "\(layer.name) Presented", inputs: ["value": .bool(start)], valueType: .bool)
        // The spring starts at its target. Enable gates drawing and hit testing only;
        // disabling the view must not reset Presented or its numeric Progress.
        let progress = PatchNode(kind: "value", position: .init(x: origin.x - 672, y: origin.y),
                                 name: "\(layer.name) Progress", valueType: .number)
        let offset = PatchNode(kind: "multiply", position: .init(x: origin.x - 336, y: origin.y),
                               name: "\(layer.name) X Offset", valueType: .number)
        let visible = PatchNode(kind: "and", position: .init(x: origin.x - 336, y: origin.y + 216),
                                name: "\(layer.name) Visible", inputs: ["b": layer.value(.visible)])
        generated += [presented, progress, offset, visible]
        let showing = PortRef(node: presented.id, port: "value")
        let amount = PortRef(node: progress.id, port: "value")
        cables.append(.init(from: showing, to: .init(node: progress.id, port: "value")))
        cables.append(.init(from: showing, to: .init(node: visible.id, port: "a")))
        cables.append(.init(from: viewport.offset, to: .init(node: offset.id, port: "a")))
        cables.append(.init(from: amount, to: .init(node: offset.id, port: "b")))
        cables.append(.init(from: viewport.size, to: .init(node: view.id, port: LayerProperty.size.rawValue)))
        cables.append(.init(from: .init(node: visible.id, port: "result"), to: .init(node: view.id, port: LayerProperty.visible.rawValue)))
        if let enable = source.inputs.first(where: { $0.name == "Enable" }) {
            routedInputs[id, default: [:]][enable.id] = .init(node: visible.id, port: "b")
        }
        return ["showing": showing, "progress": amount, "xOffset": .init(node: offset.id, port: "result")]
    }

    // Origami's operators can have more operands than Tango's binary patches.
    mutating func expandOperators(cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id], source.inputs.count > 2, let node = nodes[id],
                  ["add", "add3D", "subtract", "multiply", "divide", "mod", "min", "max", "and", "or", "joinText"].contains(node.kind),
                  let output = source.outputs.first else { continue }
            let native = PatchRegistry.standard.ports(for: node)
            guard native.inputs.count == 2, let result = native.outputs.first else { continue }
            let rhs = native.inputs[1]
            var previous = PortRef(node: node.id, port: result.id)
            for (index, input) in source.inputs.dropFirst(2).enumerated() {
                guard generated.count < 30_000 else { throw OrigamiImport.Error.invalidGraph }
                var next = PatchNode(kind: node.kind, position: .init(x: node.position.x + Double(index + 1) * 288, y: node.position.y),
                                     valueType: node.valueType)
                if rhs.type == .array {
                    next.inputs[rhs.id] = try arrayLiteral(input)
                } else {
                    next.inputs[rhs.id] = (values[input.id] ?? input.defaultValue)?.coerced(to: rhs.type)
                }
                cables.append(Connection(from: previous, to: .init(node: next.id, port: native.inputs[0].id)))
                generated.append(next)
                routedInputs[id, default: [:]][input.id] = .init(node: next.id, port: rhs.id)
                previous = .init(node: next.id, port: result.id)
            }
            routedOutputs[id, default: [:]][output.id] = previous
        }
    }

    mutating func attachInputs(to screen: Layer, cables: inout [Connection]) {
        var parents: [LayerID: LayerID] = [:]
        func index(_ layer: Layer) {
            for child in layer.children {
                parents[child.id] = layer.id
                index(child)
            }
        }
        index(screen)
        // A front page intercepts touches before they reach Tango’s root.
        let pages = screen.pages
        let touchSurface = pages.count == 1 ? pages[0].id : screen.id
        var views: [LayerID: NodeID] = [:]
        for (id, layer) in layers { views[layer.id] = nodes[id]?.id }
        var drags: [LayerID: (touch: NodeID, split: NodeID)] = [:]
        var twoFinger: NodeID?
        for id in patchOrder {
            guard let source = patches[id], var node = nodes[id] else { continue }
            if source.builtin == 5002, let size = source.outputs.first(where: { $0.name == "Screen Size" }) {
                let viewport = PatchNode(kind: "layerSize", position: .init(x: node.position.x, y: node.position.y + 252), layerID: screen.id)
                generated.append(viewport)
                routedOutputs[id, default: [:]][size.id] = .init(node: viewport.id, port: "size")
            }
            // A loop entering an instance repeats the whole subtree, even when
            // the published value only reaches a descendant (e.g. a card icon).
            if let root = source.componentRoot, let layer = layers[root] {
                node.kind = PatchKind.componentInput
                node.layerID = layer.id
                nodes[id] = node
                continue
            }
            if node.kind == "origamiPopSwitch" {
                let rawGesture = setting("Gesture", on: id)?.numberValue ?? 1
                let gesture = Int((rawGesture.isFinite ? min(max(rawGesture, 0), 6) : 1).rounded(.towardZero))
                let x = node.position.x, y = node.position.y
                if gesture >= 3 {
                    // Origami's Pop Switch reads two-finger gestures from the whole screen
                    // (and the Mac trackpad), from the first touch down and without Enable
                    // or Layer gating. One input serves every such switch on the screen.
                    let input: NodeID
                    if let existing = twoFinger {
                        input = existing
                    } else {
                        let shared = PatchNode(kind: "origamiTwoFinger", position: .init(x: x - 312, y: y), layerID: screen.id)
                        generated.append(shared)
                        twoFinger = shared.id
                        input = shared.id
                    }
                    cables.append(Connection(from: .init(node: input, port: "active"), to: .init(node: node.id, port: "hold")))
                    let value: String
                    switch gesture {
                    case 3: value = "scale"
                    case 4: value = "rotation"
                    case 5: value = "x"
                    default: value = "y"
                    }
                    cables.append(Connection(from: .init(node: input, port: value), to: .init(node: node.id, port: "drag")))
                    node.inputs["twoFinger"] = .bool(true)
                    nodes[id] = node
                } else if gesture == 1 || gesture == 2 {
                    // The default Layer has no entry in the value map. Like an explicit
                    // zero, it observes the screen; a dangling layer ID must not.
                    let layer = source.inputs.first(where: { $0.name == "Layer" }).flatMap { input -> LayerID? in
                        let target = targets[input.id] ?? 0
                        return target == 0 ? touchSurface : layers[target]?.id
                    }
                    guard let layer else {
                        warnings.append("“\(source.name)” has no gesture target. Only its wired controls were imported.")
                        continue
                    }
                    if drags[layer] == nil {
                        var touch = PatchNode(kind: PatchKind.interaction, position: .init(x: x - 624, y: y), layerID: layer)
                        touch.observesDescendantTouches = true
                        let split = PatchNode(kind: "splitPoint", position: .init(x: x - 312, y: y))
                        generated += [touch, split]
                        cables.append(Connection(from: .init(node: touch.id, port: "drag"), to: .init(node: split.id, port: "point")))
                        drags[layer] = (touch.id, split.id)
                    }
                    let drag = drags[layer]!
                    cables.append(Connection(from: .init(node: drag.touch, port: "down"), to: .init(node: node.id, port: "hold")))
                    cables.append(Connection(from: .init(node: drag.split, port: gesture == 1 ? "x" : "y"), to: .init(node: node.id, port: "drag")))
                }
                continue
            }
            guard [7100, 7101, 7500, 7501, 7502].contains(source.builtin) || source.prototype == "origami.Drag" else { continue }
            let scroll = source.builtin == 7502
            let input = source.inputs.first { $0.name == (scroll ? "Content Layer" : "Layer") }
            let reference = input.flatMap { port -> UInt64? in
                if let target = targets[port.id] { return target }
                // Interaction's unwritten Layer defaults to the whole screen, not a missing view.
                return source.builtin == 7500 && valueTables[port.id] == nil ? 0 : nil
            }
            if node.kind == PatchKind.interaction { node.observesDescendantTouches = true }
            guard let target = reference,
                  let layer = target == 0 ? (source.builtin == 7500 ? touchSurface : screen.id) : layers[target]?.id else {
                // Zero denotes the screen. A dangling ID observes nothing; keep the
                // real Interaction and its cables so assigning a view restores it.
                if node.origamiInteraction == true, let reference, reference != 0 {
                    warnings.append("“\(source.name)” targets missing view \(reference). Its Interaction patch is unbound and keeps its cables.")
                    nodes[id] = node
                    continue
                }
                warnings.append("Interaction patch \(id) has no supported target view.")
                nodes[id] = nil
                continue
            }
            node.layerID = layer
            if scroll {
                // The source graph already applies the offset to its content. A scrolling
                // stack here would move the same children a second time.
                guard let parent = parents[layer], let viewport = views[parent], let content = views[layer] else {
                    warnings.append("Scroll “\(source.name)” has no supported viewport and was omitted.")
                    nodes[id] = nil
                    continue
                }
                let horizontal = node.inputs["axis"] == .text("Horizontal")
                let axis = horizontal ? "frameWidth" : "frameHeight"
                node.layerID = parent
                let extent = PatchNode(kind: "subtract", position: Point2(x: node.position.x - 324, y: node.position.y), name: "Scroll limit")
                generated.append(extent)
                cables.append(Connection(from: PortRef(node: viewport, port: axis), to: PortRef(node: extent.id, port: "a")))
                cables.append(Connection(from: PortRef(node: content, port: axis), to: PortRef(node: extent.id, port: "b")))
                cables.append(Connection(from: PortRef(node: extent.id, port: "result"), to: PortRef(node: node.id, port: "min")))
                if node.inputs["page"] != nil && !connections.contains(where: { edge in
                    edge.2 == id && source.inputs.contains { $0.name == "Settings" && $0.id == edge.3 }
                }) {
                    cables.append(Connection(from: PortRef(node: viewport, port: axis), to: PortRef(node: node.id, port: "page")))
                }
                // Origami's Scroll reads the padding and anchor of the layer it scrolls:
                // the padding counts the pages, the anchor shifts the position it reports.
                // Tango's Scroll never sees that layer, so its settings carry them. When a
                // Settings patch is shared or arrives through another patch, writing the
                // layer's geometry there would lose the other scroll's; keep it on this
                // Scroll instead and leave the authored settings and their route untouched.
                if let content = layers[target] {
                    // A wired mode can switch to paging even if its saved default is off or free.
                    func geometry(_ name: String) -> (anchor: Bool, padding: Bool) {
                        guard let input = source.inputs.first(where: { $0.name == name }) else { return (true, false) }
                        if connections.contains(where: { $0.2 == id && $0.3 == input.id }) { return (true, true) }
                        let mode = (values[input.id] ?? input.defaultValue)?.numberValue ?? 1
                        return (mode > 0, mode == 2)
                    }
                    let x = geometry("Scroll X"), y = geometry("Scroll Y")
                    let origin = content.value(.anchor).pointValue
                    let anchor = Point2(x: x.anchor ? origin.x : 0, y: y.anchor ? origin.y : 0)
                    let padding = Size2(
                        width: x.padding ? content.value(.paddingLeft).numberValue + content.value(.paddingRight).numberValue : 0,
                        height: y.padding ? content.value(.paddingTop).numberValue + content.value(.paddingBottom).numberValue : 0)
                    let settings = source.inputs.first { $0.name == "Settings" }
                    let feeder = connections.first { $0.2 == id && $0.3 == settings?.id }
                    if let feeder {
                        let directSettings = nodes[feeder.0]?.kind == "origamiScrollSettings"
                        let exclusive = directSettings && connections.allSatisfy { edge in
                            edge.0 != feeder.0 || (edge.2 == id && edge.3 == settings?.id)
                        }
                        if exclusive {
                            if anchor != .zero || padding != .zero {
                                nodes[feeder.0]?.inputs["contentPadding"] = .size(padding)
                                nodes[feeder.0]?.inputs["contentAnchor"] = .point(anchor)
                            }
                        } else {
                            node.inputs["contentPadding"] = .size(padding)
                            node.inputs["contentAnchor"] = .point(anchor)
                            node.inputs["localGeometry"] = .bool(true)
                        }
                    } else if anchor != .zero || padding != .zero {
                        let carrier = PatchNode(
                            kind: "origamiScrollSettings", position: Point2(x: node.position.x - 324, y: node.position.y + 252),
                            name: "Scroll Settings",
                            inputs: ["contentPadding": .size(padding), "contentAnchor": .point(anchor)])
                        generated.append(carrier)
                        cables.append(Connection(from: PortRef(node: carrier.id, port: "settings"), to: PortRef(node: node.id, port: "settings")))
                    }
                }
                warnings.append("Scroll on “\(layers[target]?.name ?? source.name)” uses the parent viewport. Check bounds, paging and jump settings.")
            }
            nodes[id] = node
        }
    }

    /// The patch list is flat. Only a top-level artboard can supply the preview's backdrop.
    private func screenBackground(_ root: Int) throws -> ColorValue? {
        guard let hierarchy = try buffer.table(root, 3) else { return nil }
        let top = Set(try buffer.vector(hierarchy, 1).map { try buffer.scalar($0, 0, 8) })
        var screen: Int?
        for patch in try buffer.vector(root, 9) where top.contains(try buffer.scalar(patch, 0, 8)) {
            let prototype = try buffer.string(patch, 2)
            guard prototype == "ios.Screen" || prototype == "desktop.Screen" || prototype == "material.Screen" else { continue }
            guard screen == nil else { return nil }
            screen = patch
        }
        guard let screen else { return nil }
        for port in try buffer.vector(screen, 5) where try buffer.string(port, 2) == "Background" {
            let id = try buffer.scalar(port, 0, 8)
            if case let .color(color)? = values[id] { return color }
        }
        return nil
    }

    mutating func collect(_ table: Int, depth: Int, isRoot: Bool = false) throws {
        guard depth <= 128, visited.count < 10_000, visited.insert(table).inserted else { throw OrigamiImport.Error.invalidGraph }
        if !isRoot {
            let id = try buffer.scalar(table, 0, 8)
            guard id != 0, patches[id] == nil else { throw OrigamiImport.Error.invalidGraph }
            let builtin = try buffer.scalar(table, 1, 2)
            var valueBounds: ClosedRange<Double>?
            func readPorts(_ index: Int) throws -> [SourcePort] {
                try buffer.vector(table, index).map { port in
                    let table = try buffer.table(port, 4)
                    var value = try table.flatMap { try buffer.value($0) }
                    let info = try buffer.table(port, 3)
                    let id = try buffer.scalar(port, 0, 8)
                    let subtype = try info.map { try buffer.scalar($0, 1, 1) } ?? 0
                    let type = try info.map { try buffer.scalar($0, 0, 1) }
                    // A Value patch reads its input through TypeInfo before publishing it.
                    // A spring driving opacity can overshoot; the binding cannot.
                    if builtin == 4001, index == 5, type == 0, let info {
                        func limit(_ slot: Int) throws -> Double? {
                            guard let bound = try buffer.table(info, slot),
                                  case let .number(value)? = try buffer.value(bound) else { return nil }
                            return value
                        }
                        let minimum = try limit(2), maximum = try limit(3)
                        if minimum != nil || maximum != nil {
                            let low = minimum ?? -Double.greatestFiniteMagnitude
                            let high = maximum ?? Double.greatestFiniteMagnitude
                            guard low <= high else { throw OrigamiImport.Error.invalidGraph }
                            valueBounds = low...high
                        }
                    }
                    // Legacy Float4 colors share their representation with insets and radii.
                    let isColor = type == 30 || (type == 3 && subtype == 4)
                    if isColor, case let .color(color)? = values[id] {
                        values[id] = .color(sourceProfile.sRGBColor(color))
                    }
                    if isColor, case let .color(color)? = value {
                        value = .color(sourceProfile.sRGBColor(color))
                    }
                    return try SourcePort(id: id, name: buffer.string(port, 2) ?? "", defaultValue: value, defaultTable: table,
                                          type: type, subtype: subtype, tag: buffer.scalar(port, 1, 8))
                }
            }
            let inputs = try readPorts(5)
            let source = try SourcePatch(builtin: builtin, prototype: buffer.string(table, 2) ?? "",
                                         name: buffer.string(table, 4) ?? "", inputs: inputs, outputs: readPorts(6),
                                         position: buffer.editorPair(table, key: "position").map {
                                             Point2(x: $0.x * PatchGrid.unit, y: $0.y * PatchGrid.unit)
                                         }, valueBounds: valueBounds)
            guard source.inputs.count + source.outputs.count <= 100_000 - portCount else { throw OrigamiImport.Error.invalidGraph }
            portCount += source.inputs.count + source.outputs.count
            patches[id] = source
            patchOrder.append(id)
        }
        let cables = try buffer.vector(table, 10)
        guard cables.count <= 100_000 - connections.count else { throw OrigamiImport.Error.invalidGraph }
        for cable in cables {
            connections.append((try buffer.scalar(cable, 0, 8), try buffer.scalar(cable, 1, 8), try buffer.scalar(cable, 2, 8), try buffer.scalar(cable, 3, 8)))
        }
        let children = try buffer.vector(table, 9)
        if !isRoot && !children.isEmpty { warnings.append("Nested patch group was flattened; published ports may not connect.") }
        for child in children { try collect(child, depth: depth + 1) }
    }

    private func supportsScalarCombiner(_ source: SourcePatch) throws -> Bool {
        guard source.inputs.count == 4, source.outputs.count == 1, let type = source.outputs.first?.type else { return false }
        if type == 0 { return true }
        guard type == 16 else { return false }
        // Only fixed dimensions can be combined as numbers without losing layout modes.
        for port in source.inputs where port.type == 16 {
            if let raw = valueTables[port.id] ?? port.defaultTable,
               try buffer.scalar(raw, 0, 1) == 16, let dimension = try buffer.table(raw, 11),
               try buffer.scalar(dimension, 0, 1) != 0 { return false }
        }
        return true
    }

    mutating func createNodes() throws {
        let registry = PatchRegistry.standard
        let kinds: [UInt64: String] = [
            1000: "add", 1001: "subtract", 1002: "multiply", 1003: "divide", 1004: "mod", 1005: "min", 1006: "max",
            1007: "origamiTransition", 1008: "progress", 1009: "clamp", 1017: "abs",
            2000: "or", 2001: "and", 2002: "not", 3000: "equal", 3001: "greater", 3002: "less", 3003: "greaterEqual", 3004: "lessEqual",
            3005: "approximatelyEqual",
            4000: "origamiOptionPicker", 4001: "value", 4003: "origamiSwitch", 4004: "origamiPopAnimation", 4005: "origamiPulse", 4006: "origamiSample", 4007: "counter",
            4009: "origamiDelay", 4011: "origamiBouncyConverter", 4012: "origamiOptionSwitch", 4013: "origamiSmoothValue",
            4014: "origamiClassicAnimation", 4015: "origamiRepeatingAnimation", 4008: "origamiRepeatingPulse", 4020: "optionRoute",
            4021: "startPulse", 4027: "origamiSpringAnimation", 4028: "origamiSpringConverter", 4063: "origamiFluidSpring",
            4064: "origamiFluidSpringConverter",
            5009: "origamiDateTimeFormatter", 5014: "stopwatch", 7502: "scroll", 7120: "keyboardInfo", 7206: "textStyle", 7207: "textStyles", 8002: "edgeInsets",
            5000: "time", 5002: "deviceInfo", 5004: "keyboard", 7100: "origamiLayerInfo", 7101: "videoTime", 7201: "textLength", 7500: "interaction", 7501: "origamiHover",
            8000: "makePoint", 8003: "splitPoint",
            10000: "loop", 10001: "loopRunningTotal", 10004: "loopOverArray",
            10005: "loopFilter", 10006: "loopAny", 10007: "loopToArray", 10008: "loopBuilder", 10009: "loopCount",
            10010: "loopReorder", 10012: "loopSum", 10100: "loopAppend", 10101: "loopInsert", 10103: "loopRemove",
            10104: "loopShuffle", 10105: "loopReverse", 10106: "loopDedupe",
        ]
        let components = ["origami.Drag": PatchKind.interaction, "origami.Velocity": "origamiDelta",
                          "origami.PopSwitch": "origamiPopSwitch",
                          "origami.LoopSum": "loopSum", "origami.LoopOptionSwitch": "loopOptionSwitch"]
        let connectedInputs = Set(connections.lazy.map { $0.3 })
        var pulseCounts: [UInt64: Int] = [:]
        for (from, port, to, _) in connections where patches[to]?.builtin == 2000 {
            guard let sender = patches[from] else { continue }
            let tap = sender.builtin == 7500 && sender.outputs.first(where: { $0.id == port })?.name == "Tap"
            if tap || [4005, 4008, 4021, 4023].contains(sender.builtin) { pulseCounts[to, default: 0] += 1 }
        }
        var unplaced = 0
        for id in patchOrder {
            let source = patches[id]!
            if source.isInterfaceOrientation {
                warnings.append("Interface Orientation uses the stored settings at import. The screen won’t rotate during playback.")
                continue
            }
            if handlesSpatial(source) || handlesScroll(source) || handlesMedia(source) || handlesShapes(source) || handlesSignals(source) { continue }
            if source.builtin == 1019, let position = source.position {
                let size = source.inputs.first { $0.name == "Size" }.flatMap { (values[$0.id] ?? $0.defaultValue)?.pointValue }
                let width = min(10_000, max(8, size?.x ?? 24)) * PatchGrid.unit
                let height = min(10_000, max(4, size?.y ?? 16)) * PatchGrid.unit
                comments.append(GraphComment(text: source.name, origin: position, size: Size2(width: width, height: height)))
                continue
            }
            let isLayer = (7000..<7030).contains(source.builtin)
            let node: PatchNode
            if isLayer {
                let kind: LayerKind
                switch source.builtin {
                case 7000 where source.prototype == "ios.TextField": kind = .textField
                case 7002: kind = .text
                case 7007: kind = .video
                case 7010: kind = .textField
                case 7015: kind = .ellipse
                case 7019: kind = .image
                case 7021: kind = .lottie
                default: kind = .view
                }
                let name = source.name.isEmpty ? kind.displayName : source.name
                let materialScreen = source.prototype == "material.Screen"
                let page = source.prototype == "ios.Screen" || source.prototype == "desktop.Screen" || materialScreen
                var layer = page ? Layer.newPage(name: name) : Layer(name: name, kind: kind)
                // Origami gives every layer perspective from the screen width; Tango's own
                // views keep their affine transform, so only imported ones ask for it.
                layer.origamiTransform = true
                if source.builtin == 7014 { layer.origamiRectangle = true }
                if kind == .textField { layer.origamiTextInput = true }
                // Origami's Visual Effect is a Material component with no position or size
                // ports: it fills the bounds of the layer it is placed in and is absolute,
                // so it stays out of a stack's layout. Layout sizes its Grow dimensions
                // from the parent's bounds.
                let visualEffect = source.prototype == "ios.VisualEffect"
                if visualEffect {
                    layer.set(.absolute, .bool(true))
                    layer.set(.position, .point(.zero))
                    layer.set(.anchor, .point(.zero))
                    layer.set(.widthMode, .text("Grow"))
                    layer.set(.heightMode, .text("Grow"))
                }
                var applied = Set<LayerProperty>()
                var smoothCorners = false
                let trim = source.inputs.firstIndex { $0.name == "Start" }
                let shadow = source.inputs.firstIndex { $0.name == "Offset" }.flatMap { offset -> Int? in
                    guard offset >= 3, source.inputs[offset - 3].name == "Color",
                          source.inputs[offset - 2].name == "Opacity", source.inputs[offset - 1].name == "Radius" else { return nil }
                    return offset
                }
                if let shadow {
                    func field(_ index: Int) -> Value? {
                        let port = source.inputs[shadow - index]
                        return values[port.id] ?? port.defaultValue
                    }
                    if let opacity = field(2)?.numberValue, opacity > 0 {
                        var color = field(3)?.colorValue ?? .black
                        color.alpha *= opacity
                        layer.set(.shadowColor, .color(color))
                        layer.set(.shadowRadius, .number(max(0.5, field(1)?.numberValue ?? 0)))
                        if let offset = field(0) { layer.set(.shadowOffset, offset) }
                    }
                }
                for (index, port) in source.inputs.enumerated() {
                    let name = port.name.lowercased()
                    // A Visual Effect's Material, Fade and Appearance inputs drive the
                    // materialTint patch connectPresentation adds rather than a layer property.
                    if visualEffect, Self.visualEffectInputNames.contains(name) { continue }
                    if let shadow, (shadow - 3...shadow).contains(index) { continue }
                    if kind == .text || kind == .textField {
                        // Typography controls and range tables are applied together below.
                        if (180...186).contains(port.tag) || [188, 189, 191].contains(port.tag) { continue }
                        if kind == .text && [6, 18, 20, 32].contains(port.tag) { continue }
                    }
                    if name == "shape" && source.builtin == 7001 || ["stroke start", "stroke end", "stroke color", "stroke width"].contains(name)
                        || trim.map({ index == $0 - 2 && name == "color" || index == $0 - 1 && name == "width" || index == $0 || index == $0 + 1 && name == "end" }) == true { continue }
                    let raw = valueTables[port.id] ?? port.defaultTable
                    if let raw, try buffer.scalar(raw, 0, 1) == 2, let vector = try buffer.field(raw, 3) {
                        if name == "scale" {
                            let x = try buffer.double(vector), y = try buffer.double(vector + 8)
                            layer.set(.scale, .number(x))
                            if y != -10000 && x != y { warnings.append("Nonuniform scale on “\(layer.name)” was approximated.") }
                            continue
                        }
                        if ["position", "rotation", "pivot"].contains(name) { continue }
                    }
                    if name == "size", let raw, try buffer.scalar(raw, 0, 1) == 17,
                       let dimensions = try buffer.table(raw, 12) {
                        for (index, property) in [(0, LayerProperty.widthMode), (1, LayerProperty.heightMode)] {
                            guard let dimension = try buffer.table(dimensions, index) else { continue }
                            let mode = try buffer.scalar(dimension, 0, 1)
                            switch mode {
                            case 0: layer.set(property, .text("Fixed"))
                            case 1: layer.set(property, .text("Auto"))
                            case 2: layer.set(property, .text("Grow"))
                            default: warnings.append("Percentage sizing on “\(layer.name)” needs adjustment.")
                            }
                        }
                    }
                    if name == "spacing", let raw, try buffer.scalar(raw, 0, 1) == 20,
                       let pair = try buffer.table(raw, 15) {
                        let horizontal = layer.properties[.axis] == .text("Horizontal")
                        if let spacing = try buffer.table(pair, horizontal ? 0 : 1) {
                            let mode = try buffer.scalar(spacing, 0, 1)
                            if mode == 0 {
                                let amount = try buffer.field(spacing, 1).map { try buffer.double($0) } ?? 0
                                layer.set(.spacing, .number(amount))
                            } else {
                                layer.set(.distribution, .text(mode == 2 ? "Space Evenly" : "Space Between"))
                            }
                        }
                        continue
                    }
                    // Origami's Smooth Corners (tag 40), named Smoothing in older documents.
                    // Absent or false draws circular corners, which is the source default.
                    if port.tag == 40 || (port.tag == 0 && (name == "smoothing" || name == "smooth corners")) {
                        smoothCorners = (values[port.id] ?? port.defaultValue)?.coerced(to: .bool)?.boolValue ?? false
                        continue
                    }
                    guard let value = values[port.id] ?? port.defaultValue else {
                        if valueTables[port.id] != nil {
                            if source.builtin == 7005 {
                                warnings.append("“\(layer.name)” has an unsupported \(port.name) value for its particle emitter.")
                            } else {
                                warnings.append("Property “\(port.name)” on “\(layer.name)” has an unsupported value.")
                            }
                        }
                        continue
                    }
                    if page, name == "start state" || name == "transition" { continue }
                    if page, source.prototype == "ios.Screen", name == "edge swipe", case .bool = value { continue }
                    // Tag 29 is the stroke's Position, not the layer's translation.
                    if port.tag == 29, name == "position", kind == .view || kind == .ellipse {
                        if case let .number(raw) = value, let code = Int(exactly: raw) {
                            layer.origamiBorderPosition = Layer.BorderPosition(rawValue: code)
                        }
                        continue
                    }
                    if name == "position type", case let .number(mode) = value {
                        layer.set(.absolute, .bool(mode == 1))
                        continue
                    }
                    if name == "alignment", case let .point(alignment) = value {
                        func position(_ value: Double) -> String { value < 1.0 / 3 ? "Start" : value > 2.0 / 3 ? "End" : "Center" }
                        let horizontal = layer.properties[.axis] == .text("Horizontal")
                        layer.set(.alignment, .text(position(horizontal ? alignment.y : alignment.x)))
                        layer.set(.distribution, .text(position(horizontal ? alignment.x : alignment.y)))
                        continue
                    }
                    if name == "margin", let edges = try arrayLiteral(port) {
                        layer.set(.margin, edges)
                        continue
                    }
                    // Origami's Fill Style 1 fits the picture; 0 fills and crops it.
                    if name == "fill style", kind == .image, case let .number(style) = value {
                        layer.set(.contentMode, .text(style == 1 ? "Fit" : "Fill"))
                        continue
                    }
                    if name == "padding", case let .color(edges) = value {
                        layer.set(.paddingTop, .number(edges.red))
                        layer.set(.paddingRight, .number(edges.green == -10000 ? edges.red : edges.green))
                        layer.set(.paddingBottom, .number(edges.blue == -10000 ? edges.red : edges.blue))
                        layer.set(.paddingLeft, .number(edges.alpha == -10000 ? layer.value(.paddingRight).numberValue : edges.alpha))
                        continue
                    }
                    // Origami's Radius (tag 24) is a VEC4 of TL, TR, BL, BR radii whose
                    // -10000 components follow their dependency (TR and BL follow TL, BR
                    // follows BL). Zero is a square corner, not an auto one. The shadow
                    // blur's Radius (tag 163) is a different input with the same name.
                    let isCornerRadius = port.tag == 24
                        || (port.tag != 163 && (name == "corner radius" || (port.tag == 0 && name == "radius")))
                    if isCornerRadius, !applied.contains(.cornerRadius), let radii = OrigamiCornerRadii(value: value) {
                        layer.set(.cornerRadius, .number(radii.radius))
                        applied.insert(.cornerRadius)
                        // A cabled Radius input overrides the layer's own value; its mask and
                        // radii come from the connection: uniform scalars round every corner,
                        // while a corner-radius vector drives both through its conversion.
                        if !connectedInputs.contains(port.id), radii.radius > 0 {
                            if radii.mask != 15 { layer.set(.cornerMask, .number(Double(radii.mask))) }
                            if radii.hasVaryingRadii { layer.set(.cornerRadii, radii.radiiValue) }
                        }
                        continue
                    }
                    if name == "layout", case let .bool(enabled) = value {
                        layer.set(.layout, .text(enabled ? "Stack" : "None"))
                        continue
                    }
                    if name == "direction", case let .number(direction) = value {
                        layer.set(.axis, .text(direction == 0 ? "Vertical" : "Horizontal"))
                        if direction == 2, layer.value(.layout) == .text("Stack") {
                            layer.set(.layout, .text("Wrap"))
                        }
                        continue
                    }
                    let property: LayerProperty?
                    switch name {
                    case "position": property = .position
                    case "size": property = .size
                    case "anchor": property = .anchor
                    case "opacity": property = .opacity
                    case "color" where kind == .textField: property = port.tag == 15037 ? .placeholderColor : .textColor
                    case "cursor color" where kind == .textField: property = .cursorColor
                    case "color", "fill", "background", "background color": property = kind == .text ? .textColor : .fill
                    case "text": property = kind == .textField && port.tag == 15042 ? .placeholder : .text
                    case "image": property = .image
                    case "video", "animation", "lottie": property = .video
                    case "volume" where kind == .video: property = .volume
                    case "loop" where kind == .video: property = .loops
                    case "play" where kind == .video: property = .playing
                    case "rate" where kind == .video: property = .playbackRate
                    // Playback (tag 147) chooses Tango's video clock: `connectMedia`.
                    case _ where kind == .video && port.tag == 147: continue
                    case "font name": property = .fontFamily
                    case "font size": property = .fontSize
                    case "corner radius": property = .cornerRadius
                    case "radius" where port.tag != 163: property = .cornerRadius
                    case "rotation": property = .rotation
                    case "scale" where source.builtin != 7005: property = .scale
                    case "clip content": property = .clips
                    case "enable": property = .visible
                    default: property = nil
                    }
                    if let property, let converted = value.coerced(to: property.type), applied.insert(property).inserted {
                        layer.set(property, converted)
                    } else if values[port.id] != nil, !(source.builtin == 7005 && Self.particleInputNames.contains(name)) {
                        warnings.append("Property “\(port.name)” on “\(layer.name)” was not imported.")
                    }
                }
                if materialScreen {
                    // Content scales independently of the screen-sized push backdrop.
                    func container(_ name: String) -> Layer {
                        var child = Layer(name: name, kind: .view)
                        child.origamiTransform = true
                        child.set(.absolute, .bool(true))
                        child.set(.widthMode, .text("Grow"))
                        child.set(.heightMode, .text("Grow"))
                        return child
                    }
                    var push = container("Push Background")
                    let transition = setting("Transition", on: id)?.numberValue ?? 1
                    let presented = setting("Start State", on: id)?.boolValue ?? false
                    push.set(.fill, .color(.black))
                    push.set(.opacity, .number(presented && transition == 1 ? 0.8 : 0))
                    var sublayer = container("Sublayer Placeholder")
                    for key in [LayerProperty.fill, .scale, .layout, .axis, .alignment, .distribution,
                                .spacing, .paddingLeft, .paddingRight, .paddingTop, .paddingBottom] {
                        sublayer.properties[key] = layer.properties.removeValue(forKey: key)
                    }
                    materialScreenLayers[id] = (push, sublayer)
                    let position = source.position ?? .zero
                    let pushView = PatchNode(kind: PatchKind.view,
                                             position: .init(x: position.x - 360, y: position.y - 96),
                                             layerID: push.id)
                    let sublayerView = PatchNode(kind: PatchKind.view,
                                                 position: .init(x: position.x - 360, y: position.y + 96),
                                                 layerID: sublayer.id)
                    generated += [pushView, sublayerView]
                    materialScreenViews[id] = (pushView.id, sublayerView.id)
                    if let port = source.inputs.first(where: { $0.name == "Background" }) {
                        routedInputs[id, default: [:]][port.id] = .init(node: sublayerView.id, port: LayerProperty.fill.rawValue)
                    }
                    if let port = source.inputs.first(where: { $0.name == "Scale" }) {
                        routedInputs[id, default: [:]][port.id] = .init(node: sublayerView.id, port: LayerProperty.scale.rawValue)
                    }
                }
                layer.smoothCorners = smoothCorners
                if source.builtin == 7004 {
                    // A Color Fill covers its parent, including padding, without taking a stack slot.
                    layer.set(.absolute, .bool(true))
                    layer.set(.widthMode, .text("Grow"))
                    layer.set(.heightMode, .text("Grow"))
                }
                if source.prototype == "origami.Shimmer" {
                    layer.set(.fill, .color(.black))
                    layer.set(.clips, .bool(true))
                    let size = source.inputs.first { $0.name == "Size" }.flatMap { (values[$0.id] ?? $0.defaultValue)?.pointValue } ?? Point2(x: 380, y: 667)
                    let length = source.inputs.first { $0.name == "Length" }.flatMap { (values[$0.id] ?? $0.defaultValue)?.numberValue } ?? 0.5
                    layer.set(.shimmerWidth, .number(size.x * length))
                }
                if kind == .text || kind == .textField { try applyText(source, to: &layer) }
                if kind == .text, let symbol = Self.systemSymbols[layer.value(.text).textValue],
                   !FontBook.isAvailable(layer.value(.fontFamily).textValue) {
                    let side = layer.value(.fontSize).numberValue
                    let color = layer.value(.textColor)
                    layer.kind = .symbol
                    layer.set(.symbol, .text(symbol))
                    layer.set(.fill, color)
                    layer.set(.size, .size(.init(width: side, height: side)))
                    layer.properties[.text] = nil
                    layer.properties[.textColor] = nil
                }
                layers[id] = layer
                node = .view(of: layer.id)
                if ![7000, 7001, 7002, 7004, 7005, 7007, 7010, 7014, 7015, 7019, 7020, 7021].contains(source.builtin) {
                    warnings.append("View “\(layer.name)” (\(source.prototype)) was approximated as a plain view.")
                }
            } else {
                let first = source.inputs.first.flatMap { values[$0.id] ?? $0.defaultValue }
                let kind: String?
                if source.valueBounds != nil { kind = "clamp" }
                else if source.builtin == 1000 && source.outputs.first?.type == 2 { kind = "add3D" }
                else if source.builtin == 1000 && first?.type == .text { kind = "joinText" }
                else if source.builtin == 1007 && source.outputs.first?.type == 2 { kind = "transition3D" }
                else if source.builtin == 4018 { kind = try supportsScalarCombiner(source) ? "origamiCombiner" : "value" }
                else if source.builtin == 8000 && source.outputs.first?.signalType == .size { kind = "makeSize" }
                else if pulseCounts[id] == source.inputs.count { kind = "mergePulses" }
                else { kind = kinds[source.builtin] ?? components[source.prototype] }
                guard let kind, let definition = registry.definition(kind) else {
                    warnings.append("Patch “\(source.name.isEmpty ? source.prototype : source.name)” (builtin \(source.builtin)) is not supported and was omitted.")
                    continue
                }
                var patch = PatchNode(kind: kind, name: source.name.isEmpty ? nil : source.name)
                if kind == PatchKind.interaction, source.builtin == 7500, source.prototype != "origami.Drag" {
                    patch.origamiInteraction = true
                }
                if let bounds = source.valueBounds {
                    patch.inputs["min"] = .number(bounds.lowerBound)
                    patch.inputs["max"] = .number(bounds.upperBound)
                } else if source.builtin == 4018 && kind == "value" {
                    patch.valueType = .number
                    warnings.append("“\(source.name)” uses the bound property directly. Check its blend and start value.")
                } else if (1001...1006).contains(source.builtin), source.outputs.first?.type == 2 {
                    patch.valueType = .point
                } else if kind == "loopReorder", source.inputs.first?.type == 2 {
                    patch.valueType = .point
                } else if source.builtin == 4001, let port = source.inputs.first {
                    patch.valueType = port.signalType ?? first?.type
                } else if definition.isGeneric {
                    let index = ["origamiOptionPicker", "optionRoute", "origamiTransition"].contains(kind) ? 1 : 0
                    if index < source.inputs.count {
                        let port = source.inputs[index]
                        if let type = port.signalType ?? (values[port.id] ?? port.defaultValue)?.type, definition.genericTypes.contains(type) {
                            patch.valueType = type
                        }
                    }
                }
                if let variable = definition.variableInputs {
                    let count = source.inputs.count - (definition.inputs.count - 1)
                    patch.inputCount = min(variable.range.upperBound, max(variable.range.lowerBound, count))
                    if count > variable.range.upperBound { warnings.append("“\(source.name)” has more inputs than Tango supports.") }
                }
                if kind == "scroll" {
                    let x = setting("Scroll X", on: id)?.numberValue ?? 0
                    let y = setting("Scroll Y", on: id)?.numberValue ?? 0
                    // Both axes move as they do in Origami (direction locking, bounce);
                    // the legacy Axis and Offset follow the vertical axis when both are on.
                    patch.inputs["axis"] = .text(y > 0 ? "Vertical" : "Horizontal")
                    if (y > 0 ? y : x) == 2 { patch.inputs["page"] = .number(1) }
                }
                node = patch
            }
            var mutable = node
            if let position = source.position {
                mutable.position = position
            } else if !isLayer {
                mutable.position = Point2(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
                unplaced += 1
            }
            let native = registry.ports(for: node)
            var mapped: [UInt64: String] = [:]
            for (sourcePorts, nativePorts, input) in [(source.inputs, native.inputs, true), (source.outputs, native.outputs, false)] {
                for (index, port) in sourcePorts.enumerated() {
                    let normal = port.name.lowercased().filter { $0.isLetter || $0.isNumber }
                    let alias: String?
                    switch (node.kind, normal) {
                    case ("deviceInfo", "device"): alias = "name"
                    case ("deviceInfo", "appearance"): alias = "dark"
                    case ("keyboardInfo", "appearence"): alias = "appearance"
                    case (PatchKind.view, "background"), (PatchKind.view, "fill"): alias = "fill"
                    case (PatchKind.view, "color") where layers[id]?.kind == .textField:
                        alias = port.tag == 15037 ? "placeholderColor" : "textColor"
                    case (PatchKind.view, "text") where port.tag == 15042: alias = "placeholder"
                    case (PatchKind.view, "fontname"): alias = "fontFamily"
                    case (PatchKind.view, "color"): alias = layers[id]?.kind == .text ? "textColor" : "fill"
                    case (PatchKind.view, "radius") where port.tag == 163: alias = "shadowRadius"
                    case (PatchKind.view, "radius"), (PatchKind.view, "cornerradius"): alias = "cornerRadius"
                    case (PatchKind.view, "enable"): alias = "visible"
                    case (PatchKind.view, "position") where input && port.tag == 29: continue
                    case (PatchKind.view, "positiontype"): alias = "absolute"
                    case (PatchKind.view, "xoffset"): alias = "pageOffsetX"
                    case (PatchKind.view, "styleoverride"): alias = "textStyles"
                    case (PatchKind.interaction, "enable"): alias = "enabled"
                    case ("textStyle", _), ("textStyles", _), ("edgeInsets", _):
                        alias = index < nativePorts.count ? nativePorts[index].id : nil
                    case (PatchKind.view, "width"): alias = "strokeWidth"
                    case (PatchKind.view, "padding") where port.subtype == 12: continue
                    case (PatchKind.view, "clipcontent"): alias = "clips"
                    case ("scroll", "x"): alias = "offsetX"
                    case ("scroll", "y"): alias = "offsetY"
                    case ("optionRoute", _) where !input: continue
                    case ("origamiRepeatingPulse", "frequency"): alias = "interval"
                    case ("origamiHover", "hover"): alias = "hovering"
                    case (PatchKind.interaction, "position") where source.prototype == "origami.Drag",
                         (PatchKind.interaction, "translation") where source.prototype == "origami.Drag": alias = "drag"
                    case ("progress", "startvalue"): alias = "start"
                    case ("progress", "endvalue"): alias = "end"
                    case ("origamiPopAnimation", "progress"): alias = "value"
                    case ("origamiSmoothValue", "hysterisis"), ("origamiSmoothValue", "hysteresis"): alias = "rising"
                    case ("origamiSpringConverter", "bouciness"): alias = "bounciness"
                    case ("loopReorder", "input"): alias = "loop"
                    case ("loopReorder", "indexloop"): alias = "indices"
                    case ("loopAppend", "insertatend"): alias = "append"
                    case ("splitPoint", "w"): alias = "x"
                    case ("splitPoint", "h"): alias = "y"
                    case ("counter", "maximumcount"): alias = "modulus"
                    case ("counter", "jumptonumber"): alias = "jumpTo"
                    case ("clamp", _) where source.valueBounds != nil: alias = input ? "value" : "result"
                    case ("origamiCombiner", _):
                        // Value takes the bound property’s name. Tags survive renaming and
                        // the serialized order (Progress, Value, Type, Start Value) differs from tag order.
                        switch port.tag {
                        case 1: alias = "progress"
                        case 2: alias = "start"
                        case 3, 100: alias = "value"
                        case 4: alias = "type"
                        default: alias = nativePorts[index].id
                        }
                    case ("value", _) where input && source.builtin == 4018 && index != 1: continue
                    case ("value", _): alias = "value"
                    case ("makePoint", "w"): alias = "x"
                    case ("makePoint", "h"): alias = "y"
                    case ("makeSize", "w"): alias = "width"
                    case ("makeSize", "h"): alias = "height"
                    default: alias = nil
                    }
                    let match = nativePorts.first { port in
                        if let alias { return port.id == alias }
                        return !normal.isEmpty && port.name.lowercased().filter { $0.isLetter || $0.isNumber } == normal
                    }
                    let positional = !isLayer && (normal.isEmpty || (sourcePorts.count == 1 && nativePorts.count == 1))
                    guard let match = match ?? (positional && index < nativePorts.count ? nativePorts[index] : nil) else { continue }
                    mapped[port.id] = match.id
                    if input, !isLayer, match.type == .array, port.isCornerRadius,
                       let value = values[port.id] ?? port.defaultValue, let radii = OrigamiCornerRadii(value: value) {
                        mutable.inputs[match.id] = radii.arrayValue
                    } else if input, match.type == .array, let value = try arrayLiteral(port) {
                        mutable.inputs[match.id] = value
                    } else if input, node.kind == "value", match.type == .number, case let .color(radii)? = values[port.id] ?? port.defaultValue {
                        mutable.inputs[match.id] = .number(radii.red)
                    } else if input, !isLayer, let value = values[port.id] ?? port.defaultValue, let coerced = value.coerced(to: match.type) {
                        if !match.options.isEmpty, !match.options.contains(coerced.textValue) {
                            warnings.append("“\(source.name)” uses an unsupported \(port.name) setting. Tango’s default was used.")
                        } else {
                            mutable.inputs[match.id] = coerced
                        }
                    }
                }
            }
            if mutable.kind == "optionRoute" {
                guard source.outputs.count <= 24, generated.count + source.outputs.count <= 20_000 else {
                    throw OrigamiImport.Error.invalidGraph
                }
                for (index, output) in source.outputs.enumerated() {
                    var route = mutable
                    if index > 0 {
                        route.id = UUID()
                        route.position.y += Double(index) * 204
                    }
                    route.inputs["index"] = .number(Double(index))
                    if index == 0 { mutable = route }
                    else {
                        generated.append(route)
                        routes[id, default: []].append(route.id)
                    }
                    routedOutputs[id, default: [:]][output.id] = PortRef(node: route.id, port: "value")
                }
            }
            nodes[id] = mutable
            ports[id] = mapped
        }
    }

    // SF private-use characters need a symbol name when the source font is unavailable.
    private static let systemSymbols = ["\u{1006E4}": "triangle.fill", "\u{100001}": "circle.fill", "\u{1006F7}": "stop.fill"]

    mutating func hierarchyChildren(_ table: Int, depth: Int, ids: [UInt64: UInt64]? = nil, masked: Bool = false) throws -> [Layer] {
        guard depth <= 128, hierarchyIDs.count < 100_000, masked || ids != nil || hierarchyVisited.insert(table).inserted else { throw OrigamiImport.Error.invalidGraph }
        var result: [Layer] = []
        // Origami lists children back to front, the same way Tango draws them (the last
        // child on top), so the order is kept as written.
        let children = try buffer.vector(table, masked ? 2 : 1)
        func mapped(_ child: Int) throws -> UInt64 {
            let id = try buffer.scalar(child, 0, 8)
            guard let ids else { return id }
            guard let mapped = ids[id] else { throw OrigamiImport.Error.invalidGraph }
            return mapped
        }
        for child in children {
            let id = try mapped(child)
            if id != 0, !hierarchyIDs.insert(id).inserted { throw OrigamiImport.Error.invalidGraph }
            var nested = try hierarchyChildren(child, depth: depth + 1, ids: ids)
            var content = try hierarchyChildren(child, depth: depth + 1, ids: ids, masked: true)
            if let instance = componentChildren[id] {
                nested += try hierarchyChildren(instance.table, depth: depth + 1, ids: instance.ids)
                content += try hierarchyChildren(instance.table, depth: depth + 1, ids: instance.ids, masked: true)
            }
            if var layer = layers[id] {
                if let chrome = materialScreenLayers[id], content.isEmpty {
                    var sublayer = chrome.sublayer
                    sublayer.children += nested
                    layer.children = [chrome.pushBackground, sublayer]
                    result.append(layer)
                    continue
                }
                if !content.isEmpty {
                    var group = Layer(name: "\(layer.name) mask", kind: .view)
                    group.maskGroup = true
                    for property in [LayerProperty.position, .anchor, .size, .widthMode, .heightMode, .margin, .absolute] {
                        group.properties[property] = layer.properties[property]
                    }
                    if group.value(.size).sizeValue == .zero && group.value(.widthMode) == .text("Auto") {
                        group.set(.absolute, .bool(false))
                        group.set(.widthMode, .text("Grow"))
                        group.set(.heightMode, .text("Grow"))
                        for index in content.indices where !content[index].value(.absolute).boolValue {
                            content[index].set(.anchor, .point(.init(x: 0.5, y: 0.5)))
                            content[index].set(.position, .point(.zero))
                        }
                    }
                    layer.set(.position, .point(.zero))
                    layer.set(.anchor, .point(.init(x: 0.5, y: 0.5)))
                    layer.children += nested
                    group.children = [layer] + content
                    result.append(group)
                    continue
                }
                if !nested.isEmpty && !layer.kind.canHaveChildren {
                    warnings.append("Children of “\(layer.name)” were lifted because this view cannot contain children in Tango.")
                    result.append(layer)
                    result.append(contentsOf: nested)
                } else {
                    layer.children += nested
                    result.append(layer)
                }
            } else {
                if id != 0 { warnings.append("Layer \(id) has no supported view; its children were lifted.") }
                result.append(contentsOf: nested)
                result.append(contentsOf: content)
            }
        }
        return result
    }
}
