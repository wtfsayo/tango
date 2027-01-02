import Foundation
import PaperModel
import PaperEngine

/// Imports Origami's ORGM graph and ZIP container into an editable document (spec 7.9).
public nonisolated enum OrigamiImport {
    public enum Error: Swift.Error, LocalizedError {
        case invalidArchive, invalidGraph, missingGraph, multipleGraphs
        case formatTooOld, formatTooNew

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: "The Origami archive is damaged, unsupported, or too large."
            case .invalidGraph: "The Origami graph is damaged, unsupported, or too large."
            case .missingGraph: "The Origami archive does not contain a graph."
            case .multipleGraphs: "The Origami archive contains more than one graph."
            case .formatTooOld: "This Origami file is too old. Open it in Origami Studio and save a newer copy."
            case .formatTooNew: "This file requires a newer Origami format. Import a copy compatible with format 132 or earlier."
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
        var scriptFiles: [String: Data] = [:]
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
            let resources = prefix + "resources/"
            var assetNames = Set<String>()
            var fallback: [(path: String, name: String)] = []
            // Origami looks up an exact relative path. Reserve direct resources before
            // flattening other files into the package's case-insensitive namespace.
            for (path, bytes) in entries where path.hasPrefix(prefix) && path != graphs[0] && !path.hasSuffix("/") {
                guard let leaf = path.lastIndex(of: "/") else { continue }
                let name = String(path[path.index(after: leaf)...])
                guard !name.lowercased().hasSuffix(".bookmark") else { continue }
                guard path == resources + name else {
                    fallback.append((path, name))
                    continue
                }
                // As for a component folder, two direct resources cannot share a package name.
                guard assetNames.insert(name.folding(options: .caseInsensitive, locale: nil)).inserted else {
                    throw Error.invalidArchive
                }
                scriptFiles[name] = bytes
            }
            assets = scriptFiles
            fallback.sort { $0.path < $1.path }
            for (path, name) in fallback {
                if assetNames.insert(name.folding(options: .caseInsensitive, locale: nil)).inserted {
                    assets[name] = entries[path]
                } else {
                    warnings.append("Asset \(path) was omitted because another asset has the same filename.")
                }
            }
        }
        return try convert(graph, assets: assets, scriptFiles: scriptFiles, sourceProfile: sourceProfile,
                           preview: preview, warnings: warnings, observer: observer)
    }

    static func convert(
        _ graph: Data, assets: [String: Data], scriptFiles: [String: Data], sourceProfile: SourceProfile,
        preview: URL? = nil, warnings: [String] = [], observer: ((OrigamiGraph) -> Void)?
    ) throws -> (package: DocumentPackage, warnings: [String]) {
        var importer = OrigamiGraph(data: graph, assets: assets, sourceProfile: sourceProfile)
        importer.scriptFiles = scriptFiles
        importer.warnings = warnings
        let document = try importer.load(preview: preview, retainSource: observer != nil)
        observer?(importer)
        return (DocumentPackage(document: document, assets: assets), importer.warnings)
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
    var largeTextPorts = Set<UInt64>()
    var targets: [UInt64: UInt64] = [:]
    var resourceNames: [UInt64: String] = [:]
    var nonImageResources = Set<UInt64>()
    var scriptFiles: [String: Data] = [:]
    var dataFiles: [UInt64: String] = [:]
    let assets: [String: Data]
    var connections: [(UInt64, UInt64, UInt64, UInt64)] = []
    var visited = Set<Int>()
    var hierarchyVisited = Set<Int>()
    var hierarchyIDs = Set<UInt64>()
    var portCount = 0
    var enumBudget = OrigamiFlatbuffer.EnumBudget()
    var layers: [UInt64: Layer] = [:]
    var nodes: [UInt64: PatchNode] = [:]
    var ports: [UInt64: [UInt64: String]] = [:]
    var comments: [GraphComment] = []
    var generated: [PatchNode] = []
    var routes: [UInt64: [NodeID]] = [:]
    var routedOutputs: [UInt64: [UInt64: PortRef]] = [:]
    var routedInputs: [UInt64: [UInt64: PortRef]] = [:]
    /// Each expanded layer instance's definition hierarchy, outermost first: a definition whose
    /// only root is another instance is followed by that instance's own.
    var componentChildren: [UInt64: [(table: Int, ids: [UInt64: UInt64], slot: UInt64?, choices: Bool)]] = [:]
    /// The layers nested under each expanded instance, by the copy of its definition's default
    /// Sublayer Container they go into, until the hierarchy reaches that container.
    var slotContents: [UInt64: [Layer]] = [:]
    var componentOutputs: [UInt64: [UInt64: (patch: UInt64, port: UInt64)]] = [:]
    /// Origami's container paths for an observer. Nil unless one asked, so imports pay nothing.
    var trace: SourceTrace?
    /// Each imported Screen's Sublayer Container, the view its content is drawn in, with
    /// the Push Background a material.Screen keeps behind it.
    var screenContainers: [UInt64: (pushBackground: Layer?, sublayer: Layer)] = [:]
    var screenContainerViews: [UInt64: (pushBackground: NodeID?, sublayer: NodeID)] = [:]
    var nestedPushLayers: [LayerID: [Layer]] = [:]
    /// Each ios.VisualEffect's body layers, in its group back to front: the Blur Effect and
    /// the Color Fill that connectPresentation drives from its Material Tint.
    var visualEffectParts: [UInt64: (blur: LayerID, fill: LayerID)] = [:]
    var dimensionModes = OrigamiDimensionModes()
    var textCasts: [PortRef: NodeID] = [:]
    /// Each stock Sound Kit's sounds, as its Option Picker offers them (`resolveSoundKits`).
    var soundKits: [UInt64: Value] = [:]
    /// The 3D Scenes, their objects and the walk through them (`OrigamiScene3D.swift`).
    var scene3D = OrigamiScene3D()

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
        var isVariant = false
        /// Decode after component expansion, charging every copy to the same budget.
        var enumPort: Int?
        /// TypeInfoF with numeric bounds; only read its values for a mapped number input.
        var limitInfo: Int?

        // LayerPorts::BlendMode. Older layers may only carry the display name.
        var isBlendMode: Bool { tag == 38 || (tag == 0 && name == "Blend Mode") }

        var outlineProperty: LayerProperty? {
            switch tag {
            case 27: .lineCap
            case 34: .lineJoin
            case 40: .smoothing
            case 0:
                switch name.lowercased() {
                case "line cap": .lineCap
                case "line join": .lineJoin
                case "smoothing", "smooth corners": .smoothing
                default: nil
                }
            default: nil
            }
        }

        // LayerPorts uses the same display names for the layer and its shadow.
        var shadowProperty: LayerProperty? {
            switch tag {
            case 160: .shadowColor
            case 161: .shadowOpacity
            case 162: .shadowOffset
            case 163: .shadowRadius
            default: nil
            }
        }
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
        /// A component instance refers to a body stored separately from its own ports.
        var reference: ComponentKey?
        /// Set by collect for authored patches, not synthesized relays or loop boundaries.
        var origin: OrigamiOrigin?
        var repeatsComponent = false
        /// The copies of components with per-port loop behaviors this patch is inside, outermost
        /// first (`PatchNode.origamiBodies`).
        var bodies: [UUID] = []
        /// A group input of such a component's body, or one the import adds in front of the
        /// patches a looping published input reaches directly: it becomes a Component Input even
        /// where the component has no layer.
        var loopBoundary = false

        var isInterfaceOrientation: Bool { builtin == 5013 || prototype == "builtin.deviceOrientation" }
        /// The instance Origami keeps as a Sublayer Container's only child, standing in for the layers
        /// nested under the component's instance (prototypes.h, VIRTUAL_SUBLAYER_PREFIX).
        var isVirtualSublayer: Bool { prototype.hasPrefix("com.virtualSublayer") }
    }

    /// A sliding artboard exposes Origami Viewer's black backing, even at a fractional edge.
    static func importedScreen(children: [Layer]) -> Layer {
        var screen = Layer(name: "Imported screen", kind: .screen, children: children)
        screen.set(.fill, .color(.black))
        return screen
    }

    mutating func load(preview: URL? = nil, retainSource: Bool = false) throws -> PaperModel.Document {
        guard buffer.data.count >= 8, buffer.data.dropFirst(4).prefix(4).elementsEqual([79, 82, 71, 77]) else { throw OrigamiImport.Error.invalidGraph }
        let root = Int(try buffer.uint(0, 4))
        guard root >= 8, let patch = try buffer.table(root, 4) else { throw OrigamiImport.Error.invalidGraph }
        try OrigamiFlatbuffer.checkVersion(
            Int32(bitPattern: UInt32(buffer.scalar(root, 1, 4))),
            compatibility: Int32(bitPattern: UInt32(buffer.scalar(root, 0, 4)))
        )
        if retainSource { trace = SourceTrace() }
        let definitions = try componentDefinitions(root)
        let pictures = try readResources(root, definitions: definitions)
        readDataFiles(pictures)
        try readValues(buffer.table(root, 3))
        let deviceKey = try buffer.selectedDevice(patch)
        if let preview, FileManager.default.fileExists(atPath: preview.path),
           let size = try viewportSize(device: deviceKey, selected: buffer.editorPair(patch, key: "selectedScreenSize")),
           let background = try screenBackground(patch),
           PrototypeImport.matchesSRGB(preview, background: background, size: size) {
            sourceProfile = .sRGB
        }
        try collect(patch, depth: 0, isRoot: true)
        // Component expansion replaces instance ports. Only source-level diagnostics need the originals,
        // and only the root graph's own patches: a flattened group's patches are nested in Origami.
        if retainSource { rootPatches = patches.filter { trace?.paths[$0.key] == nil } }
        try expandComponents(definitions)
        try resolveSoundKits(definitions)
        try createNodes(deviceKey: deviceKey)
        try prepareScripts(pictures)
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
        initializeLayerValues()
        var cables: [Connection] = []
        try prepareMedia(pictures: pictures)
        try prepareSoundPlayers()
        prepareSliders(cables: &cables)
        try prepareMapViews(cables: &cables, pictures: pictures)
        try prepareShapes()
        try prepareSignals()
        prepareTouches()
        prepareGesture()
        prepareVirtualTouch()
        try prepareColor()
        try prepareGradient()
        try prepareBezier()
        try prepareStructure()
        try prepareBase64()
        preparePhotoLibrary()
        prepareOpenURL()
        try prepareNetworkRequest()
        try prepareWebSocket()
        try prepareBluetooth()
        try prepareTextSize()
        try applyDimensionModes()
        try prepareScene3D()
        var children: [Layer] = []
        if let hierarchy = try buffer.table(patch, 3) {
            children = try hierarchyChildren(hierarchy, depth: 0)
        }
        // A Sublayer Container missing from its definition's hierarchy is never built, nor is what it holds.
        for slot in slotContents.keys.sorted() {
            children += unrendered(slotContents[slot] ?? [], from: slot,
                                   warning: "The sublayer container “\(layers[slot]?.name ?? "")” has no layer hierarchy entry. The layers placed in its component were kept hidden.")
        }
        slotContents = [:]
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
        noteReflectiveContainerChildren(children)
        let topPages = Set(children.filter(\.isPage).map(\.id))
        let initialPages = Set(patchOrder.compactMap { id -> LayerID? in
            guard let page = layers[id]?.id, topPages.contains(page), setting("Start State", on: id)?.boolValue == true else { return nil }
            // A cabled Start State is read by the screen's Navigate as the prototype starts.
            if let start = patches[id]?.inputs.first(where: { $0.name == "Start State" }),
               connections.contains(where: { $0.2 == id && $0.3 == start.id }) { return nil }
            return page
        })
        // Tango stops hit testing at the front screen. Shared controls must stay
        // above every page, not just the one that starts visible.
        if children.contains(where: \.isPage), children.contains(where: { !$0.isPage }) {
            children.sort { $0.isPage && !$1.isPage }
        }
        Self.stackStartScreens(&children, starting: initialPages)
        var screen = Self.importedScreen(children: children)
        storeImageMetadata(pictures, on: &screen)
        if let size = try viewportSize(device: deviceKey, selected: buffer.editorPair(patch, key: "selectedScreenSize")) {
            screen.set(.size, .size(size))
        }
        attachInputs(to: screen, cables: &cables)
        attachNavigation(to: screen, cables: &cables)
        let viewport = screen.value(.size)
        func sizeNestedScreens(_ layer: inout Layer, depth: Int) {
            if depth > 1, layer.isPage {
                layer.page = nil
                layer.set(.size, viewport)
                // Nested screens use ordinary view placement, just like their live X Offset cable.
                if let offset = layer.properties.removeValue(forKey: .pageOffsetX) {
                    layer.set(.position, .point(.init(x: offset.numberValue, y: 0)))
                }
                if let decorations = nestedPushLayers.removeValue(forKey: layer.id) {
                    layer.children.insert(contentsOf: decorations, at: 0)
                }
            }
            for index in layer.children.indices { sizeNestedScreens(&layer.children[index], depth: depth + 1) }
        }
        sizeNestedScreens(&screen, depth: 0)
        try expandOperators(cables: &cables)
        try connectSpatial(screen: screen, cables: &cables)
        try connectScroll(screen: screen, cables: &cables)
        try connectMedia(screen: screen, cables: &cables)
        try connectShapes(screen: screen, cables: &cables)
        try connectSignals(screen: screen, cables: &cables)
        connectPresentation(cables: &cables)
        connectGradient(cables: &cables)
        connectBackdropBlur(cables: &cables)
        try connectScene3D(cables: &cables)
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
        var colorComponents: [PortRef: PortRef] = [:]
        var jsonReaders: [JSONConversion: PortRef] = [:]
        var fontFaces: [PortRef: NodeID] = [:]
        for (fromPatch, fromPort, toPatch, toPort) in connections {
            let gradient = gradientCable(fromPatch, fromPort, toPatch, toPort)
            let output: PortRef?
            if let gradient {
                output = gradient.output
            } else if let route = routedOutputs[fromPatch]?[fromPort] {
                output = route
            } else if let from = nodes[fromPatch], let port = ports[fromPatch]?[fromPort] {
                output = PortRef(node: from.id, port: port)
            } else {
                output = nil
            }
            let target = gradient?.target ?? routedInputs[toPatch]?[toPort] ?? nodes[toPatch].flatMap { node in
                (ports[toPatch]?[toPort]).map { PortRef(node: node.id, port: $0) }
            }
            guard var output, let target,
                  let left = portTypes[output.node]?.output(output.port)?.type,
                  let right = portTypes[target.node]?.input(target.port)?.type else {
                warnings.append("A connection from patch \(fromPatch) to \(toPatch) could not be represented and was omitted. Ports: \(fromPort) → \(toPort).")
                continue
            }
            let firstAdapter = generated.count
            let origin = nodes[toPatch]?.position ?? .zero
            let sourcePort = patches[fromPatch]?.outputs.first { $0.id == fromPort }
            let targetPort = patches[toPatch]?.inputs.first { $0.id == toPort }
            let scaled = scaleTarget(toPatch, target: target)
            var scaleAxes: (x: PortRef, y: PortRef, z: PortRef)?
            if let face = fontFaceCable(output, left: left, target: target, toPatch: toPatch, at: origin,
                                        faces: &fontFaces, cables: &cables) {
                output = face
            } else if right == .json, nodes[fromPatch]?.kind == "origamiDrawing", sourcePort?.type == 13 {
                // The same published Drawing output feeds both PATH and UNSTRUCTURED inputs.
                output = .init(node: output.node, port: "structure")
            } else if left == .json, sourcePort?.isJSONValue == true,
                      let converted = jsonCable(output, as: right, target: targetPort, at: origin, readers: &jsonReaders, cables: &cables) {
                output = converted
            } else if left == .text, sourcePort?.type == 7, right == .bool {
                // Image IDs are asset names here. Only the invalid ID has an empty name.
                let length = PatchNode(kind: "textLength", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(length)
                cables.append(.init(from: output, to: .init(node: length.id, port: "text")))
                output = .init(node: length.id, port: "length")
            } else if left == .color, sourcePort?.type == 3, sourcePort?.subtype == 4, right == .number,
                      targetPort?.type == 0 || (targetPort?.type == 6 && target.port == "option" &&
                          (nodes[toPatch]?.kind == "origamiOptionPicker" || nodes[toPatch]?.kind == LayerGradient.pickerKind)) {
                // Legacy colors are VEC4, not GradientColor. Both scalar visitors read
                // X in the source profile; Option Picker applies floatToInteger itself.
                if let red = colorComponents[output] {
                    output = red
                } else {
                    var split = PatchNode(kind: "origamiColorToRGB", position: .init(x: origin.x - 288, y: origin.y))
                    if sourceProfile == .displayP3 { split.inputs["colorSpace"] = .text(OrigamiColorSpace.displayP3.rawValue) }
                    generated.append(split)
                    cables.append(.init(from: output, to: .init(node: split.id, port: "color")))
                    let red = PortRef(node: split.id, port: "red")
                    colorComponents[output] = red
                    output = red
                }
            } else if left == .text, sourcePort?.type == 11,
                      right == .bool || right == .number || (right == .size && targetPort?.type == 17) {
                // Resource identifiers and menu labels are also text in Tango, but
                // only a STRING output uses Origami's string conversion visitors.
                let cast: NodeID
                if let existing = textCasts[output] {
                    cast = existing
                } else {
                    let node = PatchNode(kind: "origamiTextCast", position: .init(x: origin.x - 288, y: origin.y))
                    generated.append(node)
                    cables.append(.init(from: output, to: .init(node: node.id, port: "text")))
                    textCasts[output] = node.id
                    cast = node.id
                }
                let port = right == .bool ? "enabled" : targetPort?.type == 6 ? "index" : "number"
                output = .init(node: cast, port: port)
            } else if left == .number, right == .text, nodes[toPatch]?.kind == "joinText", targetPort?.type == 11 {
                // String addition often appends “%” to a live measurement. Tango's
                // ordinary number display would round it to two decimal places.
                let format = PatchNode(kind: "origamiNumberToText", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(format)
                cables.append(.init(from: output, to: .init(node: format.id, port: "number")))
                output = .init(node: format.id, port: "text")
            } else if (nodes[toPatch]?.kind == "origamiWait" && target.port == "start") ||
                      (nodes[toPatch]?.kind == "restartPrototype" && target.port == "restart"),
                      left == .bool || left == .number {
                // Wait and Restart read the whole trigger loop. A rising edge adapter
                // would lose held rows when another row changes or appears.
                nodes[toPatch]?.valueType = left
            } else if right == .pulse, left == .bool || left == .number ||
                        (left == .point && sourcePort?.type == 1 && targetPort?.signalType == .pulse && nodes[toPatch]?.kind != "origamiWait") {
                if let edge = risingEdges[output] {
                    output = edge
                } else {
                    let pulse = PatchNode(kind: "origamiPulse", position: Point2(x: origin.x - 288, y: origin.y))
                    generated.append(pulse)
                    let state = left == .point ? pointState(output, at: pulse.position, cables: &cables) : output
                    cables.append(Connection(from: state, to: PortRef(node: pulse.id, port: "value")))
                    let edge = PortRef(node: pulse.id, port: "turnedOn")
                    risingEdges[output] = edge
                    output = edge
                }
            } else if left == .point, right == .text, target.port == LayerProperty.alignment.rawValue,
                      targetPort?.type == 1, targetPort?.subtype == 5,
                      let patch = patches[toPatch], let layer = layers[toPatch] {
                output = layoutAlignmentCable(output, patch: patch, id: toPatch, layer: layer, target: target,
                                              at: origin, cables: &cables)
            } else if scaled != nil, right == .number, left == .point || left == .size
                        || left == .array && (sourcePort?.type == 2 || sourcePort?.type == 3 || (patches[fromPatch]?.builtin == 7100 && sourcePort?.tag == 1003)) {
                let axes = scaleCable(output, vector: left == .array, at: origin, cables: &cables)
                output = axes.x
                scaleAxes = axes
            } else if right == .number, left == .point || left == .size {
                // Origami reads the first component at a scalar input, before arithmetic.
                let split = PatchNode(kind: "splitPoint", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(split)
                cables.append(Connection(from: output, to: .init(node: split.id, port: "point")))
                output = .init(node: split.id, port: "x")
            } else if left == .number, right == .color {
                let vector = PatchNode(kind: "makeColor", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(vector)
                for channel in ["red", "green", "blue", "alpha"] {
                    cables.append(.init(from: output, to: .init(node: vector.id, port: channel)))
                }
                output = .init(node: vector.id, port: "color")
            } else if left == .number, right == .array, targetPort?.type == 2, targetPort?.name != "Rotation" {
                // Origami broadcasts a scalar to XYZ, unlike a point or size whose Z is zero.
                let vector = PatchNode(kind: "vector3D", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(vector)
                for axis in ["x", "y", "z"] {
                    cables.append(.init(from: output, to: .init(node: vector.id, port: axis)))
                }
                output = .init(node: vector.id, port: "vector")
            } else if left == .number, right == .array, targetPort?.name == "Rotation" {
                let rotation = PatchNode(kind: "vector3D", position: .init(x: origin.x - 576, y: origin.y))
                generated.append(rotation)
                cables.append(.init(from: output, to: .init(node: rotation.id, port: "z")))
                output = .init(node: rotation.id, port: "vector")
            } else if (left == .point || left == .size) && right == .array && targetPort?.type == 2 {
                output = bridgeVector(output, to3D: true, at: origin, cables: &cables)
            } else if left == .array && (right == .point || right == .size) && sourcePort?.type == 2 {
                output = bridgeVector(output, to3D: false, at: origin, cables: &cables)
            } else if let converted = vectorBridge(output, source: sourcePort, target: targetPort, left: left, right: right,
                                                   at: origin, cables: &cables) {
                output = converted
            } else if left == .array && right == .number && (sourcePort?.isCornerRadius == true || target.port == "cornerRadius") {
                let bridge = PatchNode(kind: "origamiCornerRadii", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(bridge)
                cables.append(.init(from: output, to: .init(node: bridge.id, port: "value")))
                output = .init(node: bridge.id, port: "radius")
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
                      sourcePort?.type == 2 || (patches[fromPatch]?.builtin == 7100 && sourcePort?.tag == 1003) {
                // Scalar inputs read X from a 3D vector.
                let split = PatchNode(kind: "split3D", position: .init(x: origin.x - 288, y: origin.y))
                generated.append(split)
                cables.append(Connection(from: output, to: .init(node: split.id, port: "vector")))
                output = .init(node: split.id, port: "x")
            } else if !Value.canConnect(from: left, to: right) {
                warnings.append("A connection from patch \(fromPatch) to \(toPatch) requires \(left.rawValue) to \(right.rawValue) conversion and was omitted.")
                continue
            }
            // A conversion on a cable inside a repeated body must read that
            // copy's values, not the combined output of all copies.
            if generated.count > firstAdapter, let bodies = patches[fromPatch]?.bodies, !bodies.isEmpty {
                for index in firstAdapter..<generated.count { generated[index].origamiBodies = bodies }
            }
            cables.append(Connection(from: output, to: target))
            // A scalar broadcasts to all axes. Unset axes already follow X.
            if let scaled {
                for (property, axis) in [(LayerProperty.scaleY, scaleAxes?.y), (.scaleZ, scaleAxes?.z)] {
                    guard axis != nil || scaled.properties[property] != nil else { continue }
                    let port = property.rawValue
                    cables.append(Connection(from: axis ?? output, to: PortRef(node: target.node, port: port)))
                    for route in routes[toPatch] ?? [] {
                        cables.append(Connection(from: axis ?? output, to: PortRef(node: route, port: port)))
                    }
                }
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
        connectDimensionModes(cables: &cables)
        guard generated.count <= 30_000, cables.count <= 200_000 else { throw OrigamiImport.Error.invalidGraph }
        warnings.append("Origami and Tango use different layout and rendering models; verify imported positions, sizing, masks, fonts, and effects.")
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            nodes[id]?.origamiOrigin = source.origin
            if !source.bodies.isEmpty { nodes[id]?.origamiBodies = source.bodies }
        }
        try attachInputMetadata(portTypes)
        var ordered = patchOrder.compactMap { consumers.contains($0) ? nodes[$0] : nil }
        for id in patchOrder where !consumers.contains(id) {
            if let node = nodes[id] { ordered.append(node) }
        }
        ordered.append(contentsOf: generated)
        var graph = Graph(nodes: ordered, connections: cables)
        graph.origamiFeedback = true
        if graph.connections.count != cables.count {
            warnings.append("\(cables.count - graph.connections.count) connections were replaced because more than one cable reached the same input.")
        }
        graph.comments = comments
        var document = PaperModel.Document(screen: screen, graph: graph)
        var unplaced = Set(layers.compactMap { id, layer in patches[id]?.position == nil ? layer.id : nil })
        // A Visual Effect's body views were placed beside its own.
        for (id, parts) in visualEffectParts where patches[id]?.position == nil {
            unplaced.insert(parts.blur)
            unplaced.insert(parts.fill)
        }
        document.arrangeViews(of: unplaced, measure: PatchRegistry.standard.height)
        return document
    }


    /// Follow the same destination as a cable, including settings moved to a separate
    /// patch. Never infer a destination from a label, position or outgoing cable.
    private mutating func attachInputMetadata(_ types: [NodeID: NodePorts]) throws {
        var options: [NodeID: [String: [String]]] = [:]
        var limits: [NodeID: [String: PortLimits]] = [:]
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            for port in source.inputs where port.limitInfo != nil || (port.enumPort != nil && !source.isScript) {
                let target = routedInputs[id]?[port.id] ?? nodes[id].flatMap { node in
                    ports[id]?[port.id].map { PortRef(node: node.id, port: $0) }
                }
                guard let target, let input = types[target.node]?.input(target.port), input.type == .number else { continue }
                // A Pop Switch selector starts with stock choices, but the file can name them itself.
                if let table = port.enumPort, !source.isScript,
                   input.options.isEmpty || (source.prototype == "origami.PopSwitch" && port.name == "Gesture") {
                    let labels = try buffer.enumOptions(table, budget: &enumBudget)
                    if !labels.isEmpty { options[target.node, default: [:]][target.port] = labels }
                }
                if let info = port.limitInfo, input.limits == nil, let bounds = try buffer.inputLimits(info) {
                    limits[target.node, default: [:]][target.port] = bounds
                }
            }
        }
        guard !options.isEmpty || !limits.isEmpty else { return }
        for id in patchOrder {
            guard let node = nodes[id], node.kind != PatchKind.view else { continue }
            if let labels = options[node.id] { nodes[id]?.origamiInputOptions = labels }
            if let bounds = limits[node.id] { nodes[id]?.origamiInputLimits = bounds }
        }
        for index in generated.indices where generated[index].kind != PatchKind.view {
            let id = generated[index].id
            if let labels = options[id] { generated[index].origamiInputOptions = labels }
            if let bounds = limits[id] { generated[index].origamiInputLimits = bounds }
        }
    }

    /// Visual Effect inputs that connectPresentation wires to the materialTint patch rather
    /// than to a layer property.
    static let visualEffectInputNames: Set<String> = ["material", "fade", "appearance"]

    /// Particle inputs whose values are passed to the generated particle settings patch
    /// rather than to a layer property, so the generic layer-property warning stays quiet.
    static let particleInputNames: Set<String> = [
        "birthrate", "lifetime", "velocity", "velocity variance", "angle", "angle range",
        "acceleration", "size range", "size delta", "color start", "color end",
        "random seed", "scale", "blend mode",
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
            let allowed = OrigamiInterfaceOrientation.allCases.filter { input(UInt64(102 + $0.rawValue))?.boolValue ?? ($0 != .upsideDown) }
            // The orientation the running patch starts in, so playback opens at this size.
            let settings = OrigamiInterfaceOrientation.Settings(start: start, allowed: Set(allowed))
            initial = settings.initial.isLandscape ? landscape : portrait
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
            let name = ScreenPrototype(rawValue: source.prototype)?.outputName(port.tag) ?? port.name
            switch name.lowercased().filter({ $0.isLetter || $0.isNumber }) {
            case "previousscreenscale" where source.prototype == "material.Screen": return "previousScreenScale"
            case "progress": return "progress"
            case "presented": return "showing"
            case "xoffset": return "xOffset"
            default: return nil
            }
        }
        var nestedViewport: NodeID?
        for id in patchOrder {
            guard let layer = layers[id], layer.isPage, let source = patches[id],
                  let node = nodes[id] else { continue }
            let origin = node.position
            let used = connected[id] ?? []
            if !pages.contains(layer.id) {
                guard ScreenPrototype(rawValue: source.prototype) != nil else { continue }
                // Nested screens are ordinary views in their parent's layout, not entries
                // on the device's navigation stack.
                if nestedViewport == nil {
                    let size = PatchNode(kind: "layerSize", position: .init(x: origin.x - 1344, y: origin.y), layerID: screen.id)
                    generated.append(size)
                    nestedViewport = size.id
                }
                if let nestedViewport {
                    let outputs = attachNestedScreen(id, source: source, view: node, layer: layer,
                                                     viewport: nestedViewport, used: used, cables: &cables)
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
            var usesBack = false
            for port in source.inputs where port.name == "Present" || port.name == "Dismiss" {
                guard used.contains(port.id) else { continue }
                let present = port.name == "Present"
                if !present { usesBack = true }
                routedInputs[id, default: [:]][port.id] = .init(node: present ? show.id : back.id, port: "go")
            }
            // A cabled Start State is read as the prototype starts (ios.Screen and
            // desktop.Screen: And with When Prototype Starts into the Switch's Flip), and by
            // material.Screen until either of its switches is pulsed.
            if let start = source.inputs.first(where: { $0.name == "Start State" }), used.contains(start.id) {
                routedInputs[id, default: [:]][start.id] = .init(node: show.id, port: "startsPresented")
            }
            // The body's Option Pickers read Transition every frame, including mid-move.
            // Material also uses it for Previous Screen Scale and the Push Background.
            var liveTransition: PortRef?
            if source.prototype != "desktop.Screen",
               let transition = source.inputs.first(where: { $0.name == "Transition" }), used.contains(transition.id) {
                let material = source.prototype == "material.Screen"
                let index = PatchNode(kind: "value", position: .init(x: origin.x - 1008, y: origin.y - 216),
                                      name: "\(layer.name) Transition",
                                      inputs: ["value": setting("Transition", on: id)?.coerced(to: .number) ?? .number(material ? 1 : 0)],
                                      valueType: .number)
                let styles: [Navigation.Style] = material ? [.modal, .push, .replace] : [.push, .modal, .replace]
                var picker = PatchNode(kind: "origamiOptionPicker", position: .init(x: origin.x - 672, y: origin.y - 216),
                                       name: "\(layer.name) Style", valueType: .text)
                picker.inputCount = styles.count
                for (slot, choice) in styles.enumerated() { picker.inputs["value\(slot)"] = .text(choice.rawValue) }
                generated += [index, picker]
                let value = PortRef(node: index.id, port: "value")
                cables.append(Connection(from: value, to: .init(node: picker.id, port: "option")))
                cables.append(Connection(from: .init(node: picker.id, port: "value"), to: .init(node: show.id, port: "style")))
                routedInputs[id, default: [:]][transition.id] = .init(node: index.id, port: "value")
                liveTransition = value
            }
            /// What a transition patch reaches under each Transition, live when it is cabled.
            func transitionEnd(_ node: PatchNode, push: Double, other: Double) {
                guard let liveTransition else { return }
                var picker = PatchNode(kind: "origamiOptionPicker", position: .init(x: node.position.x - 336, y: node.position.y),
                                       name: "\(node.name ?? "") End", valueType: .number)
                picker.inputCount = 3
                // material.Screen's Transition: 0 Modal, 1 Push, 2 None.
                for (slot, end) in [other, push, other].enumerated() { picker.inputs["value\(slot)"] = .number(end) }
                generated.append(picker)
                cables.append(Connection(from: liveTransition, to: .init(node: picker.id, port: "option")))
                cables.append(Connection(from: .init(node: picker.id, port: "value"), to: .init(node: node.id, port: "end")))
            }
            for port in source.outputs {
                guard let name = screenOutput(port, from: source) else { continue }
                if name == "previousScreenScale" {
                    let scale = PatchNode(kind: "transition",
                                          position: .init(x: origin.x - 672, y: origin.y + 72),
                                          name: "Previous Screen Scale",
                                          inputs: ["start": .number(1), "end": .number(style == .push ? 0.85 : 1)],
                                          valueType: .number)
                    generated.append(scale)
                    transitionEnd(scale, push: 0.85, other: 1)
                    cables.append(Connection(from: .init(node: show.id, port: "progress"),
                                             to: .init(node: scale.id, port: "progress")))
                    routedOutputs[id, default: [:]][port.id] = .init(node: scale.id, port: "value")
                } else {
                    routedOutputs[id, default: [:]][port.id] = .init(node: show.id, port: name)
                }
            }
            if let edge = source.inputs.first(where: { $0.name == "Edge Swipe" }) {
                if used.contains(edge.id) {
                    routedInputs[id, default: [:]][edge.id] = .init(node: show.id, port: "edgeSwipe")
                } else {
                    show.inputs["edgeSwipe"] = .bool(setting("Edge Swipe", on: id)?.boolValue ?? true)
                }
            }
            if usesBack { show.origamiDismiss = back.id }
            generated.append(show)
            if usesBack { generated.append(back) }
            if let pushBackground = screenContainerViews[id]?.pushBackground {
                let backdrop = PatchNode(kind: "transition",
                                         position: .init(x: origin.x - 672, y: origin.y - 72),
                                         name: "Push Background",
                                         inputs: ["start": .number(0), "end": .number(style == .push ? 0.8 : 0)],
                                         valueType: .number)
                generated.append(backdrop)
                transitionEnd(backdrop, push: 0.8, other: 0)
                cables.append(Connection(from: .init(node: show.id, port: "progress"),
                                         to: .init(node: backdrop.id, port: "progress")))
                cables.append(Connection(from: .init(node: backdrop.id, port: "value"),
                                         to: .init(node: pushBackground, port: LayerProperty.opacity.rawValue)))
            }
        }
    }

    private mutating func attachNestedScreen(
        _ id: UInt64, source: SourcePatch, view: PatchNode, layer: Layer,
        viewport: NodeID, used: Set<UInt64>, cables: inout [Connection]
    ) -> [String: PortRef] {
        let origin = view.position
        func patch(_ kind: String, _ label: String, _ column: Int, _ row: Int,
                   _ type: PortType? = nil, inputs: [String: Value] = [:], output: String = "value") -> PortRef {
            var node = PatchNode(kind: kind, position: .init(x: origin.x - Double(column) * 336, y: origin.y + Double(row) * 252),
                                 name: "\(layer.name) \(label)", inputs: inputs, valueType: type)
            if kind == "origamiOptionPicker" { node.inputCount = 3 }
            generated.append(node)
            return .init(node: node.id, port: output)
        }
        func wire(_ output: PortRef, _ target: PortRef, _ input: String) {
            cables.append(.init(from: output, to: .init(node: target.node, port: input)))
        }
        func route(_ name: String, _ target: PortRef, _ input: String) {
            if let port = source.inputs.first(where: { $0.name == name }) {
                routedInputs[id, default: [:]][port.id] = .init(node: target.node, port: input)
            }
        }
        let start = setting("Start State", on: id)?.boolValue ?? false
        let content = screenContainerViews[id]?.sublayer ?? view.id
        cables.append(.init(from: .init(node: viewport, port: "size"), to: .init(node: view.id, port: LayerProperty.size.rawValue)))
        if source.prototype != "ios.Screen" {
            // Enable gates the group, never its presentation state.
            if let enable = source.inputs.first(where: { $0.name == "Enable" }) {
                routedInputs[id, default: [:]][enable.id] = .init(node: view.id, port: LayerProperty.visible.rawValue)
            }
        }
        // Nested screens never enter Navigation, so the graph owns their Push layers.
        func decoration(_ name: String, row: Int) -> (Layer, PortRef) {
            var part = Layer(name: name, kind: .view)
            part.origamiTransform = true
            part.set(.absolute, .bool(true))
            part.set(.clips, .bool(true))
            part.set(.heightMode, .text("Grow"))
            let node = PatchNode.view(of: part.id, position: .init(x: origin.x - 336, y: origin.y + Double(row) * 252))
            generated.append(node)
            return (part, .init(node: node.id, port: "opacity"))
        }
        func backdrop() -> (Layer, PortRef) {
            let (layer, port) = decoration("Push Background", row: 4)
            var part = layer
            part.set(.widthMode, .text("Grow"))
            part.set(.fill, .color(.black))
            part.set(.opacity, .number(ImportedPush.backdropAlpha))
            return (part, port)
        }
        func pushGradient() -> (Layer, PortRef) {
            let (layer, port) = decoration("Push Gradient", row: 5)
            var shadow = layer
            shadow.set(.size, .size(.init(width: ImportedPush.edgeWidth, height: 0)))
            shadow.set(.position, .point(.init(x: -ImportedPush.edgeWidth, y: 0)))
            shadow.set(.opacity, .number(0))
            shadow.set(.gradient, LayerGradient.origamiFill(
                type: 0, start: .init(x: 1, y: 0.5), end: .init(x: 0, y: 0.5),
                startColor: ColorValue(white: 0, alpha: ImportedPush.edgeAlpha), endColor: .clear
            ).value)
            return (shadow, port)
        }
        let showing, amount, drawn: PortRef
        if source.prototype != "ios.Screen" || source.inputs.contains(where: {
            used.contains($0.id) && ["Present", "Dismiss", "Start State", "Transition"].contains($0.name)
        }) {
            let present = patch("value", "Present", 9, 2, .pulse)
            let dismiss = patch("value", "Dismiss", 9, 3, .pulse)
            route("Present", present, "value")
            route("Dismiss", dismiss, "value")

            if source.prototype == "material.Screen" {
                // The stock body selects between two oppositely wired switches, then
                // reverses *after* animation for Start Presented. A live Start State
                // can therefore change the in-flight values, not just the target.
                let initial = patch("value", "Start State", 9, 1, .bool, inputs: ["value": .bool(start)])
                route("Start State", initial, "value")
                let regular = patch("origamiSwitch", "Present First", 8, 2, output: "on")
                let inverted = patch("origamiSwitch", "Dismiss First", 8, 3, output: "on")
                wire(present, regular, "turnOn")
                wire(dismiss, regular, "turnOff")
                wire(dismiss, inverted, "turnOn")
                wire(present, inverted, "turnOff")
                let state = patch("if", "State", 7, 2, .bool)
                wire(initial, state, "condition")
                wire(inverted, state, "then")
                wire(regular, state, "else")
                func progress(_ raw: PortRef, _ label: String, _ column: Int, _ row: Int, _ type: PortType = .number) -> PortRef {
                    let reversed = patch("origamiReverseProgress", "Reverse \(label)", column + 1, row,
                                         output: "progress")
                    let selected = patch("if", label, column, row, type)
                    wire(raw, reversed, "progress")
                    wire(initial, selected, "condition")
                    wire(reversed, selected, "then")
                    wire(raw, selected, "else")
                    return selected
                }
                showing = progress(state, "Presented", 5, 2, .bool)
                let curve = patch("if", "Curve", 5, 0, .number, inputs: ["then": .number(8), "else": .number(7)])
                let duration = patch("if", "Duration", 5, 1, .number, inputs: ["then": .number(0.4), "else": .number(0.25)])
                wire(showing, curve, "condition")
                wire(showing, duration, "condition")
                let classic = patch("origamiClassicAnimation", "Modal", 4, 1, .number)
                wire(state, classic, "value")
                wire(curve, classic, "curve")
                wire(duration, classic, "duration")
                let modal = progress(classic, "Modal Progress", 2, 1)
                let spring = patch("origamiPopAnimation", "Push", 6, 3, .number,
                                   inputs: ["bounciness": .number(1), "speed": .number(20)])
                let delay = patch("origamiDelay", "Push Delay", 5, 3, .number, inputs: ["duration": .number(0.1)])
                wire(state, spring, "value")
                wire(spring, delay, "value")
                let push = progress(delay, "Push Progress", 3, 3)

                let style = patch("value", "Transition", 6, -1, .number,
                                  inputs: ["value": setting("Transition", on: id)?.coerced(to: .number) ?? .number(1)])
                route("Transition", style, "value")
                func picker(_ label: String, _ column: Int, _ row: Int, _ type: PortType = .number,
                            inputs: [String: Value] = [:]) -> PortRef {
                    let choice = patch("origamiOptionPicker", label, column, row, type, inputs: inputs)
                    wire(style, choice, "option")
                    return choice
                }
                amount = picker("Progress", 1, 2)
                wire(modal, amount, "value0")
                wire(push, amount, "value1")
                wire(showing, amount, "value2")
                let axis = picker("Travel", 3, -1, .point, inputs: ["value0": .point(.init(x: 0, y: 100)), "value2": .point(.zero)])
                let span = patch("makePoint", "Push Start", 4, -1, output: "point")
                wire(.init(node: viewport, port: "width"), span, "x")
                wire(span, axis, "value1")
                let position = patch("transition", "Position", 2, -1, .point, inputs: ["end": .point(.zero)])
                wire(axis, position, "start")
                wire(amount, position, "progress")
                let opacity = picker("Opacity", 2, 0, inputs: ["value1": .number(1), "value2": .number(1)])
                wire(modal, opacity, "value0")
                cables.append(.init(from: position, to: .init(node: content, port: LayerProperty.position.rawValue)))
                cables.append(.init(from: opacity, to: .init(node: content, port: LayerProperty.opacity.rawValue)))
                cables.append(.init(from: amount, to: .init(node: content, port: LayerProperty.visible.rawValue)))

                let dim = picker("Push Amount", 2, 3, inputs: ["value0": .number(0), "value2": .number(0)])
                wire(push, dim, "value1")
                let scale = patch("transition", "Previous Screen Scale", 1, 3, .number,
                                  inputs: ["start": .number(1), "end": .number(0.85)])
                wire(dim, scale, "progress")
                if let background = screenContainerViews[id]?.pushBackground {
                    let backdrop = patch("transition", "Push Background", 1, 4, .number,
                                         inputs: ["start": .number(0), "end": .number(0.8)])
                    wire(dim, backdrop, "progress")
                    cables.append(.init(from: backdrop, to: .init(node: background, port: LayerProperty.opacity.rawValue)))
                }
                return ["showing": showing, "progress": amount, "previousScreenScale": scale]
            }

            // iOS and desktop: Flip samples Start State only on the first frame, before either pulse.
            let begins = patch("startPulse", "Start", 11, 1, output: "pulse")
            let initial = patch("and", "Start State", 10, 1, inputs: ["b": .bool(start)], output: "result")
            let flip = patch("origamiPulse", "Start Presented", 9, 1, output: "turnedOn")
            route("Start State", initial, "b")
            wire(begins, initial, "a")
            wire(initial, flip, "value")

            if source.prototype == "desktop.Screen" {
                showing = patch("origamiSwitch", "Presented", 8, 1, output: "on")
                wire(flip, showing, "flip")
                wire(present, showing, "turnOn")
                wire(dismiss, showing, "turnOff")
                // Desktop keeps its layout slot and clips the dismissed placeholder
                // one device height below it instead of disabling the outer group.
                amount = patch("value", "Progress", 7, 1, .number)
                wire(showing, amount, "value")
                let y = patch("if", "Position Y", 7, 2, .number, inputs: ["then": .number(0)])
                wire(showing, y, "condition")
                wire(.init(node: viewport, port: "height"), y, "else")
                cables.append(.init(from: y, to: .init(node: content, port: "y")))
                return ["showing": showing, "progress": amount]
            }

            // Both springs run even when unselected. A live Transition selects their
            // current positions, not a fresh animation starting at the last output.
            let style = patch("value", "Transition", 6, -1, .number,
                              inputs: ["value": setting("Transition", on: id)?.coerced(to: .number) ?? .number(0)])
            route("Transition", style, "value")

            // The Presented Switch and ios.EdgeSwipe are one patch: Will Dismiss turns
            // Presented off a frame later, and Presented enables the swipe. Its Enable is
            // Transition Push with Edge Swipe on, cabled or stored.
            let swipe = patch("origamiScreenEdgeSwipe", "Presented", 8, 1, output: "presented")
            showing = swipe
            wire(flip, swipe, "flip")
            wire(present, swipe, "present")
            wire(dismiss, swipe, "dismiss")
            let pushStyle = patch("not", "Push Transition", 10, -1, output: "result")
            wire(style, pushStyle, "value")
            let swipes = patch("and", "Edge Swipe", 9, -1,
                               inputs: ["b": .bool(setting("Edge Swipe", on: id)?.boolValue ?? true)], output: "result")
            wire(pushStyle, swipes, "a")
            route("Edge Swipe", swipes, "b")
            wire(swipes, swipe, "enabled")
            wire(.init(node: viewport, port: "width"), swipe, "width")
            // Container touch: the content's Interaction, enabled by Present and disabled by Dismiss.
            let interactive = patch("origamiSwitch", "Interaction Enable", 10, 7, output: "on")
            wire(present, interactive, "turnOn")
            wire(dismiss, interactive, "turnOff")
            var touch = PatchNode(kind: PatchKind.interaction, position: .init(x: origin.x - 9 * 336, y: origin.y + 7 * 252),
                                  name: "\(layer.name) Interaction", layerID: screenContainers[id]?.sublayer.id ?? layer.id)
            touch.origamiInteraction = true
            touch.observesDescendantTouches = true
            generated.append(touch)
            cables.append(.init(from: interactive, to: .init(node: touch.id, port: "enabled")))
            wire(.init(node: touch.id, port: "down"), swipe, "touch")
            // ios.EdgeSwipeDetection's Mouse: the first finger, else the left button.
            let mouse = patch("origamiMouse", "Mouse", 11, 8, output: "position")
            let finger = patch("origamiSingleTouch", "First Touch", 11, 9, output: "down")
            let down = patch("or", "Pointer Down", 10, 9, output: "result")
            wire(finger, down, "a")
            wire(.init(node: mouse.node, port: "left"), down, "b")
            let pointer = patch("splitPoint", "Pointer", 10, 8, output: "x")
            wire(mouse, pointer, "point")
            wire(down, swipe, "pointerDown")
            wire(pointer, swipe, "pointerX")

            let speed = patch("if", "Modal Speed", 7, 1, .number, inputs: ["then": .number(10), "else": .number(11.5)])
            let push = patch("origamiPopAnimation", "Push", 6, 2, .number, inputs: ["bounciness": .number(0), "speed": .number(10)])
            let modal = patch("origamiPopAnimation", "Modal", 6, 1, .number, inputs: ["bounciness": .number(0)])
            wire(showing, speed, "condition")
            wire(speed, modal, "speed")
            wire(showing, push, "value")
            wire(showing, modal, "value")
            // Dismissed by Dragging: Push Progress is Dragging Progress from the second
            // dragged frame until the next Present or Dismiss.
            let started = patch("origamiPulse", "Drag Started", 7, 7, output: "turnedOn")
            wire(.init(node: swipe.node, port: "dragging"), started, "value")
            let either = patch("eitherPulse", "Present or Dismiss", 7, 8, output: "pulse")
            wire(present, either, "a")
            wire(dismiss, either, "b")
            let dragged = patch("origamiSwitch", "Dismissed by Dragging", 6, 7, output: "on")
            wire(started, dragged, "turnOn")
            wire(either, dragged, "turnOff")
            let pushProgress = patch("origamiOptionPicker", "Push Progress", 5, 7, .number)
            wire(dragged, pushProgress, "option")
            wire(push, pushProgress, "value0")
            wire(.init(node: swipe.node, port: "progress"), pushProgress, "value1")
            // Presented and not dragged away: the arrival's longer travel and the shadow fading in.
            let held = patch("not", "Not Dragged", 5, 8, output: "result")
            wire(dragged, held, "value")
            let presenting = patch("and", "Presenting", 4, 8, output: "result")
            wire(showing, presenting, "a")
            wire(held, presenting, "b")
            amount = patch("origamiOptionPicker", "Progress", 5, 1, .number)
            wire(style, amount, "option")
            wire(pushProgress, amount, "value0")
            wire(modal, amount, "value1")
            wire(showing, amount, "value2")

            // The outer group stays put. Its placeholder slides from 140% of the
            // device extent on arrival, or towards 100% on dismissal.
            let distance = patch("if", "Travel", 7, -2, .number, inputs: ["then": .number(1.4), "else": .number(1)])
            wire(showing, distance, "condition")
            let pushDistance = patch("if", "Push Travel", 7, -3, .number, inputs: ["then": .number(1.4), "else": .number(1)])
            wire(presenting, pushDistance, "condition")
            let axis = patch("origamiOptionPicker", "Travel Axis", 4, -2, .point, inputs: ["value2": .point(.zero)])
            wire(style, axis, "option")
            for (index, dimension) in ["width", "height"].enumerated() {
                let span = patch("multiply", dimension, 6, -2 - index, .number, output: "result")
                let point = patch("makePoint", index == 0 ? "Push Start" : "Modal Start", 5, -2 - index, output: "point")
                wire(.init(node: viewport, port: dimension), span, "a")
                wire(index == 0 ? pushDistance : distance, span, "b")
                wire(span, point, index == 0 ? "x" : "y")
                wire(point, axis, "value\(index)")
            }
            let slide = patch("transition", "Position", 3, -2, .point, inputs: ["end": .point(.zero)])
            wire(axis, slide, "start")
            wire(amount, slide, "progress")
            cables.append(.init(from: slide, to: .init(node: content, port: LayerProperty.position.rawValue)))

            let (background, dim) = backdrop()
            let (shadow, edge) = pushGradient()
            nestedPushLayers[layer.id] = [background, shadow]
            let easing = patch("origamiCurve", "Push Easing", 6, 4, inputs: ["curve": .number(2)], output: "progress")
            wire(pushProgress, easing, "progress")
            let dimming = patch("transition", "Dimming", 5, 4, .number, inputs: ["end": .number(ImportedPush.backdropAlpha)])
            wire(easing, dimming, "progress")
            let reverse = patch("origamiReverseProgress", "Reverse Shadow", 5, 5, output: "progress")
            wire(easing, reverse, "progress")
            let fade = patch("if", "Shadow", 4, 5, .number)
            wire(presenting, fade, "condition")
            wire(reverse, fade, "then")
            wire(easing, fade, "else")
            for (index, pair) in [(dimming, dim), (fade, edge)].enumerated() {
                let select = patch("origamiOptionPicker", "Push Opacity", 3, 4 + index, .number,
                                   inputs: ["value1": .number(0), "value2": .number(0)])
                wire(style, select, "option")
                wire(pair.0, select, "value0")
                wire(select, pair.1, "opacity")
            }
            let position = patch("splitPoint", "Content Offset", 3, 6, output: "x")
            wire(slide, position, "point")
            let left = patch("subtract", "Shadow Offset", 2, 6, .number,
                             inputs: ["b": .number(ImportedPush.edgeWidth)], output: "result")
            wire(position, left, "a")
            wire(left, edge, "x")

            // The body's second switch latches on a presentation or dismissal,
            // then clears on the rising edge of Push Progress < 0.001, even for Modal.
            let command = patch("or", "Command", 8, 3, output: "result")
            let active = patch("or", "Active", 7, 3, output: "result")
            let wake = patch("origamiPulse", "Wake", 6, 3, output: "turnedOn")
            let below = patch("less", "Below Threshold", 5, 2, inputs: ["b": .number(0.001)], output: "result")
            let sleep = patch("origamiPulse", "Hide", 4, 2, output: "turnedOn")
            let gate = patch("origamiSwitch", "Drawing", 3, 2, output: "on")
            wire(present, command, "a")
            wire(dismiss, command, "b")
            wire(command, active, "a")
            wire(showing, active, "b")
            wire(active, wake, "value")
            wire(pushProgress, below, "a")
            wire(below, sleep, "value")
            wire(wake, gate, "turnOn")
            wire(sleep, gate, "turnOff")
            drawn = patch("and", "In View", 2, 2, output: "result")
            wire(gate, drawn, "a")
            wire(amount, drawn, "b")
        } else {
            showing = patch("value", "Presented", 4, 1, .bool, inputs: ["value": .bool(start)])
            amount = patch("value", "Progress", 3, 1, .number)
            wire(showing, amount, "value")
            drawn = showing
            if (setting("Transition", on: id)?.numberValue ?? 0) == 0 {
                // Even at zero opacity the edge separates the two clips in Core Animation.
                nestedPushLayers[layer.id] = [backdrop().0, pushGradient().0]
            }
        }

        let width = patch("multiply", "Presented Width", 3, -1, .number, output: "result")
        let offset = patch("multiply", "X Offset", 2, -1, .number, inputs: ["b": .number(-Navigation.parallax)], output: "result")
        wire(amount, width, "a")
        wire(.init(node: viewport, port: "width"), width, "b")
        wire(width, offset, "a")
        let visible = patch("and", "Visible", 2, 1, inputs: ["b": layer.value(.visible)], output: "result")
        wire(drawn, visible, "a")
        route("Enable", visible, "b")
        route("X Offset", .init(node: view.id, port: "x"), "x")
        cables.append(.init(from: visible, to: .init(node: view.id, port: LayerProperty.visible.rawValue)))
        return ["showing": showing, "progress": amount, "xOffset": offset]
    }

    // Origami's operators can have more operands than Tango's binary patches.
    mutating func expandOperators(cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id], source.inputs.count > 2, let node = nodes[id],
                  ["add", "subtract", "multiply", "divide", "mod", "min", "max", "and", "or", "joinText"].contains(node.kind),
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

    /// A Screen's generated content view can be a Scroll viewport too.
    func layerViews() -> [LayerID: NodeID] {
        var views: [LayerID: NodeID] = [:]
        for (id, layer) in layers { views[layer.id] = nodes[id]?.id }
        for (id, container) in screenContainers { views[container.sublayer.id] = screenContainerViews[id]?.sublayer }
        return views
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
        let views = layerViews()
        var switchInputs: PopSwitchWiring.Global?
        for id in patchOrder {
            guard let source = patches[id], var node = nodes[id] else { continue }
            if source.builtin == 5002, let size = source.outputs.first(where: { $0.name == "Screen Size" }) {
                let viewport = PatchNode(kind: "layerSize", position: .init(x: node.position.x, y: node.position.y + 252), layerID: screen.id)
                generated.append(viewport)
                routedOutputs[id, default: [:]][size.id] = .init(node: viewport.id, port: "size")
            }
            // The definition decides whether a loop repeats the view or passes into its body.
            // A component without a layer of its own has Component Inputs only where its
            // inputs choose their loop behavior: they say how many copies of the body run.
            if let root = source.componentRoot, layers[root] != nil || source.loopBoundary {
                // Repeat before clamping or converting to Index. Published outputs
                // read the converted value, not the raw Component Input.
                var input = node
                if source.valueBounds != nil || node.kind == "origamiValueIndex" {
                    input = PatchNode(kind: PatchKind.componentInput, position: .init(x: node.position.x - 288, y: node.position.y),
                                      name: node.name, valueType: .number)
                    input.inputs["value"] = node.inputs.removeValue(forKey: "value")
                    cables.append(.init(from: .init(node: input.id, port: "value"), to: .init(node: node.id, port: "value")))
                    for port in source.inputs where ports[id]?[port.id] == "value" {
                        routedInputs[id, default: [:]][port.id] = .init(node: input.id, port: "value")
                    }
                }
                input.kind = PatchKind.componentInput
                input.inputs["loops"] = .text(source.repeatsComponent ? PatchKind.repeatComponent : PatchKind.passLoopInside)
                input.layerID = layers[root]?.id
                if !source.bodies.isEmpty { input.origamiBodies = source.bodies }
                if input.id != node.id { generated.append(input) }
                nodes[id] = input.id == node.id ? input : node
                continue
            }
            if node.kind == "origamiPopSwitch" {
                let global = switchInputs ?? PopSwitchWiring.Global(at: node.position, screen: screen.id,
                                                                   nodes: &generated, cables: &cables)
                switchInputs = global
                let target = source.inputs.first { $0.name == "Layer" }
                let reference = target.flatMap { targets[$0.id] ?? (valueTables[$0.id] == nil ? 0 : nil) }
                let layer = reference.flatMap { $0 == 0 ? screen.id : layers[$0]?.id }
                let enable = source.inputs.first { $0.name == "Enable" }
                let enabled = enable == nil ? nil : node.inputs.removeValue(forKey: "enabled")
                let raw = setting("Gesture", on: id)?.numberValue ?? 1
                let gesture = raw.isFinite ? min(max(raw.rounded(.towardZero).whole, 0), PopSwitchWiring.gestures.count - 1) : 1
                let inputs = PopSwitchWiring.attach(to: node, global: global, layer: layer, gesture: gesture,
                                                    enabled: enabled, nodes: &generated, cables: &cables)
                if let target {
                    routedInputs[id, default: [:]][target.id] = .init(node: inputs.interaction, port: OrigamiLayerTarget.port)
                    if layer == nil, !connections.contains(where: { $0.2 == id && $0.3 == target.id }) {
                        warnings.append("“\(source.name)” has no gesture target. Swipe gestures are unbound.")
                    }
                }
                if let enable {
                    routedInputs[id, default: [:]][enable.id] = .init(node: inputs.interaction, port: "enabled")
                    nodes[id] = node
                }
                if let mode = source.inputs.first(where: { $0.name == "Gesture" }) {
                    routedInputs[id, default: [:]][mode.id] = .init(node: inputs.selector, port: "value")
                }
                continue
            }
            if node.kind == "origamiHover" {
                // The stored reference is the attachment, not a second literal overriding it.
                let input = source.inputs.first { $0.tag == 100 || ($0.tag == 0 && $0.name.lowercased() == "layer") }
                if let input { ports[id, default: [:]][input.id] = OrigamiLayerTarget.port }
                let wired = input.map { port in connections.contains { $0.2 == id && $0.3 == port.id } } ?? false
                let stored = input.flatMap { targets[$0.id] ?? (valueTables[$0.id] == nil ? 0 : nil) }
                if let stored, stored != 0 {
                    node.layerID = layers[stored]?.id
                } else if stored == 0, !wired {
                    node.layerID = screen.id
                }
                if node.layerID == nil, !wired || stored != 0 {
                    node.inputs[OrigamiLayerTarget.port] = .text("missing")
                    warnings.append("“\(source.name)” has no matching view. Hover is unbound and keeps its cables.")
                }
                nodes[id] = node
                continue
            }
            guard [7100, 7500, 7502].contains(source.builtin) || source.prototype == "origami.Drag" else { continue }
            let scroll = source.builtin == 7502
            let input = source.prototype == "origami.Drag"
                ? source.inputs.first { $0.dragInput == "layer" }
                : source.inputs.first { $0.tag == 100 || ($0.tag == 0 && $0.name == (scroll ? "Content Layer" : "Layer")) }
            let reference = input.flatMap { port -> UInt64? in
                if let target = targets[port.id] { return target }
                // An unwritten Layer defaults to the same empty path as IDInvalid.
                return (node.origamiInteraction == true || source.builtin == 7100) && valueTables[port.id] == nil ? 0 : nil
            }
            if node.kind == PatchKind.interaction { node.observesDescendantTouches = true }
            // A cable into Layer (a wireless Receiver, a Value or another Layer Info's Parent)
            // names the layer every frame, so the patch keeps that cable rather than the empty
            // default standing for the whole screen. A layer the file also stores for the port,
            // as a component's published input carries it, stays attached for editing. A
            // Scroll's Content Layer works the same way: the Scroll measures the layer it
            // names, and its parent, each frame (ScrollPatch.cpp `layerPatchIndexPathFromLoop`).
            if let input, source.builtin == 7100 || scroll || node.origamiInteraction == true,
               connections.contains(where: { $0.2 == id && $0.3 == input.id }) {
                ports[id, default: [:]][input.id] = OrigamiLayerTarget.port
                node.layerID = targets[input.id].flatMap { $0 == 0 ? nil : layers[$0]?.id }
                // A cabled Scroll has no static geometry cables. On disconnect it
                // still measures the saved content and its parent from the layout.
                if scroll { node.inputs[OrigamiLayerTarget.port] = .text(node.layerID?.uuidString ?? "") }
                nodes[id] = node
                continue
            }
            guard let target = reference,
                  let layer = target == 0 ? screen.id : layers[target]?.id else {
                // A dangling ID observes nothing. Keep the reader and its outgoing cables.
                if scroll {
                    node.inputs[OrigamiLayerTarget.port] = .text("missing")
                    nodes[id] = node
                    warnings.append("“\(source.name)” has no matching content view. Scroll is unbound and keeps its cables.")
                    continue
                }
                if source.builtin == 7100 {
                    warnings.append("“\(source.name)” has no matching view. Layer Info is unbound and keeps its cables.")
                    continue
                }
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
                guard let viewport = parents[layer].flatMap({ views[$0] }), let content = views[layer] else {
                    node.inputs[OrigamiLayerTarget.port] = .text(target == 0 ? "" : layer.uuidString)
                    nodes[id] = node
                    warnings.append("Scroll “\(source.name)” has no viewport. Choose a Content Layer inside a view.")
                    continue
                }
                let horizontal = node.inputs["axis"] == .text("Horizontal")
                let axis = horizontal ? "frameWidth" : "frameHeight"
                // Origami's Scroll follows only touches on its Content Layer, inside its bounds,
                // with its own state per copy of that layer (ScrollPatch.cpp filter_touches,
                // stateAtLoopIndex). It stays attached to the content, so two contents that
                // share a parent neither share a finger nor an offset; the parent is only the
                // viewport whose size is cabled in.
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
                // The settings carry that geometry into the scroll calculation. When a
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

    // Published tags are stable within a Screen definition, not across libraries.
    // Resolve them before either layer properties or navigation consults the labels.
    private enum ScreenPrototype: String {
        case ios = "ios.Screen", desktop = "desktop.Screen", material = "material.Screen"

        func outputName(_ tag: UInt64) -> String? {
            switch tag {
            case 1001: "Progress"
            case 1002: "Presented"
            case 1003 where self == .ios: "X Offset"
            case 1003 where self == .material: "Previous Screen Scale"
            default: nil
            }
        }

        func inputName(_ tag: UInt64) -> String? {
            switch tag {
            case 1: "Enable"
            case 6: "Background"
            case 41: "Stack"
            case 101: "Present"
            case 102: "Dismiss"
            case 103: self == .desktop ? "Start State" : "Transition"
            case 104 where self == .ios: "Edge Swipe"
            case 104 where self == .material: "Start State"
            case 105 where self == .ios: "Start State"
            case 105 where self == .material: "Scale"
            case 106 where self == .ios: "X Offset"
            case 401: "Direction"
            case 403: "Alignment"
            case 406: "Padding"
            case 407: "Spacing"
            case 408: "Layout"
            case 417: "Cap & Baseline"
            default: nil
            }
        }
    }

    /// The patch list is flat. Only a top-level artboard can supply the preview's backdrop.
    private func screenBackground(_ root: Int) throws -> ColorValue? {
        guard let hierarchy = try buffer.table(root, 3) else { return nil }
        let top = Set(try buffer.vector(hierarchy, 1).map { try buffer.scalar($0, 0, 8) })
        var screen: (Int, ScreenPrototype)?
        for patch in try buffer.vector(root, 9) where top.contains(try buffer.scalar(patch, 0, 8)) {
            guard let prototype = try ScreenPrototype(rawValue: buffer.string(patch, 2) ?? "") else { continue }
            guard screen == nil else { return nil }
            screen = (patch, prototype)
        }
        guard let (patch, prototype) = screen else { return nil }
        for port in try buffer.vector(patch, 5) {
            let name = try prototype.inputName(buffer.scalar(port, 1, 8)) ?? buffer.string(port, 2)
            guard name == "Background" else { continue }
            let id = try buffer.scalar(port, 0, 8)
            if case let .color(color)? = values[id] { return color }
        }
        return nil
    }

    /// `container` is the traced path of the group being read, empty at a graph's root.
    mutating func collect(_ table: Int, depth: Int, isRoot: Bool = false, container: [UInt64] = []) throws {
        guard depth <= 128, visited.count < 10_000, visited.insert(table).inserted else { throw OrigamiImport.Error.invalidGraph }
        var path: [UInt64] = []
        if !isRoot {
            let id = try buffer.scalar(table, 0, 8)
            guard id != 0, patches[id] == nil else { throw OrigamiImport.Error.invalidGraph }
            let storedBuiltin = try buffer.scalar(table, 1, 2)
            let prototype = try buffer.string(table, 2) ?? ""
            let builtin: UInt64 = switch (storedBuiltin, prototype) {
            case (0, "builtin.layer.interaction"): 7500
            case (0, "builtin.layer.scroll"): 7502
            case (0, _): Self.loopPrototypes[prototype] ?? 0
            default: storedBuiltin
            }
            let arithmetic = (1000...1003).contains(builtin) || (builtin == 0 && prototype.hasPrefix("builtin.math."))
            let screen = ScreenPrototype(rawValue: prototype)
            var valueBounds: ClosedRange<Double>?
            func readPorts(_ index: Int) throws -> [SourcePort] {
                try buffer.vector(table, index).enumerated().map { position, port in
                    let table = try buffer.table(port, 4)
                    let info = try buffer.table(port, 3)
                    let id = try buffer.scalar(port, 0, 8)
                    let tag = try buffer.scalar(port, 1, 8)
                    let subtype = try info.map { try buffer.scalar($0, 1, 1) } ?? 0
                    let type = try info.map { try buffer.scalar($0, 0, 1) }
                    let payload = builtin == 11005 && index == 5 && type == 11 && (tag == 1001 || (tag == 0 && position == 0))
                    if payload { largeTextPorts.remove(id) }
                    var value = try table.flatMap { raw -> Value? in
                        if payload, try buffer.hasLargeText(raw) { return nil }
                        return try literal(raw)
                    }
                    if let type, [7, 8, 9, 27].contains(type) {
                        // ToIDVisitor accepts integer IDs, not floats. A saved float zero on
                        // a media port is an empty slot, not a file named "0".
                        func resource(_ raw: Int) throws -> Value {
                            guard try buffer.scalar(raw, 0, 1) == 6 else { return .text("") }
                            return .text(try resourceNames[buffer.scalar(raw, 7, 8)] ?? "")
                        }
                        if case .number? = value, let table { value = try resource(table) }
                        if case .number? = values[id], let raw = valueTables[id] { values[id] = try resource(raw) }
                    }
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
                    let textLayer = builtin == 7002 || builtin == 7010 || prototype == "ios.TextField"
                    let name: String?
                    if let screen {
                        name = index == 5 ? screen.inputName(tag) : screen.outputName(tag)
                    } else if builtin == 7502 {
                        name = Self.scrollPortName(tag)
                    } else if builtin == 0, prototype == "origami.PopSwitch" {
                        name = (index == 5 ? PopSwitchWiring.inputNames : PopSwitchWiring.outputNames)[tag]
                    } else {
                        name = textLayer && index == 5 && tag == 16 ? "Font Name" : nil
                    }
                    return try SourcePort(id: id, name: name ?? buffer.string(port, 2) ?? "", defaultValue: value, defaultTable: table,
                                          type: type, subtype: subtype, tag: tag,
                                          isVariant: arithmetic && buffer.arithmeticVariant(port),
                                          enumPort: type == 6 && subtype == 2 ? port : nil,
                                          limitInfo: index == 5 ? buffer.limitInfo(info, type: type) : nil)
                }
            }
            let inputs = try readPorts(5)
            let instance = try buffer.scalar(table, 11, 2) == 5 && buffer.field(table, 9) == nil
            path = container + [id]
            let source = try SourcePatch(builtin: builtin, prototype: prototype,
                                         name: buffer.string(table, 4) ?? "", inputs: inputs, outputs: readPorts(6),
                                         position: buffer.editorPair(table, key: "position").map {
                                             Point2(x: $0.x * PatchGrid.unit, y: $0.y * PatchGrid.unit)
                                         }, valueBounds: valueBounds,
                                         reference: instance ? componentKey(table, prototype: prototype) : nil,
                                         origin: OrigamiOrigin(path: path, definition: nil, localPath: path))
            guard source.inputs.count + source.outputs.count <= 100_000 - portCount else { throw OrigamiImport.Error.invalidGraph }
            portCount += source.inputs.count + source.outputs.count
            patches[id] = source
            patchOrder.append(id)
            if !container.isEmpty { trace?.paths[id] = path }
        }
        let cables = try buffer.vector(table, 10)
        guard cables.count <= 100_000 - connections.count else { throw OrigamiImport.Error.invalidGraph }
        for cable in cables {
            connections.append((try buffer.scalar(cable, 0, 8), try buffer.scalar(cable, 1, 8), try buffer.scalar(cable, 2, 8), try buffer.scalar(cable, 3, 8)))
        }
        let children = try buffer.vector(table, 9)
        // Origami saves a group as a document component and its instance (NormalizedComponents, 117):
        // only a root or a definition holds subpatches, so a body nested here is not one Origami wrote.
        if !isRoot && !children.isEmpty { warnings.append("Nested patch group was flattened; published ports may not connect.") }
        if let id = path.last, patches[id]?.reference != nil {
            trace?.components[id] = path
        }
        for child in children { try collect(child, depth: depth + 1, container: path) }
        if isRoot, !largeTextPorts.isEmpty { throw OrigamiImport.Error.invalidGraph }
    }

    private func combinerType(_ source: SourcePatch) throws -> PortType? {
        guard source.inputs.count == 4, source.outputs.count == 1, let output = source.outputs.first else { return nil }
        switch output.type {
        case 0, 1, 2, 3, 30: return output.signalType
        case 16: break
        default: return nil
        }
        // Only fixed dimensions can be combined as numbers without losing layout modes.
        for port in source.inputs where port.type == 16 {
            if let raw = valueTables[port.id] ?? port.defaultTable,
               try buffer.scalar(raw, 0, 1) == 16, let dimension = try buffer.table(raw, 11),
               try buffer.scalar(dimension, 0, 1) != 0 { return nil }
        }
        return .number
    }

    // Diamond's builtin_to_prototype.cpp: “sum” is the running total and
    // “select” is the filter. Older files may carry only the prototype.
    private static let loopPrototypes: [String: UInt64] = [
        "builtin.loop": 10000, "builtin.loop.sum": 10001, "builtin.loop.fromArray": 10004,
        "builtin.loop.select": 10005, "builtin.loop.any": 10006, "builtin.loop.toArray": 10007,
        "builtin.loop.builder": 10008, "builtin.loop.count": 10009, "builtin.loop.selectReorder": 10010,
        "builtin.loop.join": 10011, "origami.LoopSum2": 10012,
        "builtin.loop.mutations.append": 10100, "builtin.loop.mutations.insert": 10101,
        "builtin.loop.mutations.remove": 10102, "builtin.loop.mutations.delete": 10103,
        "builtin.loop.mutations.shuffle": 10104, "builtin.loop.mutations.reverse": 10105,
        "builtin.loop.mutations.dedupe": 10106, "builtin.loop.mutations.replace": 10107,
    ]

    /// The Tango patch each Origami builtin imports as, before the special cases createNodes decides.
    static let builtinKinds: [UInt64: String] = [
        1000: "add", 1001: "subtract", 1002: "multiply", 1003: "divide", 1004: "mod", 1005: "min", 1006: "max",
        1007: "origamiTransition", 1008: "origamiProgress", 1009: "clamp", 1017: "abs",
        2000: "or", 2001: "and", 2002: "not", 3001: "greater", 3002: "less", 3003: "greaterEqual", 3004: "lessEqual",
        3005: "approximatelyEqual",
        4000: "origamiOptionPicker", 4001: "value", 4002: "origamiDelayOne", 4003: "origamiSwitch",
        4004: "origamiPopAnimation", 4005: "origamiPulse", 4006: "origamiSample", 4007: "counter",
        4009: "origamiDelay", 4010: "origamiMomentumScrolling", 4011: "origamiBouncyConverter", 4012: "origamiOptionSwitch", 4013: "origamiSmoothValue",
        4014: "origamiClassicAnimation", 4015: "origamiRepeatingAnimation", 4008: "origamiRepeatingPulse", 4020: "optionRoute",
        4021: "startPulse", 4022: "origamiWait", 4027: "origamiSpringAnimation", 4028: "origamiSpringConverter", 4063: "origamiFluidSpring",
        4064: "origamiFluidSpringConverter",
        7202: "origamiTextSubstring", 7203: "origamiTextPrefix", 7204: "origamiTextSuffix",
        7205: "origamiTextTransform", 7208: "origamiTextReplace", 7209: "origamiTextSplitByToken",
        5006: "origamiBrowserChrome", 5007: "origamiBrowserButtons", 5008: "origamiMotion",
        5010: "origamiDeviceTime", 5016: "origamiDeviceIdentifier",
        7106: "origamiFaceDetection", 7108: "origamiHapticPlayer", 7116: "origamiQRDetection",
        7117: "origamiSaliencyDetection", 7121: "origamiSpeechSynthesis", 7125: "origamiHandDetection",
        5009: "origamiDateTimeFormatter", 5014: "stopwatch", 7502: "scroll", 7120: "keyboardInfo", 7206: "textStyle", 7207: "textStyles",
        5000: "time", 5002: "origamiDeviceInfo", 5004: "origamiKeyboard", 7100: "origamiLayerInfo", 7107: "textInputInfo",
        7201: "textLength", 7500: "interaction", 7501: "origamiHover",
        10000: "origamiLoop", 10001: "origamiLoopRunningTotal", 10004: "origamiLoopOverArray",
        10005: "origamiLoopFilter", 10006: "origamiLoopAny", 10007: "origamiLoopToArray",
        10008: "loopBuilder", 10009: "origamiLoopCount", 10010: "origamiLoopSelect", 10011: "loopJoin",
        10012: "origamiLoopSum", 10100: "origamiLoopAppend", 10101: "origamiLoopInsert",
        10102: "origamiLoopRemoveLast", 10103: "origamiLoopRemove", 10104: "origamiLoopShuffle",
        10105: "origamiLoopReverse", 10106: "origamiLoopDedupe", 10107: "loopReplace",
        11002: "restartPrototype",
    ]

    /// Library components that run as one native patch in place of their body.
    static let componentKinds = ["origami.Drag": PatchKind.interaction, "origami.Velocity": "origamiDelta",
                                 "origami.PopSwitch": "origamiPopSwitch", "builtin.layer.hover": "origamiHover",
                                 "origami.HapticiOS": "origamiHapticiOS", "origami.HapticmacOS": "origamiHapticmacOS",
                                 "origami.Vibrate": "origamiVibrate", "builtin.hapticPlayer": "origamiHapticPlayer",
                                 "origami.LoopSum": "loopSum", "origami.LoopOptionSwitch": "loopOptionSwitch",
                                 "origami.SoundKit": "origamiSoundKit"]

    func hasDedicatedImporter(_ source: SourcePatch) -> Bool {
        handlesSpatial(source) || handlesScroll(source) || handlesMedia(source) || handlesShapes(source)
            || handlesSignals(source) || handlesTouches(source) || handlesVirtualTouch(source) || handlesGesture(source)
            || handlesColor(source) || handlesGradient(source) || handlesBezier(source)
            || handlesStructure(source) || handlesBase64(source) || handlesNetworkRequest(source) || handlesSoundPlayers(source)
            || handlesOpenURL(source) || handlesWebSocket(source) || handlesBluetooth(source)
            || handlesPhotoLibrary(source) || handlesTextSize(source) || source.isScript || handlesScene3D(source)
    }

    mutating func createNodes(deviceKey: String? = nil) throws {
        let registry = PatchRegistry.standard
        let kinds = Self.builtinKinds, components = Self.componentKinds
        let connectedInputs = Set(connections.lazy.map { $0.3 })
        var pulseCounts: [UInt64: Int] = [:]
        for (from, port, to, _) in connections where patches[to]?.builtin == 2000 {
            guard let sender = patches[from] else { continue }
            let gesture = handlesGesture(sender)
            let tap = (sender.builtin == 7500 || gesture)
                && sender.outputs.first(where: { $0.id == port })?.touchOutput(gesture: gesture) == "tap"
            let delayedPulse = sender.builtin == 4002 && sender.outputs.first?.signalType == .pulse
            if tap || delayedPulse || [4005, 4008, 4021, 4023].contains(sender.builtin) { pulseCounts[to, default: 0] += 1 }
        }
        var unplaced = 0
        for id in patchOrder {
            let source = patches[id]!
            // The hierarchy puts the instance's layers where a Virtual Sublayer stands; it draws nothing itself.
            if source.isVirtualSublayer { continue }
            if hasDedicatedImporter(source) { continue }
            if Self.isLayerEffectPatch(source.builtin) {
                try createLayerEffect(source, id: id, unplaced: &unplaced, connected: connectedInputs)
                continue
            }
            if let operation = source.typedArithmetic {
                try createArithmetic(source, operation: operation, id: id, unplaced: &unplaced)
                continue
            }
            if source.isLog {
                try createLog(source, id: id, unplaced: &unplaced)
                continue
            }
            if let kind = source.scalarKind {
                try createScalarSignal(source, kind: kind, id: id, unplaced: &unplaced)
                continue
            }
            if let kind = source.comparisonKind {
                try createComparison(source, kind: kind, id: id, unplaced: &unplaced)
                continue
            }
            if source.builtin == 1019, let position = source.position {
                let size = source.inputs.first { $0.name == "Size" }.flatMap { (values[$0.id] ?? $0.defaultValue)?.pointValue }
                let width = min(10_000, max(8, size?.x ?? 24)) * PatchGrid.unit
                let height = min(10_000, max(4, size?.y ?? 16)) * PatchGrid.unit
                comments.append(GraphComment(text: source.name, origin: position, size: Size2(width: width, height: height)))
                continue
            }
            let isLayer = Self.isLayer(source.builtin)
            // Before tags, only the contiguous Color, Opacity, Radius, Offset group identifies a shadow.
            let legacyShadow = isLayer ? source.inputs.firstIndex { $0.tag == 0 && $0.name == "Offset" }.flatMap { offset -> Int? in
                guard offset >= 3, source.inputs[offset - 3].name == "Color",
                      source.inputs[offset - 2].name == "Opacity", source.inputs[offset - 1].name == "Radius" else { return nil }
                return offset
            } : nil
            func shadowProperty(_ port: SourcePort, at index: Int) -> LayerProperty? {
                if let tagged = port.shadowProperty { return tagged }
                guard port.tag == 0, let legacyShadow else { return nil }
                switch legacyShadow - index {
                case 0: return .shadowOffset
                case 1: return .shadowRadius
                case 2: return .shadowOpacity
                case 3: return .shadowColor
                default: return nil
                }
            }
            var node: PatchNode
            if isLayer {
                let kind: LayerKind
                switch source.builtin {
                case 7000 where source.prototype == "ios.TextField": kind = .textField
                case 7002: kind = .text
                case 7007, 7012: kind = .video
                case 7010: kind = .textField
                case 7015: kind = .ellipse
                case 7019: kind = .image
                case 7021: kind = .lottie
                default: kind = .view
                }
                let name = source.name.isEmpty ? kind.displayName : source.name
                let screen = ScreenPrototype(rawValue: source.prototype)
                let materialScreen = screen == .material
                let page = screen != nil
                var layer = page ? Layer.newPage(name: name) : Layer(name: name, kind: kind)
                // Origami gives every layer perspective from the screen width; Tango's own
                // views keep their affine transform, so only imported ones ask for it.
                layer.origamiTransform = true
                if source.builtin == 7024 { layer.set(.perspective, LayerProperty.perspective.defaultValue(for: .view)) }
                if componentChildren[id]?.last?.choices == true { layer.origamiRootChoices = true }
                if source.builtin == 7014 { layer.origamiRectangle = true }
                // A Clone Layer shows a mirror of the view its Layer names (`initializeCloneSources`).
                let clone = source.builtin == OrigamiClone.builtin
                if clone { layer.origamiClone = true }
                if kind == .textField { layer.origamiTextInput = true }
                // Origami's Visual Effect is a Material component with no position or size
                // ports: it fills the bounds of the layer it is placed in and is absolute,
                // so it stays out of a stack's layout. Layout sizes its Grow dimensions
                // from the parent's bounds.
                let visualEffect = source.prototype == "ios.VisualEffect"
                // Origami's Blur Effect layer (private.layer.blur) is a fill type the same way
                // (RenderLayer::isKindOfFillType): 100% of its parent from the top-left outside
                // a layout, taken out of the flow and sized to the parent inside one.
                let backdropBlur = source.builtin == Self.backdropBlurBuiltin
                if backdropBlur { layer.origamiBackdrop = true }
                if visualEffect || backdropBlur {
                    layer.set(.absolute, .bool(true))
                    layer.set(.position, .point(.zero))
                    layer.set(.anchor, .point(.zero))
                    layer.set(.widthMode, .text("Grow"))
                    layer.set(.heightMode, .text("Grow"))
                }
                if visualEffect {
                    // Its body's group holds a Blur Effect and a Color Fill, both fill types
                    // that cover the group; the group itself draws nothing and takes Opacity.
                    func part(_ name: String) -> Layer {
                        var child = Layer(name: name, kind: .view)
                        child.origamiTransform = true
                        child.smoothCorners = false
                        child.set(.absolute, .bool(true))
                        child.set(.position, .point(.zero))
                        child.set(.anchor, .point(.zero))
                        child.set(.widthMode, .text("Grow"))
                        child.set(.heightMode, .text("Grow"))
                        return child
                    }
                    var blur = part("Blur Effect")
                    blur.origamiBackdrop = true
                    let fill = part("Color Fill")
                    layer.children = [blur, fill]
                    visualEffectParts[id] = (blur.id, fill.id)
                }
                var applied = Set<LayerProperty>()
                var textSource: [String: Value] = [:]
                layer.smoothCorners = false
                // Reflective layers always have continuous corners (RenderLayer::hasContinuousCorners).
                if source.builtin == SourcePatch.reflectiveLayerBuiltin || source.reflectiveRole != nil {
                    layer.smoothCorners = true
                }
                layer.origamiReflective = source.reflectiveRole
                // Imported shapes start with Butt, unlike Tango's existing round-ended paths.
                if source.builtin == 7001 { layer.set(.lineCap, .number(0)) }
                let trim = source.inputs.firstIndex { $0.name == "Start" }
                if source.inputs.contains(where: { $0.shadowProperty != nil }) || legacyShadow != nil {
                    layer.set(.shadowOpacity, .number(0))
                    layer.set(.shadowColor, .color(.black))
                    layer.set(.shadowOffset, .point(.zero))
                }
                for (index, port) in source.inputs.enumerated() {
                    if source.builtin == 7025, port.isShaderSpecific { continue }
                    if source.builtin == 7013, port.keyframes1Input != nil { continue }
                    if source.builtin == 7024, let property = Self.perspectiveProperty(port.tag) {
                        let vector = property.type == .array ? try arrayLiteral(port) : nil
                        if let value = vector ?? values[port.id] ?? port.defaultValue { layer.set(property, value) }
                        continue
                    }
                    if source.builtin == Self.view3DBuiltin, port.isScene3DSpecific { continue }
                    let name = port.name.lowercased()
                    if kind.hasPlayhead, let input = port.playbackInput(on: source.builtin) {
                        // Scrub, Playback and the stream URL belong only to their adapters.
                        if let property = input.property, let value = values[port.id] ?? port.defaultValue,
                           let converted = value.coerced(to: property.type) {
                            layer.set(property, converted)
                        }
                        continue
                    }
                    if let property = source.reflectiveProperty(port) {
                        if property == .reflectiveProps {
                            layer.set(property, try jsonLiteral(port) ?? .object([:]))
                        } else if let value = values[port.id] ?? port.defaultValue {
                            layer.set(property, SourcePatch.reflectiveValue(value, for: property))
                        }
                        continue
                    }
                    if let shadow = shadowProperty(port, at: index) {
                        if let value = values[port.id] ?? port.defaultValue { layer.set(shadow, value) }
                        continue
                    }
                    // Its Layer is a reference, read once every view is made. Its stroke's
                    // Position (tag 29) does not move a clone's border, which is drawn plain.
                    if clone, Self.isCloneSource(port) || (port.tag == 29 && name == "position") { continue }
                    if kind == .image || kind.hasPlayhead, port.isFillStyle,
                       case let .number(style)? = values[port.id] ?? port.defaultValue {
                        let mode = kind == .image ? OrigamiImageFillStyle.contentMode(style) : OrigamiVideoFillStyle.contentMode(style)
                        layer.set(.contentMode, .text(mode))
                        continue
                    }
                    // A Visual Effect's Material, Fade and Appearance inputs drive the
                    // materialTint patch connectPresentation adds rather than a layer property.
                    if visualEffect, Self.visualEffectInputNames.contains(name) { continue }
                    if kind == .textField, port.textInputControl != nil { continue }
                    // Effects filter the layer's picture (`OrigamiLayerEffects`).
                    if port.isLayerEffects {
                        try applyLayerEffects(port, to: &layer, connected: connectedInputs.contains(port.id))
                        continue
                    }
                    if port.isBlendMode {
                        layer.set(.blendMode, values[port.id] ?? port.defaultValue ?? .number(0))
                        continue
                    }
                    // A Blur Effect's backdrop values are held to their ranges.
                    if backdropBlur {
                        if let input = Self.backdropBlurInput(tag: port.tag) {
                            if let stored = (values[port.id] ?? port.defaultValue)?.numberValue,
                               let held = Self.backdropBlurValue(stored, tag: port.tag) {
                                layer.set(input.property, .number(held))
                            }
                            continue
                        }

                    }
                    // A Gradient Fill's Type, positions and colors drive its Gradient Fill patch.
                    if source.builtin == 7006, Self.gradientFillInput(port) != nil { continue }
                    if kind == .text || kind == .textField {
                        // Typography controls and range tables are applied together below.
                        if (180...186).contains(port.tag) || [188, 189, 191].contains(port.tag) { continue }
                        if kind == .text && [6, 18, 20, 32].contains(port.tag) { continue }
                    }
                    let raw = valueTables[port.id] ?? port.defaultTable
                    if name == "shape" && source.builtin == 7001 { continue }
                    if let stroke = port.strokeProperty(at: index, trimStart: trim) {
                        // A live solid must not be covered by a stored gradient.
                        if stroke == .strokeColor, !connectedInputs.contains(port.id),
                           Self.supportsGradientStroke(layer, source: source),
                           let raw, let gradient = try gradientFillLiteral(raw, kind: layer.kind) {
                            layer.set(.strokeGradient, gradient.value)
                        }
                        continue
                    }
                    if let raw, try buffer.scalar(raw, 0, 1) == 2, let vector = try buffer.field(raw, 3) {
                        if name == "scale" {
                            let x = try buffer.double(vector), y = try buffer.double(vector + 8)
                            layer.set(.scale, .number(x))
                            let z = try buffer.double(vector + 16)
                            importScaleAxes(y: y, z: z, into: &layer)
                            continue
                        }
                        if ["position", "rotation", "pivot"].contains(name) { continue }
                    }
                    if name == "size", let raw, try buffer.scalar(raw, 0, 1) == 17,
                       let dimensions = try buffer.table(raw, 12) {
                        for (index, property) in [(0, LayerProperty.widthMode), (1, LayerProperty.heightMode)] {
                            guard let dimension = try buffer.table(dimensions, index) else { continue }
                            let mode = try buffer.scalar(dimension, 0, 1)
                            if mode <= 3 {
                                layer.set(property, .text(OrigamiDimensionMode(raw: mode).text))
                            } else {
                                warnings.append("Unknown sizing mode \(mode) on “\(layer.name)”.")
                            }
                        }
                    }
                    // Direction and alignment can follow the spacing port in the file.
                    if port.isLayoutSpacing { continue }
                    if let property = port.outlineProperty {
                        if let value = values[port.id] ?? port.defaultValue { layer.set(property, value) }
                        continue
                    }
                    // Font Name holds a font value: a face name, or a variable font's map of
                    // its name and axes, of which the text takes the name (`fontNameFromValue`).
                    if port.isFontName, let font = try fontLiteral(port) {
                        if applied.insert(.fontFamily).inserted {
                            layer.set(.fontFamily, .text(OrigamiTextFace.name(from: font)))
                            if case .object = font { textSource["font"] = font }
                        }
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
                    // An Image layer's URL (tag 36) belongs to its Image Info (`prepareImageOutputs`).
                    if kind == .image, port.tag == 36 || (port.tag == 0 && (name == "url" || name == "image url")) { continue }
                    // A Screen passes Stack and Cap & Baseline to its Sublayer Container
                    // unchanged; they move to its content view below.
                    if page, port.tag == 41 || name == "stack", let number = value.coerced(to: .number) {
                        layer.set(.sublayerStacking, number)
                        continue
                    }
                    if page, port.tag == 417 || name == "cap & baseline", let flag = value.coerced(to: .bool) {
                        layer.set(.capBaseline, flag)
                        continue
                    }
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
                    if port.tag == 403 || name == "alignment", case let .point(alignment) = value {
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
                    if port.tag == 401 || name == "direction", case let .number(direction) = value {
                        layer.set(.axis, .text(direction == 0 ? "Vertical" : "Horizontal"))
                        if direction == 2, layer.value(.layout) == .text("Stack") {
                            layer.set(.layout, .text("Wrap"))
                        }
                        continue
                    }
                    // ios.TextField's Clear Button (tag 28600): Never, While Editing, Unless
                    // Editing or Always, by number as its Option Picker takes it.
                    if port.tag == 28600, source.prototype == "ios.TextField" {
                        layer.set(.clearButton, .text(LayerProperty.clearButtonModes[ResolvedLayer.clearButtonMode(value)]))
                        continue
                    }
                    // Its second Background (tag 6) is bound to the Display Text's Background, not
                    // the field's, and Secure Text (tag 23300) picks bullets for what it displays.
                    if source.prototype == "ios.TextField", let property = Self.textFieldProperty(tag: port.tag) {
                        if let converted = value.coerced(to: property.type) { layer.set(property, converted) }
                        continue
                    }
                    let property: LayerProperty?
                    switch name {
                    case "position": property = .position
                    case "x offset" where screen == .ios: property = .pageOffsetX
                    case "size": property = .size
                    case "anchor": property = .anchor
                    case "opacity": property = .opacity
                    case "color" where kind == .textField: property = port.tag == 15037 ? .placeholderColor : .textColor
                    case "cursor color" where kind == .textField: property = .cursorColor
                    case "color", "fill", "background", "background color": property = kind == .text ? .textColor : .fill
                    case "text": property = kind == .textField && port.tag == 15042 ? .placeholder : .text
                    case "image": property = .image
                    case "font name": property = .fontFamily
                    case "font size": property = .fontSize
                    case "corner radius": property = .cornerRadius
                    case "radius" where port.tag != 163: property = .cornerRadius
                    case "rotation": property = .rotation
                    case "scale" where source.builtin != 7005: property = .scale
                    case "clip content": property = .clips
                    case "enable" where !kind.hasPlayhead: property = .visible
                    default: property = nil
                    }
                    if let property, let converted = value.coerced(to: property.type), applied.insert(property).inserted {
                        layer.set(property, converted)
                        // A connected solid drives Fill, not Gradient. A stored gradient
                        // would otherwise paint over the live color.
                        if property == .fill, !connectedInputs.contains(port.id), let raw,
                           let gradient = try gradientFillLiteral(raw, kind: kind) {
                            layer.set(.gradient, gradient.value)
                        }
                    } else if values[port.id] != nil, !(source.builtin == 7005 && Self.particleInputNames.contains(name)) {
                        warnings.append("Property “\(port.name)” on “\(layer.name)” was not imported.")
                    }
                }
                if let spacing = source.inputs.first(where: \.isLayoutSpacing),
                   let value = values[spacing.id] ?? spacing.defaultValue {
                    let horizontal = layer.value(.axis).textValue == "Horizontal"
                    let axis = OrigamiSpacing.pair(value).arrayValue[horizontal ? 0 : 1]
                    let anchor = layoutAlignment(source)
                    layer.set(.spacing, .number(OrigamiSpacing.scalar(axis)))
                    layer.set(.distribution, .text(OrigamiSpacing.distribution(axis, alignment: horizontal ? anchor.x : anchor.y)))
                }
                if page {
                    // Content slides independently of the screen-sized group and backdrop.
                    func container(_ name: String) -> Layer {
                        var child = Layer(name: name, kind: .view)
                        child.origamiTransform = true
                        child.set(.absolute, .bool(true))
                        child.set(.widthMode, .text("Grow"))
                        child.set(.heightMode, .text("Grow"))
                        return child
                    }
                    let position = source.position ?? .zero
                    var push: (layer: Layer, view: NodeID)?
                    if materialScreen {
                        // material.Screen keeps a screen-sized black fill behind its content.
                        var background = container("Push Background")
                        let transition = setting("Transition", on: id)?.numberValue ?? 1
                        let presented = setting("Start State", on: id)?.boolValue ?? false
                        background.set(.fill, .color(.black))
                        background.set(.opacity, .number(presented && transition == 1 ? 0.8 : 0))
                        let view = PatchNode(kind: PatchKind.view,
                                             position: .init(x: position.x - 360, y: position.y - 96),
                                             layerID: background.id)
                        generated.append(view)
                        push = (background, view.id)
                    }
                    var sublayer = container("Sublayer Placeholder")
                    sublayer.screenContent = true
                    // All three Screen components clip the moving placeholder as well as the outer Group.
                    sublayer.set(.clips, .bool(true))
                    for key in Self.screenContentProperties(material: materialScreen) {
                        sublayer.properties[key] = layer.properties.removeValue(forKey: key)
                    }
                    let sublayerView = PatchNode(kind: PatchKind.view,
                                                 position: .init(x: position.x - 360, y: position.y + 96),
                                                 layerID: sublayer.id)
                    generated.append(sublayerView)
                    screenContainers[id] = (push?.layer, sublayer)
                    screenContainerViews[id] = (push?.view, sublayerView.id)
                }
                if source.builtin == 7004 || source.builtin == 7006 {
                    // A Color or Gradient Fill covers its parent, including padding, without taking a stack slot.
                    // Neither exposes Clip Content, so both retain RenderLayer's own bounds clip.
                    // A rounded parent alone leaves a fringe when the fill edge falls between pixels.
                    layer.set(.clips, .bool(true))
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
                // The component's own default, for a document that stores no Clear Button.
                if source.prototype == "ios.TextField", layer.properties[.clearButton] == nil {
                    layer.set(.clearButton, .text("While Editing"))
                }
                if kind == .text || kind == .textField {
                    textSource["style"] = try applyText(source, to: &layer, connected: connectedInputs)
                }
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
                if !textSource.isEmpty { node.origamiTextSource = textSource }
                if let warning = source.reflectiveWarning(name: layer.name) {
                    warnings.append(warning)
                } else if !clone, ![7000, 7001, 7002, 7004, 7005, 7006, 7007, 7008, 7009, 7010, 7012, 7013,
                                    7014, 7015, 7019, 7020, 7021, 7024, 7025, 7029, Self.view3DBuiltin].contains(source.builtin) {
                    warnings.append("View “\(layer.name)” (\(source.prototype)) was approximated as a plain view.")
                }
            } else {
                let first = source.inputs.first.flatMap { values[$0.id] ?? $0.defaultValue }
                let blend = source.builtin == 4018 ? try combinerType(source) : nil
                let kind: String?
                if source.valueBounds != nil { kind = "clamp" }
                else if source.builtin == 4001, source.inputs.first?.isJSONValue == true || source.inputs.first?.isFontValue == true {
                    kind = "origamiJSONValue"
                }
                // An Integer Splitter (wireless Broadcaster or Receiver, Value, group port) writes
                // each row as Integer: a Float 90.25 cabled in leaves as 90 (splitter.h evaluateType).
                else if source.builtin == 4001, source.inputs.count == 1, source.inputs[0].type == 6 { kind = "origamiValueIndex" }
                else if source.builtin == 1000 {
                    let variant = source.inputs.first(where: \.isVariant) ?? source.outputs.first(where: \.isVariant) ?? source.inputs.last
                    let type = variant?.type ?? source.outputs.first?.type
                    kind = (type.map { $0 == 11 } ?? (first?.type == .text)) ? "joinText" : "add"
                }
                else if source.builtin == 1007 && source.outputs.first?.type == 2 { kind = "transition3D" }
                else if source.builtin == 1007 && source.outputs.first?.type == 3 { kind = "transition4D" }
                else if source.builtin == 4018 { kind = blend == nil ? "value" : "origamiCombiner" }
                else if let vector = source.vectorKind { kind = vector }
                else if pulseCounts[id] == source.inputs.count { kind = "mergePulses" }
                else if source.isInterfaceOrientation { kind = OrigamiInterfaceOrientation.kind }
                else { kind = kinds[source.builtin] ?? components[source.prototype] }
                guard let kind, let definition = registry.definition(kind) else {
                    warnings.append("Patch “\(source.name.isEmpty ? source.prototype : source.name)” (builtin \(source.builtin)) is not supported and was omitted.")
                    continue
                }
                // A Sound Kit runs only with the stock body its sounds come from; resolveSoundKits said why not.
                if kind == "origamiSoundKit" && soundKits[id] == nil { continue }
                var patch = PatchNode(kind: kind, name: source.name.isEmpty ? nil : source.name)
                if let sounds = soundKits[id] { patch.inputs["sounds"] = sounds }
                if kind == "origamiDeviceInfo", let deviceKey, !deviceKey.isEmpty {
                    patch.inputs["profile"] = .text(OrigamiDeviceProfile.name(for: deviceKey))
                }
                if kind == PatchKind.interaction {
                    patch.origamiInteraction = true
                }
                if let bounds = source.valueBounds {
                    patch.inputs["min"] = .number(bounds.lowerBound)
                    patch.inputs["max"] = .number(bounds.upperBound)
                } else if let blend {
                    patch.valueType = blend
                    if blend == .color {
                        if sourceProfile == .displayP3 { patch.inputs["colorSpace"] = .text(OrigamiColorSpace.displayP3.rawValue) }
                        if source.outputs.first?.type == 3 {
                            patch.inputs["start"] = .color(.clear)
                            patch.inputs["value"] = .color(.clear)
                        }
                    }
                    if blend == .array {
                        let zero = Value.array(Array(repeating: .number(0), count: source.outputs.first?.type == 2 ? 3 : 4))
                        patch.inputs["start"] = zero
                        patch.inputs["value"] = zero
                    }
                } else if source.builtin == 4018 && kind == "value" {
                    patch.valueType = .number
                    warnings.append("“\(source.name)” uses the bound property directly. Check its blend and start value.")
                } else if (1004...1006).contains(source.builtin), source.outputs.first?.type == 2 {
                    patch.valueType = .point
                } else if (10000...10107).contains(source.builtin), definition.isGeneric,
                          let port = source.inputs.first(where: { $0.tag == 100 }) ?? source.inputs.first {
                    patch.valueType = port.signalType ?? (port.type == 13 ? .json : first?.type)
                    if [10001, 10007, 10010, 10012].contains(source.builtin), let operand = port.operand {
                        patch.origamiArithmetic = OrigamiArithmetic(inputs: [operand], evaluation: operand, output: operand,
                                                                  displayP3: sourceProfile == .displayP3)
                    }
                } else if source.builtin == 4022 {
                    // A stored true starts the timer once, not on every scheduled frame.
                    if let start = source.inputs.first(where: { $0.tag == 2 || $0.name == "Start" }),
                       !connectedInputs.contains(start.id), (values[start.id] ?? start.defaultValue)?.boolValue == true {
                        patch.valueType = .bool
                    }
                } else if source.builtin == 4002, let port = source.inputs.first {
                    patch.valueType = port.signalType ?? (port.type == 13 ? .json : first?.type)
                    if port.type == 2 { patch.origamiDelayVectorWidth = 3 }
                    if port.type == 3 { patch.origamiDelayVectorWidth = 4 }
                } else if source.builtin == 4001, kind == "value" || kind == "origamiValueIndex", let port = source.inputs.first {
                    patch.valueType = port.signalType ?? first?.type
                } else if kind == "origamiTransition", let type = source.outputs.first?.signalType, definition.genericTypes.contains(type) {
                    patch.valueType = type
                    if type == .color {
                        patch.inputs["end"] = .color(.white)
                        if sourceProfile == .displayP3 { patch.inputs["colorSpace"] = .text(OrigamiColorSpace.displayP3.rawValue) }
                    }
                } else if definition.isGeneric {
                    let index = ["origamiOptionPicker", "optionRoute", "origamiTransition"].contains(kind) ? 1 : 0
                    if index < source.inputs.count {
                        let port = source.inputs[index]
                        if kind == "origamiOptionPicker", port.isJSONValue {
                            patch.valueType = .json
                        } else if let type = port.signalType ?? (values[port.id] ?? port.defaultValue)?.type {
                            if definition.genericTypes.contains(type) {
                                patch.valueType = type
                            } else if type == .array, definition.genericTypes.contains(.json), definition.category == .loop {
                                patch.valueType = .json
                            }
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
                    if source.builtin == 7025, port.isShaderSpecific { continue }
                    if source.builtin == 7013, input, port.keyframes1Input != nil { continue }
                    if source.builtin == 7024, input, let property = Self.perspectiveProperty(port.tag) {
                        mapped[port.id] = property.rawValue
                        continue
                    }
                    if source.builtin == Self.view3DBuiltin, port.isScene3DSpecific { continue }
                    if input, layers[id]?.kind.hasPlayhead == true, let control = port.playbackInput(on: source.builtin) {
                        mapped[port.id] = control.property?.rawValue
                        continue
                    }
                    let normal = port.name.lowercased().filter { $0.isLetter || $0.isNumber }
                    let alias: String?
                    switch (node.kind, normal) {
                    case ("origamiQRDetection", _):
                        alias = Self.qrDetectionPort(tag: port.tag, input: input)
                    case ("origamiFaceDetection", _):
                        alias = Self.faceDetectionPort(tag: port.tag, input: input)
                    case ("origamiHandDetection", _):
                        alias = Self.handDetectionPort(tag: port.tag, input: input)
                    case ("origamiSaliencyDetection", _):
                        alias = Self.saliencyDetectionPort(tag: port.tag, input: input)
                    case ("origamiSpeechSynthesis", _):
                        alias = Self.speechSynthesisPort(tag: port.tag, input: input)
                    case ("origamiHapticPlayer", _):
                        switch port.tag {
                        case 1: alias = "type"
                        case 2: alias = "play"
                        case 3: alias = "ahap"
                        case 1001: alias = "playedFrame"
                        default: alias = nil
                        }
                    case ("origamiSoundKit", _):
                        switch port.tag {
                        case 101: alias = "sound"
                        case 102: alias = "play"
                        case 103: alias = "volume"
                        default: alias = nil
                        }
                    case ("origamiHapticiOS", _), ("origamiHapticmacOS", _), ("origamiVibrate", _):
                        switch port.tag {
                        case 101: alias = "play"
                        case 102: alias = "type"
                        case 9_244_590_370_946_700_130: alias = "file"
                        default: alias = nil
                        }
                    case ("origamiBrowserChrome", _) where input:
                        switch port.tag {
                        case 100: alias = "enabled"
                        case 102: alias = "url"
                        case 111: alias = "enableBack"
                        case 112: alias = "enableForward"
                        default: alias = nil
                        }
                    case ("origamiBrowserButtons", _) where !input:
                        alias = port.tag == 101 ? "back" : port.tag == 102 ? "forward" : nil
                    case ("origamiMotion", _):
                        switch port.tag {
                        case 99: alias = "enabled"
                        case 100: alias = "hardware"
                        case 1001: alias = "hasAcceleration"
                        case 1002: alias = "acceleration"
                        case 1011: alias = "hasRotationRate"
                        case 1012: alias = "rotationRate"
                        default: alias = nil
                        }
                    // DeviceOrientationPatch's tags follow InterfaceOrientation's order.
                    case (OrigamiInterfaceOrientation.kind, _) where input:
                        switch port.tag {
                        case 101: alias = "startIn"
                        case 102: alias = "portrait"
                        case 103: alias = "landscapeRight"
                        case 104: alias = "landscapeLeft"
                        case 105: alias = "upsideDown"
                        default: alias = nil
                        }
                    case ("origamiDeviceTime", _) where input && port.tag == 3: alias = "enabled"
                    case ("origamiDeviceTime", _) where !input && port.tag == 1: alias = "seconds"
                    case ("origamiDeviceTime", _) where !input && port.tag == 2: alias = "milliseconds"
                    case ("origamiDeviceIdentifier", _) where !input && port.tag == 101: alias = "identifier"
                    case ("origamiDeviceInfo", _) where !input:
                        switch port.tag {
                        case 102: alias = "size"
                        case 112: alias = "scale"
                        case 114: alias = "mouse"
                        case 115: alias = "orientation"
                        case 120: alias = "name"
                        case 127: alias = "appearance"
                        case 128: alias = "safeArea"
                        case 129: alias = "radius"
                        default: alias = nil
                        }
                    case ("keyboardInfo", "appearence"): alias = "appearance"
                    // TextInputInfoOutputPortTags in layer_ports.h.
                    case ("textInputInfo", _) where !input && port.tag == 1001: alias = "editing"
                    case ("textInputInfo", _) where !input && port.tag == 1002: alias = "keyboardType"
                    case (PatchKind.view, _) where input && source.builtin == Self.backdropBlurBuiltin
                        && Self.backdropBlurInput(tag: port.tag) != nil:
                        alias = Self.backdropBlurInput(tag: port.tag)?.property.rawValue
                    case (PatchKind.view, _) where input && port.isLayerEffects && takesLayerEffects(id):
                        alias = LayerProperty.effects.rawValue
                    case (PatchKind.view, _) where input && port.isLayerEffects: continue
                    case (PatchKind.view, _) where input && port.isBlendMode: alias = LayerProperty.blendMode.rawValue
                    // A cable into a Clone Layer's Layer picks the view it mirrors each frame.
                    case (PatchKind.view, _) where input && source.builtin == OrigamiClone.builtin && Self.isCloneSource(port):
                        alias = LayerProperty.cloneLayer.rawValue
                    case (PatchKind.view, "blendmode") where input: continue
                    case (PatchKind.view, _) where input && source.reflectiveProperty(port) != nil:
                        alias = source.reflectiveProperty(port)?.rawValue
                    case (PatchKind.view, _) where normal == "props" || normal == "tintcolor": continue
                    case (PatchKind.view, _) where input && port.outlineProperty != nil:
                        alias = port.outlineProperty?.rawValue
                    case (PatchKind.view, _) where input && shadowProperty(port, at: index) != nil:
                        alias = shadowProperty(port, at: index)?.rawValue
                    case (PatchKind.view, _) where input && source.prototype == "ios.TextField"
                        && Self.textFieldProperty(tag: port.tag) != nil:
                        alias = Self.textFieldProperty(tag: port.tag)?.rawValue
                    // A text's own typography (`textTypography`), by tag; another layer's is not drawn.
                    case (PatchKind.view, _) where input && Self.textTypography[port.tag] != nil && layers[id]?.kind == .text:
                        alias = Self.textTypography[port.tag]?.rawValue
                    case (PatchKind.view, _) where input && Self.textTypography[port.tag] != nil: continue
                    case (PatchKind.view, "background"), (PatchKind.view, "fill"): alias = "fill"
                    case (PatchKind.view, "color") where layers[id]?.kind == .textField:
                        alias = port.tag == 15037 ? "placeholderColor" : "textColor"
                    case (PatchKind.view, "text") where port.tag == 15042: alias = "placeholder"
                    case (PatchKind.view, "fontname"): alias = "fontFamily"
                    case (PatchKind.view, "color"): alias = layers[id]?.kind == .text ? "textColor" : "fill"
                    case (PatchKind.view, "radius"), (PatchKind.view, "cornerradius"): alias = "cornerRadius"
                    case (PatchKind.view, "enable"): alias = "visible"
                    case (PatchKind.view, "position") where input && port.tag == 29: continue
                    case (PatchKind.view, "positiontype"): alias = "absolute"
                    case (PatchKind.view, "xoffset"): alias = "pageOffsetX"
                    case (PatchKind.view, "styleoverride"): alias = "textStyles"
                    case (PatchKind.interaction, _) where source.prototype == "origami.Drag":
                        // attachInputs binds Layer; connectScroll routes the other ports through Drag Position.
                        guard input, port.dragInput == "enabled" else { continue }
                        alias = "enabled"
                    case (PatchKind.interaction, _) where source.builtin == 7500 && port.tag != 0:
                        if input {
                            guard port.tag == 1 else { continue } // attachInputs binds Layer
                            alias = "enabled"
                        } else {
                            guard let output = port.touchOutput(gesture: false) else { continue }
                            alias = output
                        }
                    case (PatchKind.interaction, "enable"): alias = "enabled"
                    case ("origamiTextSubstring", _), ("origamiTextPrefix", _), ("origamiTextSuffix", _),
                         ("origamiTextTransform", _), ("origamiTextReplace", _), ("origamiTextSplitByToken", _):
                        // Text inputs have consecutive tags even when renamed or reordered.
                        let firstTag: UInt64 = source.builtin == 7202 || source.builtin == 7209 ? 10 : 1
                        if input, port.tag >= firstTag, port.tag - firstTag < UInt64(nativePorts.count) {
                            alias = nativePorts[Int(port.tag - firstTag)].id
                        } else {
                            alias = nil
                        }
                    case _ where source.vectorBuiltin != nil:
                        guard let slot = source.vectorIndex(tag: port.tag, input: input, index: index),
                              nativePorts.indices.contains(slot) else { continue }
                        alias = nativePorts[slot].id
                    case ("textStyle", _) where input && port.tag != 0:
                        guard let key = port.textStyleInput else { continue }
                        alias = key
                    case ("textStyle", _), ("textStyles", _):
                        alias = index < nativePorts.count ? nativePorts[index].id : nil
                    case (PatchKind.view, "width"): alias = "strokeWidth"
                    case (PatchKind.view, "padding") where port.subtype == 12: continue
                    case (PatchKind.view, "clipcontent"): alias = "clips"
                    case ("scroll", "x"): alias = "offsetX"
                    case ("scroll", "y"): alias = "offsetY"
                    case ("optionRoute", _) where !input: continue
                    case ("origamiRepeatingPulse", "frequency"): alias = "interval"
                    // HoverPatch.h: labels may be renamed and inputs reordered.
                    case ("origamiHover", "layer") where input && port.tag == 0: continue // attachInputs
                    case ("origamiHover", "hover") where !input && port.tag == 0: alias = "hovering"
                    case ("origamiHover", _) where port.tag != 0:
                        switch (input, port.tag) {
                        case (true, 100): continue // attachInputs
                        case (true, 1): alias = "enabled"
                        case (false, 1001): alias = "hovering"
                        case (false, 1010): alias = "position"
                        default: continue
                        }
                    case ("origamiProgress", _):
                        switch (input, port.tag) {
                        case (true, 1): alias = "start"
                        case (true, 2): alias = "end"
                        case (true, 3): alias = "value"
                        case (false, 100): alias = "progress"
                        default: alias = nil
                        }
                    case ("origamiPopAnimation", "progress"): alias = "value"
                    case ("origamiSmoothValue", "hysterisis"), ("origamiSmoothValue", "hysteresis"): alias = "rising"
                    case ("origamiSpringConverter", "bouciness"): alias = "bounciness"
                    case ("restartPrototype", _) where port.tag == 1: alias = "restart"
                    case ("origamiWait", _) where port.tag == 2: alias = "start"
                    case ("origamiWait", _) where port.tag == 1: alias = "duration"
                    case ("origamiWait", _) where port.tag == 101: alias = "fired"
                    case ("origamiMomentumScrolling", _): alias = Self.momentumScrollingPort(tag: port.tag, input: input)
                    case ("origamiOptionPicker", _) where input:
                        alias = index == 0 ? "option" : "value\(index - 1)"
                    case ("loopBuilder", _):
                        alias = input ? "value\(index)" : (port.tag == 100 || normal == "index" ? "index" : "loop")
                    case ("origamiLoopOverArray", _):
                        alias = input ? "array" : (port.tag == 101 || normal == "index" ? "index" : "value")
                    case ("origamiLoopAny", _) where input:
                        alias = port.tag == 110 || normal == "grouping" ? "grouping" : "loop"
                    case ("origamiLoopFilter", _), ("origamiLoopSelect", _):
                        switch port.tag {
                        case 100, 1000: alias = "loop"
                        case 200: alias = node.kind == "origamiLoopSelect" ? "indices" : "include"
                        case 2000: alias = "index"
                        default: alias = index < nativePorts.count ? nativePorts[index].id : nil
                        }
                    case ("loopJoin", _):
                        // Join inputs are unnamed and all have tag 0. The result's name varies by type.
                        alias = input ? "loop\(index)" : (port.tag == 100 || normal == "index" ? "index" : "loop")
                    case ("origamiLoopAppend", _), ("origamiLoopInsert", _), ("origamiLoopShuffle", _),
                         ("origamiLoopRemoveLast", _), ("origamiLoopRemove", _), ("loopReplace", _), ("origamiLoopDedupe", _):
                        // Diamond serializes all four inputs, even the hidden ones. Never
                        // let an unnamed hidden input take the next visible port by position.
                        switch port.tag {
                        case 100, 1000: alias = "loop"
                        case 200: alias = "value"
                        case 300, 2000: alias = "index"
                        case 400:
                            guard node.kind != "origamiLoopDedupe" else { continue }
                            alias = native.inputs.last?.id
                        default:
                            if input, node.kind == "origamiLoopAppend", normal == "append" {
                                alias = "append"
                            } else {
                                alias = normal == "removelast" ? "remove" : nil
                            }
                        }
                        if input, let alias, !nativePorts.contains(where: { $0.id == alias }) { continue }
                    case ("splitPoint", "w"): alias = "x"
                    case ("splitPoint", "h"): alias = "y"
                    case ("counter", "maximumcount"): alias = "modulus"
                    case ("counter", "jumptonumber"): alias = "jumpTo"
                    case ("clamp", _) where source.valueBounds != nil: alias = input ? "value" : "result"
                    case ("origamiTransition", _), ("transition3D", _), ("transition4D", _):
                        switch port.tag {
                        case 1: alias = "progress"
                        case 2: alias = "start"
                        case 3: alias = "end"
                        case 100: alias = "value"
                        default: alias = nil
                        }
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
                    case ("value", _), ("origamiJSONValue", _), ("origamiValueIndex", _): alias = "value"
                    default: alias = nil
                    }
                    let match = nativePorts.first { port in
                        if let alias { return port.id == alias }
                        return !normal.isEmpty && port.name.lowercased().filter { $0.isLetter || $0.isNumber } == normal
                    }
                    let positional = !isLayer && (normal.isEmpty || (sourcePorts.count == 1 && nativePorts.count == 1))
                    guard let match = match ?? (positional && index < nativePorts.count ? nativePorts[index] : nil) else { continue }
                    // A different tag named “Video” must not bypass the stream adapter,
                    // nor may an unrelated port take a transport control by display name.
                    if input, layers[id]?.kind.hasPlayhead == true {
                        switch LayerProperty(rawValue: match.id) {
                        case .video, .playing, .loops, .volume, .playbackRate, .visible, .time: continue
                        default: break
                        }
                    }
                    mapped[port.id] = match.id
                    if input, !isLayer, match.type == .array,
                       let effects = try layerEffectsLiteral(port, owner: source.name.isEmpty ? (registry.definition(node.kind)?.name ?? node.kind) : source.name,
                                                             connected: connectedInputs.contains(port.id)) {
                        // A LAYER_EFFECTS value a Value patch relays, such as a component's Effects.
                        mutable.inputs[match.id] = effects
                    } else if input, !isLayer, port.isFontValue || (node.kind == "textStyle" && match.id == "font"),
                              let font = try fontLiteral(port),
                              let literal = match.type == .json ? font as Value? : Value.text(OrigamiTextFace.name(from: font)).coerced(to: match.type) {
                        // Value and Text Style keep the whole font, including any axes.
                        mutable.inputs[match.id] = literal
                        if match.id == "font", case .object = font { mutable.origamiTextSource = ["font": font] }
                    } else if input, !isLayer, match.type == .json,
                       node.kind == "origamiHapticPlayer" || node.kind == "origamiHapticiOS" ||
                       (port.isJSONValue && (node.kind == "origamiJSONValue" || node.kind == "origamiOptionPicker" ||
                                             (10000...10107).contains(source.builtin))) {
                        mutable.inputs[match.id] = try jsonLiteral(port)
                    } else if input, node.kind == "transition4D", port.type == 3, port.subtype == 4,
                       let raw = valueTables[port.id] ?? port.defaultTable, let value = try buffer.value(raw) {
                        // Legacy color is a Float4 here. Only COLOR clamps before interpolation.
                        mutable.inputs[match.id] = OrigamiVec4.read(value)
                    } else if input, match.type == .color, node.kind == "origamiTransition" || node.kind == "origamiCombiner",
                              let gradient = try blendGradientLiteral(source, port: port) {
                        mutable.inputs[match.id] = gradient.value
                    } else if input, match.type == .color,
                              node.kind == "origamiCombiner" || node.kind == "origamiTransition" ||
                              (node.kind == "value" && port.type == 3 && port.subtype == 4),
                              let literal = try arithmeticLiteral(port, type: .color) {
                        mutable.inputs[match.id] = literal
                    } else if input, !isLayer, match.type == .array || match.type == .json,
                       port.type == 3, port.subtype != 4, let value = values[port.id] ?? port.defaultValue {
                        // Width and height can arrive as a point, but VEC3 also
                        // needs its stored Z. Leave marker values raw for Unpack.
                        let literal = try value.type == .point ? arrayLiteral(port) ?? value : value
                        mutable.inputs[match.id] = OrigamiVec4.read(literal)
                    } else if input, !isLayer, match.type == .array, port.type == 19 || port.type == 20,
                              let value = values[port.id] ?? port.defaultValue {
                        let pair = OrigamiSpacing.pair(value)
                        mutable.inputs[match.id] = port.type == 19 ? pair.arrayValue[0] : pair
                    } else if input, !isLayer, match.type == .array, port.type == 18 {
                        // A builder or a relay can hold Text Attributes without a cable.
                        mutable.inputs[match.id] = try scalarLiteral(port, builtin: source.builtin)
                    } else if input, match.type == .array, let value = try arrayLiteral(port) {
                        mutable.inputs[match.id] = value
                    } else if input, node.kind == "value", match.type == .number, case let .color(radii)? = values[port.id] ?? port.defaultValue {
                        mutable.inputs[match.id] = .number(radii.red)
                    } else if input, !isLayer, let value = values[port.id] ?? port.defaultValue, let coerced = value.coerced(to: match.type) {
                        if match.type == .text, !match.options.isEmpty, !match.options.contains(coerced.textValue) {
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
            if let content = screenContainerViews[id]?.sublayer {
                let moved = Self.screenContentProperties(material: source.prototype == "material.Screen")
                for port in source.inputs {
                    guard let property = mapped[port.id].flatMap(LayerProperty.init(rawValue:)), moved.contains(property) else { continue }
                    routedInputs[id, default: [:]][port.id] = .init(node: content, port: property.rawValue)
                }
                // Stack and Cap & Baseline have no port of their name on a view: the Screen's
                // own reach its content's (ios.Screen.diamond: Content Stack, Layout Cap & Baseline).
                for port in source.inputs {
                    let property: LayerProperty
                    if port.tag == 41 || port.name == "Stack" { property = .sublayerStacking }
                    else if port.tag == 417 || port.name == "Cap & Baseline" { property = .capBaseline }
                    else { continue }
                    routedInputs[id, default: [:]][port.id] = .init(node: content, port: property.rawValue)
                }
            }
            if source.builtin == 7025 {
                try applyShader(source, id: id, node: &mutable, mapped: &mapped)
            }
            nodes[id] = mutable
            ports[id] = mapped
        }
    }

    private static let screenLayout: Set<LayerProperty> = [
        .fill, .gradient, .layout, .axis, .alignment, .distribution, .spacing,
        .paddingLeft, .paddingRight, .paddingTop, .paddingBottom, .sublayerStacking, .capBaseline,
    ]
    private static let materialLayout = screenLayout.union([.scale, .scaleY, .scaleZ])

    private static func screenContentProperties(material: Bool) -> Set<LayerProperty> {
        material ? materialLayout : screenLayout
    }

    // SF private-use characters need a symbol name when the source font is unavailable.
    private static let systemSymbols = ["\u{1006E4}": "triangle.fill", "\u{100001}": "circle.fill", "\u{1006F7}": "stop.fill"]

    private static func containerChildrenWarning(_ name: String?) -> String {
        "Layers inside the sublayer container “\(name ?? "")” were kept hidden. It shows only the layers placed in its component."
    }

    /// Layers Origami leaves out of the rendered hierarchy stay in the document, in one hidden view,
    /// so nothing the file holds is lost.
    private mutating func unrendered(_ children: [Layer], from id: UInt64, warning: String) -> [Layer] {
        guard !children.isEmpty else { return [] }
        warnings.append(warning)
        var holder = Layer(name: "\(layers[id]?.name ?? "") hidden layers", kind: .view)
        holder.set(.visible, .bool(false))
        holder.children = children
        return [holder]
    }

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
            // A Virtual Sublayer only marks where the instance's layers go (EvalTreeBuilder.cpp, buildEvalLayers).
            if patches[id]?.isVirtualSublayer == true { continue }
            // A 3D Model or 3D Group is an object of the 3D Scene it is in, not a view.
            if let placed = try scene3DHierarchy(child, id: id, depth: depth, ids: ids) {
                result += placed
                continue
            }
            var nested = try scene3DContents(child, id: id, depth: depth + 1, ids: ids)
                ?? hierarchyChildren(child, depth: depth + 1, ids: ids)
            var content = try hierarchyChildren(child, depth: depth + 1, ids: ids, masked: true)
            if let levels = componentChildren[id] {
                // The layers nested under an instance fill its definition's default Sublayer Container,
                // in their order, whatever the container holds itself. Without a container Origami
                // builds none of them (EvalTreeBuilder.cpp, defaultSublayerPlaceholderID). A root that
                // is an instance itself is nested the same way: what its definition places under it
                // fills the next definition's container.
                for instance in levels {
                    let inserted = nested
                    if let slot = instance.slot, slot != id {
                        slotContents[slot] = inserted
                    }
                    var roots = try hierarchyChildren(instance.table, depth: depth + 1, ids: instance.ids)
                    if instance.slot == id {
                        // The definition's only root is the container itself.
                        roots = inserted + unrendered(roots, from: id, warning: Self.containerChildrenWarning(layers[id]?.name))
                    } else if instance.slot == nil {
                        roots += unrendered(inserted, from: id,
                                            warning: "“\(layers[id]?.name ?? "")” has no sublayer container. The layers placed in it were kept hidden.")
                    }
                    nested = roots
                    content += try hierarchyChildren(instance.table, depth: depth + 1, ids: instance.ids, masked: true)
                }
            } else if patches[id]?.builtin == 7008 {
                // A Sublayer Container shows its instance's layers, or none, never children of its own.
                nested = (slotContents.removeValue(forKey: id) ?? [])
                    + unrendered(nested, from: id, warning: Self.containerChildrenWarning(layers[id]?.name))
            }
            if var layer = layers[id] {
                if let container = screenContainers[id] {
                    var sublayer = container.sublayer
                    sublayer.children = nested
                    if let background = container.pushBackground { layer.children.append(background) }
                    layer.children.append(sublayer)
                    nested = []
                }
                if !content.isEmpty {
                    var group = Layer(name: "\(layer.name) mask", kind: .view)
                    group.maskGroup = true
                    // The mask, not an absolute fill behind it, determines the layout
                    // slot. Layout expands the wrapper to the common parent after placement.
                    for property in [LayerProperty.position, .anchor, .size, .widthMode, .heightMode, .margin, .absolute] {
                        group.properties[property] = layer.properties[property]
                    }
                    let fillsParent = group.value(.size).sizeValue == .zero && group.value(.widthMode) == .text("Auto")
                    if fillsParent {
                        group.set(.absolute, .bool(false))
                        group.set(.widthMode, .text("Grow"))
                        group.set(.heightMode, .text("Grow"))
                        for index in content.indices where !content[index].value(.absolute).boolValue {
                            content[index].set(.anchor, .point(.init(x: 0.5, y: 0.5)))
                            content[index].set(.position, .point(.zero))
                        }
                    }
                    if fillsParent && layer.value(.absolute).boolValue {
                        // A growing wrapper takes the layout slot, not the absolute mask's
                        // offset. Keep that offset and its anchor on the mask itself.
                        group.set(.position, .point(.zero))
                        group.set(.anchor, .point(.zero))
                    } else {
                        layer.set(.position, .point(.zero))
                        layer.set(.anchor, .point(.init(x: 0.5, y: 0.5)))
                    }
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
