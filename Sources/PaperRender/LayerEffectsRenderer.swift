import CoreImage
import CoreVideo
import Foundation
import PaperEngine
import QuartzCore

/// A view drawn through its Effects (`LayerProperty.effects`), the way Origami's renderer
/// arranges one (`DRCARenderLayerHostPlan`: content layer effects need a wrapper): an outer
/// layer that stands where the view stands, with its transform, opacity and depth, holds the
/// view's own layer at its origin and, over it, the filtered picture of that layer. Once the
/// picture is made the view's own layer is hidden, so what is on screen, and every picture
/// taken of the tree after it, shows the view filtered.
///
/// The filters are those Origami names, applied in the order of the chain as Core Animation
/// applies a layer's `filters`: `CIGaussianBlur` with its `inputRadius` in points (and Hard
/// Edges keeping the blur inside the picture's edges), `CIColorControls`, `CIHueAdjust`,
/// `CIColorInvert` and `CISepiaTone` with the one input each entry sets.
///
/// A Video or Lottie view is filtered the same way, frame by frame: its picture is drawn
/// again each time the frame at its playhead changes.
final class LayerEffectsHost {
    let wrapper = CALayer()
    /// The filtered picture, over the view's own layer.
    let output = CALayer()
    private static let context = CIContext(options: [.cacheIntermediates: false])
    /// For a video a player plays: the layer it puts its frames on, as IOSurfaces, which an
    /// offscreen `render(in:)` leaves out, and the frame showing there now. While the
    /// picture is taken, that frame stands in on the layer as an image.
    var liveFrame: (picture: CALayer, buffer: () -> CVPixelBuffer?)?
    /// The chain and scale of the last picture made, so a frame that arrives between
    /// renders (a player's first frame, or the one after a seek) can be filtered too.
    private var last: (chain: [LayerEffect], scale: CGFloat)?
    var maskProvider: ((String) -> CGImage?)?

    init() {
        wrapper.masksToBounds = false
        output.contentsGravity = .resize
        // The tree is drawn top down, and a picture taken of it is the other way up.
        output.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
    }

    /// Takes over where `content` stands and puts `content` at the wrapper's origin, shown
    /// until this frame's picture replaces it. Called each frame after the view's layer is
    /// brought up to date, which places it again.
    func host(_ content: CALayer, name: String) {
        wrapper.name = name
        wrapper.bounds = CGRect(origin: .zero, size: content.bounds.size)
        wrapper.anchorPoint = content.anchorPoint
        wrapper.anchorPointZ = content.anchorPointZ
        wrapper.position = content.position
        wrapper.zPosition = content.zPosition
        wrapper.transform = content.transform
        wrapper.opacity = content.opacity
        #if os(macOS)
        // Blend the filtered picture against its siblings, not the input against an empty wrapper.
        wrapper.compositingFilter = content.compositingFilter
        content.compositingFilter = nil
        #endif
        content.anchorPoint = .zero
        content.anchorPointZ = 0
        content.position = .zero
        content.zPosition = 0
        content.transform = CATransform3DIdentity
        content.opacity = 1
        content.isHidden = false
        if let sublayers = wrapper.sublayers, sublayers.count == 2, sublayers[0] === content, sublayers[1] === output { return }
        wrapper.sublayers = [content, output]
    }

    /// Draws the view's layer at `scale` pixels per point, runs the picture through `chain`
    /// and shows it in place of the layer.
    func draw(_ chain: [LayerEffect], scale: CGFloat) {
        guard let content = wrapper.sublayers?.first, content !== output else { return }
        last = (chain, scale)
        // A blur without hard edges spreads three of its radii past what it blurs.
        let spread = chain.reduce(0.0) { reach, effect in
            if effect.kind == .blur && !effect.hardEdges { return reach + max(effect.amount, 0) * 3 }
            if effect.filter == "DiamondDistanceField" { return reach + DiamondDistanceField(effect, scale: 1).reach }
            return reach + Self.diamondChannelsReach(effect)
        }
        let area = Self.extent(of: content).insetBy(dx: -CGFloat(spread).rounded(.up), dy: -CGFloat(spread).rounded(.up))
        let side = max(area.width, area.height)
        let wanted = scale.isFinite && scale > 0 ? scale : 1
        let pixels = side.isFinite && side > 0 ? min(wanted, CGFloat(PerspectiveSnapshot.maxDimension - 1) / side) : wanted
        let width = (area.width * pixels).rounded(.up), height = (area.height * pixels).rounded(.up)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Hidden after the last picture; drawn again between renders, it is shown for this one.
        content.isHidden = false
        var replaced: (picture: CALayer, contents: Any?)?
        if let live = liveFrame, let contents = live.picture.contents,
           CFGetTypeID(contents as CFTypeRef) != CGImage.typeID, let buffer = live.buffer() {
            let frame = CIImage(cvPixelBuffer: buffer)
            if let image = Self.context.createCGImage(frame, from: frame.extent) {
                replaced = (live.picture, contents)
                live.picture.contents = image
            }
        }
        defer { if let replaced { replaced.picture.contents = replaced.contents } }
        guard area.origin.x.isFinite, area.origin.y.isFinite, width.isFinite, height.isFinite, width >= 1, height >= 1,
              let context = CGContext(
                  data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: Int(width) * 4,
                  space: ShaderSurface.colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else {
            // Nothing to draw: the view covers no pixel.
            output.contents = nil
            content.isHidden = true
            return
        }
        context.scaleBy(x: pixels, y: pixels)
        context.translateBy(x: -area.minX, y: -area.minY)
        PerspectiveSnapshot.render(content, in: context, scale: pixels, colorSpace: ShaderSurface.colorSpace)
        guard let picture = context.makeImage() else { return }
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        // A mask covers the view, not the padding for a shadow or another filter.
        let bounds = content.bounds.offsetBy(dx: -area.minX, dy: -area.minY)
            .applying(CGAffineTransform(scaleX: pixels, y: pixels))
        let filtered = Self.apply(chain, to: CIImage(cgImage: picture), pixelsPerPoint: pixels,
                                  maskBounds: bounds, maskProvider: maskProvider).cropped(to: extent)
        output.frame = area
        output.contents = Self.context.createCGImage(filtered, from: extent, format: .RGBA8, colorSpace: ShaderSurface.colorSpace)
        content.isHidden = true
    }

    /// Filters the view's picture again, as the last render did: for a new frame a player
    /// put on it between renders. Nothing before the first picture.
    func redraw() {
        guard let last else { return }
        draw(last.chain, scale: last.scale)
    }

    /// `image` through each effect of `chain` Tango draws, first to last. A blur's radius is
    /// in points, `pixelsPerPoint` of the image's pixels each.
    static func apply(_ chain: [LayerEffect], to image: CIImage, pixelsPerPoint: CGFloat,
                      maskBounds: CGRect? = nil, maskProvider: ((String) -> CGImage?)? = nil) -> CIImage {
        let pictureRect = image.extent
        let maskRect = maskBounds ?? image.extent
        var image = image
        for effect in chain where effect.isDrawn {
            guard let kind = effect.kind else {
                switch LayerEffect.Diamond.Drawing(effect.filter) {
                case .color: image = diamondColor(effect, to: image, pixelsPerPoint: pixelsPerPoint)
                case .channels: image = diamondChannels(effect, to: image, pixelsPerPoint: pixelsPerPoint)
                case .curves: image = DiamondCurvesKernel.map(effect, image)
                case .distanceField:
                    image = DiamondDistanceField(effect, scale: pixelsPerPoint)
                        .apply(to: image.cropped(to: pictureRect), bounds: maskRect, context: context)
                case .lut: image = DiamondLUT.apply(effect, to: image, provider: maskProvider)
                case .luminanceMap:
                    guard effect.amount > 0, let name = effect.imageAsset, let map = maskProvider?(name) else { continue }
                    let row = CGRect(x: 0, y: map.height / 2, width: map.width, height: 1)
                    let gradient = CIImage(cgImage: map).cropped(to: row)
                        .transformed(by: CGAffineTransform(translationX: 0, y: -row.minY))
                    image = diamondLuminance(image, gradient: gradient, amount: effect.amount)
                case .luminanceCurveMap:
                    guard effect.amount > 0,
                          let gradient = DiamondCurvesKernel.gradient(effect.parameters["inputValues"]) else { continue }
                    image = diamondLuminance(image, gradient: gradient, amount: effect.amount)
                case .chromaticMap:
                    guard effect.amount > 0, let name = effect.imageAsset else { continue }
                    let shift = DiamondChannels.offset(effect.parameters["inputOffset"], scale: pixelsPerPoint)
                    guard shift != .zero, let mask = maskProvider?(name) else { continue }
                    let map = maskImage(mask, bounds: maskRect)
                    image = chromaticMap(image, shift: shift, mask: map, amount: min(effect.amount, 1))
                case .variableBlur, .displacement:
                    guard effect.amount != 0, effect.amount > 0 || effect.filter == "DiamondDisplacementMap",
                          let name = effect.imageAsset, let mask = maskProvider?(name) else { continue }
                    image = diamondMasked(effect, image, mask, bounds: maskRect, pixelsPerPoint: pixelsPerPoint)
                case nil: break
                }
                continue
            }
            switch kind {
            case .blur:
                let radius = effect.amount * Double(pixelsPerPoint)
                guard radius > 0 else { continue }
                if effect.hardEdges {
                    // The edge pixels carry on past the edges, so nothing clear is blurred in.
                    let extent = image.extent
                    image = image.clampedToExtent()
                        .applyingFilter(kind.filter, parameters: [kind.input: radius])
                        .cropped(to: extent)
                } else {
                    image = image.applyingFilter(kind.filter, parameters: [kind.input: radius])
                }
            case .invert:
                image = image.applyingFilter(kind.filter)
            case .brightness, .contrast, .saturation, .hueRotate, .sepia:
                image = image.applyingFilter(kind.filter, parameters: [kind.input: effect.amount])
            }
        }
        return image
    }

    /// Where `layer` draws, in its own coordinates: its bounds, its stroke and shadow, and,
    /// unless it clips them, the views in it.
    static func extent(of layer: CALayer) -> CGRect {
        var reach = layer.borderWidth
        var box = layer.bounds
        if let shape = layer as? CAShapeLayer {
            if shape.strokeColor != nil { reach += shape.lineWidth / 2 }
            if let path = shape.path, !path.isEmpty { box = box.union(path.boundingBoxOfPath) }
        }
        if layer.shadowOpacity > 0 {
            reach += layer.shadowRadius * 2 + max(abs(layer.shadowOffset.width), abs(layer.shadowOffset.height))
        }
        if reach.isFinite, reach > 0 { box = box.insetBy(dx: -reach, dy: -reach) }
        guard !layer.masksToBounds else { return box }
        for child in layer.sublayers ?? [] where !child.isHidden {
            let inner = layer.convert(extent(of: child), from: child)
            if inner.origin.x.isFinite, inner.origin.y.isFinite, inner.width.isFinite, inner.height.isFinite {
                box = box.union(inner)
            }
        }
        return box
    }
}
