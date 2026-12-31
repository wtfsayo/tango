import Foundation
import PaperModel

/// Imports Figma REST file/node responses and the companion plugin's selection export.
/// The result is an ordinary editable Tango document (product spec 7.9).
public nonisolated enum FigmaImport {
    public enum ImportError: Error, LocalizedError {
        case tooLarge, invalidDocument, tooManyLayers
        public var errorDescription: String? {
            switch self {
            case .tooLarge: "The Figma export exceeds the import size limit."
            case .invalidDocument: "This is not a supported Figma export."
            case .tooManyLayers: "The Figma export has too many layers or is nested too deeply."
            }
        }
    }

    public static func load(_ data: Data) throws -> (package: DocumentPackage, warnings: [String]) {
        guard data.count <= 64 * 1024 * 1024 else { throw ImportError.tooLarge }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ImportError.invalidDocument }
        var importer = Importer()
        let roots: [[String: Any]]
        if let selection = json["selection"] as? [[String: Any]] {
            roots = selection
        } else if let document = json["document"] as? [String: Any] {
            roots = [document]
        } else if let nodes = json["nodes"] as? [String: Any] {
            roots = nodes.keys.sorted().compactMap { (nodes[$0] as? [String: Any])?["document"] as? [String: Any] }
        } else if json["type"] is String {
            roots = [json]
        } else {
            throw ImportError.invalidDocument
        }
        guard !roots.isEmpty else { throw ImportError.invalidDocument }
        if let embedded = json["images"] as? [String: String] {
            for key in embedded.keys.sorted() {
                guard key.count <= 256, let encoded = embedded[key], encoded.utf8.count <= 32 * 1024 * 1024,
                      let bytes = Data(base64Encoded: encoded), !bytes.isEmpty else {
                    importer.warnings.append("Image \(key) could not be decoded.")
                    continue
                }
                let name = "figma-\(importer.assets.count + 1).png"
                importer.assets[name] = bytes
                importer.images[key] = name
            }
        }
        var layers: [Layer] = []
        for root in roots { layers += try importer.convert(root, parentX: 0, parentY: 0, depth: 0) }
        guard !layers.isEmpty else { throw ImportError.invalidDocument }
        // Figma selections can be far from the origin of their canvas. Keep their relative positions.
        let minX = layers.map { $0.value(.position).pointValue.x }.min() ?? 0
        let minY = layers.map { $0.value(.position).pointValue.y }.min() ?? 0
        var maxX = 0.0, maxY = 0.0
        for index in layers.indices {
            let position = layers[index].value(.position).pointValue
            let size = layers[index].value(.size).sizeValue
            let x = (position.x - minX).clampedFinite, y = (position.y - minY).clampedFinite
            layers[index].set(.position, .point(Point2(x: x, y: y)))
            maxX = max(maxX, (x + size.width).clampedFinite)
            maxY = max(maxY, (y + size.height).clampedFinite)
        }
        let screen = Layer(name: (json["name"] as? String) ?? "Figma Import", kind: .screen,
                           properties: [.size: .size(Size2(width: max(1, maxX), height: max(1, maxY)))], children: layers)
        return (DocumentPackage(document: PaperModel.Document(screen: screen), assets: importer.assets), importer.warnings)
    }
}

private nonisolated struct Importer {
    var warnings: [String] = []
    var assets: [String: Data] = [:]
    var images: [String: String] = [:]
    var count = 0

    mutating func convert(_ node: [String: Any], parentX: Double, parentY: Double, depth: Int) throws -> [Layer] {
        count += 1
        guard count <= 10_000, depth <= 128 else { throw FigmaImport.ImportError.tooManyLayers }
        let type = node["type"] as? String ?? "UNKNOWN"
        if type == "DOCUMENT" || type == "CANVAS" {
            var result: [Layer] = []
            for child in node["children"] as? [[String: Any]] ?? [] {
                result += try convert(child, parentX: 0, parentY: 0, depth: depth + 1)
            }
            return result
        }
        let name = node["name"] as? String ?? type.capitalized
        let box = node["absoluteBoundingBox"] as? [String: Any]
        let x = number(box?["x"], fallback: number(node["x"]) + parentX)
        let y = number(box?["y"], fallback: number(node["y"]) + parentY)
        let width = max(0, number(box?["width"], fallback: number(node["width"])))
        let height = max(0, number(box?["height"], fallback: number(node["height"])))
        let raster = node["rasterImageRef"] as? String
        let isVector = ["VECTOR", "BOOLEAN_OPERATION", "STAR", "POLYGON", "LINE"].contains(type)
        let imagePaint = (node["fills"] as? [[String: Any]] ?? []).last { ($0["visible"] as? Bool) != false && ($0["type"] as? String) == "IMAGE" }
        let imageKey = raster ?? (imagePaint?["imageRef"] as? String) ?? (imagePaint?["imageHash"] as? String)
        let imageName = imageKey.flatMap { images[$0] }
        let kind: LayerKind = type == "TEXT" ? .text : type == "ELLIPSE" ? .ellipse : (imageName != nil && (isVector || (node["children"] as? [Any] ?? []).isEmpty)) ? .image : .view
        var props: [LayerProperty: Value] = [
            .position: .point(Point2(x: (x - parentX).clampedFinite, y: (y - parentY).clampedFinite)),
            .size: .size(Size2(width: width, height: height)),
            .opacity: .number(clamp(number(node["opacity"], fallback: 1))),
            .visible: .bool((node["visible"] as? Bool) != false)
        ]
        if let imageName { props[.image] = .text(imageName) }
        if let imagePaint {
            props[.contentMode] = .text((imagePaint["scaleMode"] as? String) == "FIT" ? "Fit" : "Fill")
            if imageName == nil { warnings.append("\(name): image data is missing; export with the Tango Figma plugin.") }
            if kind == .text { warnings.append("\(name): image-filled text is not supported.") }
        }
        let fills = (node["fills"] as? [[String: Any]] ?? []).filter { ($0["visible"] as? Bool) != false }
        if fills.count > 1 { warnings.append("\(name): multiple fills were reduced to one.") }
        if let paint = fills.last, (paint["type"] as? String) == "SOLID", let color = color(paint) {
            props[kind == .text ? .textColor : .fill] = .color(color)
        } else if fills.contains(where: { ($0["type"] as? String)?.hasPrefix("GRADIENT") == true }) {
            warnings.append("\(name): gradient fill is not supported.")
        }
        if let stroke = (node["strokes"] as? [[String: Any]])?.first(where: { ($0["visible"] as? Bool) != false }), let color = color(stroke) {
            props[.strokeColor] = .color(color)
            props[.strokeWidth] = .number(max(0, number(node["strokeWeight"])))
            if (node["strokeAlign"] as? String) != nil && (node["strokeAlign"] as? String) != "CENTER" { warnings.append("\(name): stroke alignment is approximated.") }
        }
        if let radius = node["cornerRadius"] as? NSNumber { props[.cornerRadius] = .number(max(0, number(radius))) }
        if node["rectangleCornerRadii"] != nil { warnings.append("\(name): individual corner radii are not supported.") }
        if let rotation = node["rotation"] as? NSNumber, rotation.doubleValue.isFinite, rotation.doubleValue != 0 {
            props[.rotation] = .number(-rotation.doubleValue)
            warnings.append("\(name): rotated bounds and transform are approximated.")
        }
        if (node["clipsContent"] as? Bool) == true { props[.clips] = .bool(true) }
        if let blend = node["blendMode"] as? String, blend != "NORMAL" && blend != "PASS_THROUGH" { warnings.append("\(name): blend mode \(blend) is not supported.") }
        if (node["isMask"] as? Bool) == true { warnings.append("\(name): masks are not supported.") }
        if let effects = node["effects"] as? [[String: Any]], effects.contains(where: { ($0["visible"] as? Bool) != false }) { warnings.append("\(name): effects are not imported.") }
        if type == "TEXT" {
            props[.text] = .text(node["characters"] as? String ?? "")
            let style = node["style"] as? [String: Any] ?? node
            if let family = style["fontFamily"] as? String { props[.fontFamily] = .text(family) }
            if style["fontSize"] != nil { props[.fontSize] = .number(max(0, number(style["fontSize"]))) }
            if style["fontWeight"] != nil { props[.fontWeight] = .number(number(style["fontWeight"], fallback: 400)) }
            if let font = style["fontStyle"] as? String { props[.italic] = .bool(font.localizedCaseInsensitiveContains("italic")) }
            if let alignment = style["textAlignHorizontal"] as? String { props[.textAlignment] = .text(alignment == "CENTER" ? "Center" : alignment == "RIGHT" ? "Right" : "Left") }
            if let overrides = node["characterStyleOverrides"] as? [Int], overrides.contains(where: { $0 != 0 }) { warnings.append("\(name): mixed text styles were reduced to one style.") }
        }
        if let mode = node["layoutMode"] as? String, mode == "HORIZONTAL" || mode == "VERTICAL" {
            props[.layout] = .text("Stack")
            props[.axis] = .text(mode == "HORIZONTAL" ? "Horizontal" : "Vertical")
            props[.spacing] = .number(number(node["itemSpacing"]))
            for (key, property) in [("paddingTop", LayerProperty.paddingTop), ("paddingBottom", .paddingBottom), ("paddingLeft", .paddingLeft), ("paddingRight", .paddingRight)] {
                if node[key] != nil { props[property] = .number(max(0, number(node[key]))) }
            }
            if let align = node["counterAxisAlignItems"] as? String { props[.alignment] = .text(align == "CENTER" ? "Center" : align == "MAX" ? "End" : "Start") }
            if let align = node["primaryAxisAlignItems"] as? String { props[.distribution] = .text(align == "CENTER" ? "Center" : align == "MAX" ? "End" : align == "SPACE_BETWEEN" ? "Space Between" : "Start") }
            if (node["layoutWrap"] as? String) == "WRAP" { warnings.append("\(name): wrapped auto layout is not supported.") }
        }
        for (key, property) in [("layoutSizingHorizontal", LayerProperty.widthMode), ("layoutSizingVertical", .heightMode)] {
            if let sizing = node[key] as? String { props[property] = .text(sizing == "FILL" ? "Grow" : sizing == "HUG" ? "Auto" : "Fixed") }
        }
        if (node["layoutPositioning"] as? String) == "ABSOLUTE" { props[.absolute] = .bool(true) }
        var children: [Layer] = []
        if kind.canHaveChildren {
            if let imageName, imagePaint != nil {
                children.append(Layer(name: "\(name) image fill", kind: .image, properties: [
                    .image: .text(imageName), .size: .size(Size2(width: width, height: height)),
                    .absolute: .bool(true), .contentMode: props[.contentMode] ?? .text("Fill")
                ]))
                warnings.append("\(name): image fill is represented by a separate image view.")
            }
            for child in node["children"] as? [[String: Any]] ?? [] { children += try convert(child, parentX: x, parentY: y, depth: depth + 1) }
        }
        var layer = Layer(name: name, kind: kind, properties: props, children: children)
        if isVector {
            if let geometry = node["fillGeometry"] ?? node["vectorPaths"], JSONSerialization.isValidJSONObject(geometry),
               let data = try? JSONSerialization.data(withJSONObject: geometry, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) {
                layer.source = text
            }
            warnings.append("\(name): vector paths are not editable\(imageName == nil ? " and no raster preview was provided" : "; a raster preview is shown").")
        } else if !["FRAME", "GROUP", "COMPONENT", "INSTANCE", "COMPONENT_SET", "SECTION", "RECTANGLE", "ELLIPSE", "TEXT"].contains(type) {
            warnings.append("\(name): unsupported Figma layer type \(type) was imported as a view.")
        }
        return [layer]
    }

    func number(_ value: Any?, fallback: Double = 0) -> Double {
        guard let value = value as? NSNumber, value.doubleValue.isFinite else { return fallback }
        return min(1_000_000, max(-1_000_000, value.doubleValue))
    }
    func clamp(_ n: Double) -> Double { min(1, max(0, n)) }
    func color(_ paint: [String: Any]) -> ColorValue? {
        guard (paint["type"] as? String) == "SOLID", let c = paint["color"] as? [String: Any] else { return nil }
        return ColorValue(red: clamp(number(c["r"])), green: clamp(number(c["g"])), blue: clamp(number(c["b"])), alpha: clamp(number(c["a"], fallback: 1) * number(paint["opacity"], fallback: 1)))
    }
}
