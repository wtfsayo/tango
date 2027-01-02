import class AVFoundation.AVPlayerItem
import CoreImage
import CoreText
import Foundation
import Metal
import PaperEngine
import PaperModel
import QuartzCore
import struct SwiftUI.RoundedRectangle
import struct SwiftUI.UnevenRoundedRectangle

#if canImport(AppKit)
import AppKit
typealias PlatformFont = NSFont
private typealias PlatformColor = NSColor
#else
import UIKit
typealias PlatformFont = UIFont
private typealias PlatformColor = UIColor
#endif

/// Draws a resolved layer tree with Core Animation.
///
/// The renderer keeps one `CALayer` per document layer and updates it in place each frame.
/// It is used both by the Canvas (static document values) and the Viewer (live values).
public final class LayerRenderer {
    /// Add this to a host layer and give it the host's bounds. Its coordinate space is
    /// y-down, matching the document.
    public let rootLayer = CALayer()
    /// Holds the screen. Moved and scaled by `setViewport`.
    private let contentLayer = CALayer()
    /// A loop can show one document layer several times; each repetition has its own CALayer.
    private struct Key: Hashable {
        let id: LayerID
        let instance: Int
    }

    private var layers: [Key: CALayer] = [:]
    /// Width of the screen being rendered: Origami's perspective divides by it.
    private var screenWidth: CGFloat = 0
    /// Captures one rendered instance of a view in its own coordinate space. A view shown
    /// once is the same at every index, as Origami's layer path of a view outside the loop is;
    /// a repeated view with no such instance captures nothing.
    public func snapshot(layer id: LayerID, instance: Int = 0) -> CGImage? {
        var key = Key(id: id, instance: max(instance, 0))
        if key.instance > 0, layers[key] == nil, layers[Key(id: id, instance: 1)] == nil {
            key = Key(id: id, instance: 0)
        }
        // A view drawn through its Effects is captured filtered.
        guard let layer = effectHosts[key]?.wrapper ?? layers[key] else { return nil }
        finishGPUWork()
        let width = (layer.bounds.width * safeContentsScale).rounded(.up)
        let height = (layer.bounds.height * safeContentsScale).rounded(.up)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1, width <= 4096, height <= 4096,
              let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                      bytesPerRow: Int(width) * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.scaleBy(x: safeContentsScale, y: safeContentsScale)
        PerspectiveSnapshot.render(layer, in: context, scale: safeContentsScale, colorSpace: CGColorSpaceCreateDeviceRGB())
        return context.makeImage()
    }
    /// Preserves perspective and fixed-path shadows without changing the live layer tree.
    public func renderSnapshot(of layer: CALayer, in context: CGContext, scale: CGFloat, colorSpace: CGColorSpace) {
        PerspectiveSnapshot.render(layer, in: context, scale: scale, colorSpace: colorSpace)
    }
    private var kinds: [Key: LayerKind] = [:]
    /// For a view that clips its content and also casts a shadow: the layer inside it that
    /// does the clipping. Clipping the view's own layer would cut the shadow off too.
    private var clippers: [Key: CALayer] = [:]
    /// For a layer whose corners round only some corners: the shape that clips it.
    /// Offscreen `CALayer.render(in:)` ignores maskedCorners, so partial masks are drawn
    /// as a path or a mask layer instead.
    private var cornerMasks: [Key: CAShapeLayer] = [:]
    /// When a mask group and partial corners both clip a view, the group's mask sits in a
    /// layer the corner shape masks, so both apply.
    private var maskContainers: [Key: CALayer] = [:]
    /// A separate outline for adjusted borders and strokes above gradient fills.
    private var borders: [Key: CAShapeLayer] = [:]
    private var strokeGradients: [Key: OrigamiGradientLayer] = [:]
    /// For a shader view: the pictures it is drawn through. The views inside it are not on
    /// screen themselves; they are drawn into a picture the shader reads.
    private var surfaces: [Key: ShaderSurface] = [:]
    /// For views that extensions draw: the layer showing the drawing, and which drawing
    /// at what size it shows, so a picture is made again only when one of them changed.
    private var drawings: [Key: (layer: CALayer, stamp: Int, size: CGSize, scale: CGFloat)] = [:]
    /// For scene views: what draws the scene, whose picture lies under the views inside.
    private var scenes: [Key: SceneSurface] = [:]
    /// The scene views of the tree being rendered. They are drawn before anything that
    /// reads the picture of the tree: a shader view they are in, a blur over them.
    private var pendingScenes: [(surface: SceneSurface, scene: SceneUse, size: CGSize)] = []
    /// For imported Origami particle layers: a picture of the particles under the view's children.
    private var particles: [Key: OrigamiParticleSurface] = [:]
    private var pendingParticles: [(surface: OrigamiParticleSurface, settings: OrigamiParticleSettings, time: Double, image: String, layer: CALayer)] = []
    /// For video views: the layer showing the picture, a glyph for when there is none,
    /// what the view plays and, in a Viewer that plays video, its player.
    final class VideoEntry {
        let picture: CALayer
        let glyph = CALayer()
        var source = ""
        var player: VideoPlayer?
        var animation: LottieSurface?
        var inlineAnimation: OrigamiLottie?
        /// While the view is drawn through its Effects: what filters its frames.
        weak var effects: LayerEffectsHost?

        init(preview: CALayer?) {
            picture = preview ?? CALayer()
            picture.masksToBounds = true
            glyph.contentsGravity = .center
            picture.sublayers = [glyph]
        }
    }

    private var videos: [Key: VideoEntry] = [:]
    /// For views drawn through their Effects: the layer that stands in their place and shows
    /// them filtered (`LayerEffectsHost`).
    private var effectHosts: [Key: LayerEffectsHost] = [:]
    /// The views drawn through their Effects in the tree being rendered, each with the
    /// `visits` count once everything in it was visited: filtered after what is in it.
    private var pendingEffects: [(host: LayerEffectsHost, chain: [LayerEffect], order: Int)] = []
    /// For views that blur what is behind them: the layer under the view's children that
    /// shows the blurred picture with the view's fill over it.
    private var backdrops: [Key: CALayer] = [:]
    /// An imported ios.Screen keeps the Push backdrop under its content even after
    /// the edge shadow has faded out (`ResolvedLayer.importedPush`).
    package final class PushDecoration {
        package let backdrop = CALayer()
        package let shadow = CALayer()
        package let fill = CALayer()
        let gradient = CAGradientLayer()

        /// Local opacities before Core Animation rounds them to Float.
        package fileprivate(set) var backdropOpacity = 0.0 {
            didSet { backdrop.opacity = Float(backdropOpacity) }
        }
        package fileprivate(set) var shadowOpacity = 0.0 {
            didSet { shadow.opacity = Float(shadowOpacity) }
        }
        package let fillOpacity = 1.0
        fileprivate var active = false

        fileprivate init() {
            backdrop.name = "Push Background"
            backdrop.backgroundColor = ColorValue.black.cgColor
            backdrop.masksToBounds = true
            // The two separate clips matter when the edge crosses a fractional pixel.
            shadow.name = "Push Gradient"
            shadow.masksToBounds = true
            fill.name = "Gradient Fill"
            fill.masksToBounds = true
            fill.opacity = Float(fillOpacity)
            gradient.colors = [ColorValue(white: 0, alpha: ImportedPush.edgeAlpha).cgColor, ColorValue.clear.cgColor]
            gradient.locations = [0, 1]
            gradient.startPoint = CGPoint(x: 1, y: 0.5)
            gradient.endPoint = CGPoint(x: 0, y: 0.5)
            fill.addSublayer(gradient)
            shadow.addSublayer(fill)
        }
    }
    private var pushes: [Key: PushDecoration] = [:]
    /// An imported origami.Shimmer draws like its source: an opaque Base Fill whose layer
    /// opacity carries the fill's alpha, and the band as two clipped slopes, each holding a
    /// two-stop Gradient Fill from the default black Start Color to the edited clear End Color.
    private final class ShimmerLayers {
        let base = CALayer()
        let down = CALayer()
        let downFill = CAGradientLayer()
        let up = CALayer()
        let upFill = CAGradientLayer()

        init() {
            let colors = [ColorValue.black.cgColor, ColorValue.clear.cgColor]
            let locations = [NSNumber(value: 0.0), NSNumber(value: 1.0)]
            for (slope, fill, start, end) in [(down, downFill, 0.0, 1.0), (up, upFill, 1.0, 0.0)] {
                slope.masksToBounds = true
                fill.colors = colors
                fill.locations = locations
                fill.startPoint = CGPoint(x: start, y: 0.5)
                fill.endPoint = CGPoint(x: end, y: 0.5)
                slope.addSublayer(fill)
            }
        }
    }
    private var shimmers: [Key: ShimmerLayers] = [:]
    /// For a view with a gradient of two stops or more: the layer that draws it in place of
    /// the fill (`OrigamiGradientLayer`).
    private var gradients: [Key: OrigamiGradientLayer] = [:]
    /// The blurring views of the tree being rendered, each with its place in `visits`.
    private var pendingBackdrops: [(view: CALayer, backdrop: CALayer, radius: CGFloat, saturation: CGFloat, sampling: CGFloat, order: Int)] = []
    /// How many views `sync` has visited in the tree being rendered: a view is visited
    /// before the views in it and after the views before it, so a lower count is further back.
    private var visits = 0
    private static let blurContext = CIContext(options: [.cacheIntermediates: false])
    /// The shader views of the tree being rendered, innermost first, so that one inside
    /// another is drawn before the outer one reads it; each with its place in `visits`.
    private var pendingShaders: [(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)] = []
    /// How far past a shader view the picture of what is behind it reaches, so glass can
    /// bend what is beside it into view.
    static let behindMargin: CGFloat = 32
    /// The widest shadow drawn: Core Animation blurs a far wider one over the whole layer
    /// tree, every frame.
    public static let maxShadowRadius = 200.0
    /// The most pixels per point the picture of what is behind a shader view is taken at.
    /// One pixel per point is enough for the broad blur under glass. The
    /// foreground and the shader itself still use the full display scale.
    static let behindScale: CGFloat = 1
    /// Allows benchmarks to run the same frame through the bitmap fallback.
    var usesMetalBackdrop = true

    /// Pixels per point for text and shapes; set to backing scale × zoom.
    public var contentsScale: CGFloat = 2
    /// Looks up image data for image layers by asset name.
    public var imageProvider: ((String) -> CGImage?)?
    /// The frames of an animated GIF a document asset holds, by name, for imported Image
    /// views: they play over the still `imageProvider` gives while `playsVideo` is on.
    /// Without one, or for any other picture, the view shows its still.
    package var animatedImageProvider: ((String) -> AnimatedImage?)?
    /// Only document assets, not the host's transient photos or external media.
    package var effectMaskProvider: ((String) -> CGImage?)?
    /// Pictures generated by the host (notably snapshots) carry their own point scale.
    package var imageScaleProvider: ((String) -> Double?)?
    private var imageScales: [String: Double]?
    /// Supplies the live picture for Camera views. Without one they show a placeholder.
    public var cameraLayerProvider: (() -> CALayer?)?
    /// Finds the file or web address a Video view's `video` names. Without one, or for a
    /// name it does not know, the view shows a placeholder.
    public var videoURL: ((String) -> URL?)?
    package var onStreamChange: (() -> Void)?
    public var animationData: ((String) -> Data?)?
    /// Only live playback can choose a cheaper moving frame for Automatic.
    public var movingPreview = false
    public private(set) var needsRefinement = false
    /// A live Viewer may defer file models. Snapshots keep the synchronous default.
    public var loadsModelsInBackground = false
    public private(set) var sceneModels: [String: SceneSpace.Model] = [:]
    private var currentModels: [URL: SceneModels.Model] = [:]
    private var usedModels: Set<URL> = []
    /// Looks up a file model by asset name.
    public var modelURL: ((String) -> URL?)?
    /// Finds the HDRI a scene's Environment names when it is not a preset: a Poly Haven
    /// HDRI or a `.hdr` asset. Without one, or until its file is here, the scene stands in
    /// the Studio.
    public var environmentURL: ((String) -> URL?)?
    /// Shader textures and individual scene maps are local document assets only.
    public var shaderTextureURL: ((String) -> URL?)?
    /// Finds the maps a scene object's Texture names (a Poly Haven texture's three, or a
    /// picture asset as its color), and those of a Poly Haven model. Without one, or until
    /// its files are here, the object has its own color.
    public var textureFiles: ((String) -> PolyHaven.TextureSet<URL>?)?
    /// Finds a Poly Haven model's own normal and ARM maps, by the model's name.
    public var modelMaps: ((String) -> PolyHaven.TextureSet<URL>?)?
    /// Whether videos are played, with sound, as in the Viewer. Otherwise each frame shows
    /// the picture at the playhead, made at once from the file, and a video from the web
    /// shows a placeholder: pictures made this way are the same every time and never
    /// reach the network.
    public var playsVideo = false {
        didSet {
            guard playsVideo != oldValue else { return }
            // A hidden player also stops its display link, so there may be no next render.
            if !playsVideo {
                for case let picture as ImageLayer in layers.values {
                    if let image = picture.animated { picture.animate(image, playing: false) }
                }
            }
            for entry in videos.values {
                entry.player?.stop()
                entry.player = nil
            }
        }
    }
    /// Told how long a video is once that is known, by its `video` value: the runtime
    /// needs it to loop or stop at the end.
    public var onVideoDuration: ((String, Double) -> Void)?
    /// Told a video's natural width and height once that is known, by its `video` value.
    public var onVideoSize: ((String, Size2) -> Void)?
    /// Called when the video a `video` value names cannot be played.
    public var onVideoFailure: ((String) -> Void)?

    /// Whether the root is flipped to make its coordinates y-down. A view's layer is y-up
    /// on the Mac and already y-down on iOS.
    #if canImport(AppKit)
    static let flipsRoot = true
    #else
    static let flipsRoot = false
    #endif

    public init() {
        rootLayer.isGeometryFlipped = Self.flipsRoot
        rootLayer.masksToBounds = true
        contentLayer.anchorPoint = .zero
        rootLayer.addSublayer(contentLayer)
    }

    isolated deinit {
        for entry in videos.values {
            entry.player?.stop()
        }
    }

    /// Core Animation stops the app when handed a non-finite number. A patch or script can
    /// produce `NaN` or `±Infinity`, so every numeric value bound to a `CALayer` passes here
    /// before any `min`/`max` clamp (which in Swift preserves `NaN` on the first argument).
    private func finite<T: FloatingPoint>(_ value: T, or fallback: T = 0) -> T {
        value.isFinite ? value : fallback
    }

    private func finiteColor(_ color: ColorValue) -> ColorValue {
        ColorValue(
            red: min(max(finite(color.red), 0), 1),
            green: min(max(finite(color.green), 0), 1),
            blue: min(max(finite(color.blue), 0), 1),
            alpha: min(max(finite(color.alpha, or: 1), 0), 1)
        )
    }

    private var safeContentsScale: CGFloat {
        let scale = finite(contentsScale, or: 1)
        return scale > 0 ? scale : 1
    }

    /// Places the screen's top-left at `offset` (in root coordinates, y-down) at `scale`.
    public func setViewport(scale: CGFloat, offset: CGPoint) {
        let safeScale = max(finite(scale, or: 1), 0)
        let safeOffset = CGPoint(x: finite(offset.x), y: finite(offset.y))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.position = safeOffset
        contentLayer.setAffineTransform(CGAffineTransform(scaleX: safeScale, y: safeScale))
        CATransaction.commit()
    }

    #if os(macOS)
    /// Explicit, bounded readback. No additional render targets on the live path.
    package func frozenSceneImages() -> [SceneIntermediateImage] {
        finishGPUWork()
        let ordered = scenes.sorted {
            ($0.key.id.uuidString, $0.key.instance) < ($1.key.id.uuidString, $1.key.instance)
        }
        return SceneIntermediateImage.capture(ordered.map(\.value))
    }
    #endif

    /// Display only. Each Viewer and snapshot has a distinct renderer.
    public var sceneDebugMode: SceneDebugMode = .normal
    public var sceneDebugUnavailableReasons: [String] {
        if sceneDebugMode != .normal, scenes.isEmpty { return ["No 3D scene in this frame."] }
        return scenes.values.compactMap(\.debugUnavailableReason).sorted()
    }

    /// Call after finishGPUWork, before attaching metadata to a readback.
    package func hasPresentedScenes(in mode: SceneDebugMode) -> Bool {
        scenes.values.allSatisfy { $0.hasPresented(mode) }
    }

    public func requestDiagnosticFrame() {
        for surface in scenes.values { surface.requestDiagnosticFrame() }
    }

    /// Passive readback after finishGPUWork for benchmark runs without instruments.
    public var scenePresentationIDs: Set<ObjectIdentifier> {
        Set(scenes.values.compactMap { surface in
            surface.display.contents.map { ObjectIdentifier($0 as AnyObject) }
        })
    }

    /// Use a session token so a slow completion cannot enter another recording.
    /// Multiple submissions within one session can finish out of order.
    public var onGPUTiming: ((GPUTiming) -> Void)? {
        didSet {
            nextSample = 0
            nextStageSample = 0
            timingSession &+= 1
            lastMeasuredScenes = []
        }
    }
    public var gpuTimingInterval: Double = 0.25
    public var measureGPUStages = false
    public var stageTimingInterval: Double = 0
    public var onFrameEncoded: ((UInt64, Double) -> Void)?
    public private(set) var lastMeasuredScenes: [GPUTiming.Scene] = []
    public private(set) var lastMeasuredMode = SceneDebugMode.normal
    public private(set) var measuredFrameID: UInt64 = 0
    private var nextSample = 0.0
    private var nextStageSample = 0.0
    private var timingSession: UInt64 = 0

    private func beginSample(at now: Double) -> GPUTimingSample? {
        guard onGPUTiming != nil, now >= nextSample else { return nil }
        nextSample = now + gpuTimingInterval
        measuredFrameID &+= 1
        let stages = measureGPUStages && now >= nextStageSample
        if stages { nextStageSample = now + stageTimingInterval }
        return GPUTimingSample(frameID: measuredFrameID, measureStages: stages) { [weak self, timingSession] result in
            guard let self, self.timingSession == timingSession else { return }
            self.onGPUTiming?(result)
        }
    }

    public func render(_ tree: ResolvedLayer) {
        screenWidth = max(finite(tree.size.width), 0)
        imageScales = tree.origamiImageScales
        needsRefinement = false
        sceneModels.removeAll(keepingCapacity: true)
        usedModels.removeAll(keepingCapacity: true)
        defer { currentModels = currentModels.filter { usedModels.contains($0.key) } }
        let start = onGPUTiming == nil ? 0 : CACurrentMediaTime()
        let timing = beginSample(at: start)
        defer {
            if let timing {
                lastMeasuredMode = sceneDebugMode
                // A partial set of measurements cannot describe a frozen image.
                lastMeasuredScenes = timing.skippedScenes == 0 && timing.failedScenes == 0
                    && timing.cachedScenes == 0 ? timing.scenes : []
                onFrameEncoded?(measuredFrameID, (CACurrentMediaTime() - start) * 1000)
                timing.finishIfReady()
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawing = []
        visits = 0
        var seen: Set<Key> = []
        // A page can lose its push or become a plain view without changing its ID or kind.
        for decoration in pushes.values { decoration.active = false }
        // Each imported Clone Layer shows the view it names, found again every frame.
        let screen = sync(tree.linkingClones(), seen: &seen)
        for (key, decoration) in pushes where !decoration.active {
            dropPushDecoration(for: key)
        }
        if drawing != drawn {
            drawn = drawing
            onDrawnWebAssets?(drawn)
        }
        if contentLayer.sublayers?.first !== screen || contentLayer.sublayers?.count != 1 {
            contentLayer.sublayers = [screen]
        }
        for key in layers.keys where !seen.contains(key) {
            layers[key] = nil
            kinds[key] = nil
            clippers[key] = nil
            cornerMasks[key]?.removeFromSuperlayer()
            cornerMasks[key] = nil
            maskContainers[key]?.sublayers?.forEach { $0.removeFromSuperlayer() }
            maskContainers[key]?.mask = nil
            maskContainers[key] = nil
            borders[key]?.removeFromSuperlayer()
            borders[key] = nil
            strokeGradients.removeValue(forKey: key)?.removeFromSuperlayer()
            surfaces[key] = nil
            drawings[key] = nil
            scenes[key] = nil
            particles[key] = nil
            backdrops[key] = nil
            shimmers[key] = nil
            gradients[key] = nil
            effectHosts[key] = nil
            videos.removeValue(forKey: key)?.player?.stop()
        }
        CATransaction.commit()
        let stagedParticles = pendingParticles
        pendingParticles = []
        for item in stagedParticles {
            let image = item.image.isEmpty ? nil : imageProvider?(item.image)
            let root = rootLayer.bounds
            let visible: CGRect?
            if root.width > 0, root.height > 0, item.layer.superlayer != nil {
                visible = item.layer.convert(root, from: rootLayer)
            } else {
                visible = nil
            }
            item.surface.draw(settings: item.settings, time: item.time, visible: visible, scale: safeContentsScale, image: image, imageName: item.image)
        }
        let staged = pendingScenes
        pendingScenes = []
        let shaders = pendingShaders
        pendingShaders = []
        let blurred = pendingBackdrops
        pendingBackdrops = []
        let effected = pendingEffects
        pendingEffects = []
        // What only reads the views inside it is drawn first, innermost first. Then, back to
        // front in one pass, whatever reads what is behind it: blurring views and shaders
        // that ask, mixed as the tree has them, so each sees this frame's of those behind it.
        var plain: [(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)] = []
        var behind: [BehindReader] = blurred.map {
            .blur(view: $0.view, backdrop: $0.backdrop, radius: $0.radius, saturation: $0.saturation, sampling: $0.sampling, order: $0.order)
        }
        for item in shaders {
            if ShaderSource.interface(of: item.shader.source).readsBehind {
                behind.append(.glass(surface: item.surface, shader: item.shader, size: item.size, view: item.view, order: item.order))
            } else {
                plain.append(item)
            }
        }
        // A view filtered through its Effects reads only what is in it, but on screen that
        // can be a blur or glass that reads what is behind it, so it takes its turn with them.
        // Inside a shader view it is filtered before the shader reads it.
        var offscreenEffects: [(host: LayerEffectsHost, chain: [LayerEffect], order: Int)] = []
        for item in effected {
            if isOnScreen(item.host.wrapper) {
                behind.append(.effects(host: item.host, chain: item.chain, order: item.order))
            } else {
                offscreenEffects.append(item)
            }
        }
        behind = LayerRenderer.backToFront(behind)
        // Only Background Blur still reads back on the CPU. For glass, the
        // backdrop and effect follow earlier scene and shader passes on the
        // same queue. Give the compositor the surfaces submitted this frame.
        let waits = waitsForGPU || !blurred.isEmpty || !effected.isEmpty || (!usesMetalBackdrop && !behind.isEmpty)
        var latest: [ObjectIdentifier: Any] = [:]
        // A host lookup may check the filesystem. Share it across instances and
        // views for this frame only, including a missing file that might arrive later.
        var modelFiles: [String: URL?] = [:]
        func resolveModel(_ name: String) -> URL? {
            if let known = modelFiles[name] { return known }
            let url = modelURL?(name)
            modelFiles.updateValue(url, forKey: name)
            return url
        }
        for item in staged {
            draw(item.scene, on: item.surface, size: item.size, timing: timing, synchronous: waits, canSkip: behind.isEmpty, resolveModel: resolveModel)
            if !waits, !behind.isEmpty { latest[ObjectIdentifier(item.surface.display)] = item.surface.latest }
        }
        for item in offscreenEffects {
            item.host.draw(item.chain, scale: safeContentsScale)
        }
        for item in plain {
            item.surface.draw(item.shader, size: item.size, scale: contentsScale, textureURL: shaderTextureURL, timing: timing, synchronous: waits)
            if !waits, !behind.isEmpty { latest[ObjectIdentifier(item.surface.display)] = item.surface.latest }
        }
        for (index, reader) in behind.enumerated() {
            switch reader {
            case let .blur(view, backdrop, radius, saturation, sampling, _):
                drawBackdrop(backdrop, behind: view, radius: radius, saturation: saturation, sampling: sampling)
            case let .effects(host, chain, _):
                host.draw(chain, scale: safeContentsScale * zoom(of: host.wrapper))
            case let .glass(surface, shader, size, view, _):
                let scale = min(max(contentsScale.isFinite ? contentsScale : 1, 0.25), LayerRenderer.behindScale)
                let reach = LayerRenderer.behindMargin * zoom(of: view)
                let area = view.convert(view.bounds, to: rootLayer).insetBy(dx: -reach, dy: -reach)
                var texture: MTLTexture?
                if isOnScreen(view), let compiler = ShaderCompiler.shared {
                    if usesMetalBackdrop {
                        let backdrop = surface.backdrop ?? GlassBackdrop()
                        surface.backdrop = backdrop
                        texture = backdrop.draw(below: view, in: rootLayer, area: area, scale: scale, latest: latest, compiler: compiler)
                    }
                    if texture == nil {
                        if !waits { finishGPUWork() }
                        texture = picture(of: area, without: view, scale: scale).flatMap { compiler.texture(from: $0.context) }
                    }
                }
                // Even with a bitmap reader, the final pane has no CPU reader after it.
                let waitForPane = waitsForGPU || (waits && index + 1 < behind.count)
                surface.draw(
                    shader, size: size, scale: contentsScale, behind: texture, margin: LayerRenderer.behindMargin,
                    textureURL: shaderTextureURL, timing: timing, synchronous: waitForPane
                )
                if !waits { latest[ObjectIdentifier(surface.display)] = surface.latest }
            }
        }
    }

    /// A view that reads what is drawn behind it: one that blurs or saturates it, or a shader that asks for it.
    enum BehindReader {
        case blur(view: CALayer, backdrop: CALayer, radius: CGFloat, saturation: CGFloat = 1, sampling: CGFloat = 1, order: Int)
        case glass(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)
        /// A view filtered through its Effects, ordered after everything in it.
        case effects(host: LayerEffectsHost, chain: [LayerEffect], order: Int)

        var order: Int {
            switch self {
            case let .blur(_, _, _, _, _, order), let .glass(_, _, _, _, order), let .effects(_, _, order): order
            }
        }

        /// At the same count, a filtered view is done before the view visited next reads it.
        fileprivate var rank: Int {
            if case .effects = self { 0 } else { 1 }
        }
    }

    /// The views that read what is behind them, back to front: the order the tree paints
    /// them in, so each is drawn after everything it can see. Filtered views that finish
    /// together keep the order they finished in, the innermost first.
    static func backToFront(_ readers: [BehindReader]) -> [BehindReader] {
        readers.enumerated().sorted {
            ($0.element.order, $0.element.rank, $0.offset) < ($1.element.order, $1.element.rank, $1.offset)
        }.map(\.element)
    }

    /// Whether drawing scene and shader views waits until the GPU has finished each frame.
    /// On (the default) for everything that reads a picture back right after a frame:
    /// `ViewerSnapshot`, papertool, recordings, thumbnails and tests. A host that only shows
    /// its frames (a live Viewer's display link, the player) turns it off. Live scenes
    /// can skip superseded poses while the GPU is busy. Background Blur still
    /// needs completed pixels. Call `finishGPUWork`
    /// before reading pixels after a frame that did not wait.
    public var waitsForGPU = true
    public var refineSnapshots = false

    /// Waits until everything drawn so far is finished on the GPU.
    public func finishGPUWork() {
        ShaderCompiler.shared?.finishWork()
        // What a frame that did not wait drew is shown once finished: show it now, so the
        // picture taken next has it.
        for surface in scenes.values { surface.settle() }
        for surface in surfaces.values { surface.settle() }
    }

    // MARK: Scenes

    /// Whether scenes are drawn at all here, and whether with rays (shadows, mirrors): a
    /// GPU that traces none, such as the iOS Simulator's, draws them without.
    public static var drawsScenes: Bool { SceneRendering.shared != nil }
    public static var tracesRays: Bool { SceneRendering.shared?.traced != nil }

    /// What reads model files: one for the device, so a file is read once.
    private var models: SceneModels? { SceneRendering.shared?.models }

    private func draw(_ scene: SceneUse, on surface: SceneSurface, size: CGSize, timing: GPUTimingSample?,
                      synchronous: Bool, canSkip: Bool, resolveModel: (String) -> URL?) {
        var scene = scene.applyingMaterials()
        timing?.requestedQuality = scene.value("rayQuality").textValue
        let automatic = movingPreview && scene.value("rayQuality").textValue == "Automatic"
        if automatic { scene.values["rayQuality"] = .text("Reflections") }
        let temporal = movingPreview && !synchronous && scene.value("backdrop").boolValue && scene.value("temporal").textValue != "Off"
        let scale = automatic && !temporal ? min(contentsScale, 1.5) : contentsScale
        // The Poly Haven files it shows are web assets the document keeps, as fonts are.
        if let name = scene.environmentFile.flatMap(PolyHaven.Name.init) { drawing.formUnion(name.assets(as: .hdri)) }
        for object in scene.objects {
            if object.shape == .model || object.shape == .particles, let name = object.modelName.flatMap(PolyHaven.Name.init) {
                drawing.formUnion(name.assets(as: .model))
            }
            if let name = object.textureName.flatMap(PolyHaven.Name.init) { drawing.formUnion(name.assets(as: .texture)) }
        }
        // Where each model's file is now: another file under the same name is another picture.
        var files: [String: URL] = [:]
        var stamp = Hasher()
        for object in scene.objects where object.shape == .model || (object.shape == .particles && object.modelName != nil) {
            guard let name = object.modelName else { continue }
            guard let url = resolveModel(name) else {
                if object.shape == .model { sceneModels[name] = .empty }
                continue
            }
            usedModels.insert(url)
            if currentModels[url] == nil {
                currentModels[url] = models?.model(at: url, waits: !loadsModelsInBackground)
            }
            guard let loaded = currentModels[url] else {
                sceneModels[name] = .empty
                continue
            }
            if object.shape == .model { sceneModels[name] = loaded.surface ?? .empty }
            files[object.id] = url
            stamp.combine(object.id)
            stamp.combine(url)
        }
        // Each object's maps: its own texture's, or a Poly Haven model's bumps and finish
        // (its color is in its file).
        var materials: [String: (maps: PolyHaven.TextureSet<URL>, emission: URL?, height: URL?, mask: URL?)] = [:]
        for object in scene.objects where object.takesMaterial {
            var files: PolyHaven.TextureSet<URL>?
            if let name = object.textureName {
                files = textureFiles?(name)
            } else if object.shape == .model || object.shape == .particles, let name = object.modelName, PolyHaven.Name(name) != nil {
                files = modelMaps?(name)
            }
            // Individual maps are local document assets, like shader texture inputs.
            func local(_ key: String) -> URL? {
                guard let name = object.values[key]?.textValue.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
                return shaderTextureURL?(name)
            }
            var maps = files ?? PolyHaven.TextureSet()
            maps.normal = local("normalMap") ?? maps.normal
            maps.arm = local("armMap") ?? maps.arm
            let emission = local("emissionMap")
            let height = [SceneObject.Shape.plane, .sphere, .model, .particles].contains(object.shape) ? local("heightMap") : nil
            let mask = object.shape == .particles ? local("scatterMask") : nil
            guard !maps.all.isEmpty || emission != nil || height != nil || mask != nil else { continue }
            materials[object.id] = (maps, emission, height, mask)
            stamp.combine(height)
            stamp.combine(mask)
            stamp.combine(object.id)
            stamp.combine(maps)
            stamp.combine(emission)
        }
        var environment: SceneEnvironment?
        if let name = scene.environmentFile, let url = environmentURL?(name) {
            environment = SceneRendering.shared?.environments.environment(at: url, waits: waitsForGPU)
            stamp.combine(url)
            // Drawn again once it has been read in the background.
            stamp.combine(environment != nil)
        }
        surface.draw(scene, size: size, scale: scale, models: stamp.finalize(), synchronous: synchronous, timing: timing, environment: environment,
            refine: refineSnapshots || (!waitsForGPU && !movingPreview), temporal: temporal, moving: movingPreview && canSkip, debugMode: sceneDebugMode,
            maps: { object in materials[object.id].flatMap { SceneRendering.shared?.textures.maps($0.maps, emission: $0.emission, height: $0.height, mask: $0.mask) } }
        ) { [currentModels] object in
            files[object.id].flatMap { currentModels[$0]?.parts } ?? []
        }
        if surface.needsRefinement { needsRefinement = true }
    }

    /// Why a model's file shows nothing in a scene, in words for the person, or nil when
    /// it can be drawn. `name` is the asset's name.
    public func modelProblem(_ name: String, waits: Bool = true) -> String? {
        guard let url = modelURL?(name) else { return "There is no file called “\(name)” in the document." }
        guard let models else { return nil }
        return models.model(at: url, waits: waits)?.problem
    }

    package static func modelBounds(at url: URL) -> (low: SIMD3<Float>, high: SIMD3<Float>)? {
        SceneRendering.shared?.models.model(at: url).bounds
    }

    /// Posted when a model or HDRI loaded in the background is ready: whatever shows scenes draws
    /// again (the Viewer and the player do).
    public static let sceneEnvironmentDidLoad = SceneEnvironments.didLoad

    /// Why a scene's HDRI shows nothing, in words for the person, or nil when it can be
    /// drawn (or is a preset).
    public func environmentProblem(_ name: String) -> String? {
        guard let url = environmentURL?(name) else { return nil }
        return SceneRendering.shared?.environments.problem(at: url)
    }

    /// The extensions of the model files a scene can show.
    public static var modelExtensions: Set<String> { SceneModels.extensions }

    // MARK: What is behind a view

    /// A picture of what is drawn before `view` in a place of the root, with the view and
    /// everything painted after it left out: the views after it, and the views after each
    /// of the views it is in. Made the way snapshots are, so it is the same with no window.
    /// The picture is the other way up from the tree, row for row.
    private func picture(of place: CGRect, without view: CALayer, scale: CGFloat) -> (context: CGContext, place: CGRect)? {
        guard place.origin.x.isFinite, place.origin.y.isFinite,
              place.width.isFinite, place.height.isFinite,
              scale.isFinite, scale > 0 else { return nil }
        let width = (place.width * scale).rounded(.up), height = (place.height * scale).rounded(.up)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1, width <= 4096, height <= 4096,
              let context = CGContext(
                  data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: Int(width) * 4,
                  space: ShaderSurface.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var hidden: [CALayer] = []
        var current = view
        var includesItself = true
        while current !== rootLayer, let parent = current.superlayer {
            let siblings = parent.sublayers ?? []
            if let index = siblings.firstIndex(where: { $0 === current }) {
                for sibling in siblings[(includesItself ? index : index + 1)...] where !sibling.isHidden {
                    sibling.isHidden = true
                    hidden.append(sibling)
                }
            }
            includesItself = false
            current = parent
        }
        // Drawing a tree on the CPU costs every layer in it, wherever it is, so what lies
        // wholly outside the picture is left out too.
        cull(rootLayer, outside: place, into: &hidden)
        // The root is drawn top down into the bitmap, so its own coordinates place the picture.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -place.minX, y: -place.minY)
        PerspectiveSnapshot.render(rootLayer, in: context, scale: scale, colorSpace: ShaderSurface.colorSpace)
        for layer in hidden { layer.isHidden = false }
        return (context, place)
    }

    /// Hides the layers in `layer` that draw nothing inside `place` (in the root's
    /// coordinates), adding them to `hidden`. A layer that clips is left out whole when it
    /// is outside; one that does not is looked into, since what is in it may reach further.
    private func cull(_ layer: CALayer, outside place: CGRect, into hidden: inout [CALayer]) {
        for child in layer.sublayers ?? [] where !child.isHidden {
            let leaf = child.sublayers?.isEmpty ?? true
            if Self.outside(child, area: place, root: rootLayer) {
                child.isHidden = true
                hidden.append(child)
            } else if !leaf {
                cull(child, outside: place, into: &hidden)
            }
        }
    }

    static func outside(_ child: CALayer, area: CGRect, root: CALayer) -> Bool {
        var reach = child.borderWidth
        // A shape's stroke is centered on its outline, so half of it lies outside.
        if let shape = child as? CAShapeLayer, shape.strokeColor != nil { reach += shape.lineWidth / 2 }
        if child.shadowOpacity > 0 {
            reach += child.shadowRadius * 2 + max(abs(child.shadowOffset.width), abs(child.shadowOffset.height))
        }
        reach *= zoom(of: child, root: root)
        guard reach.isFinite else { return false }
        let box = child.convert(child.bounds, to: root).insetBy(dx: -reach, dy: -reach)
        guard box.origin.x.isFinite, box.origin.y.isFinite, box.width.isFinite, box.height.isFinite else { return false }
        let leaf = child.sublayers?.isEmpty ?? true
        return !box.intersects(area) && (leaf || child.masksToBounds)
    }

    /// How large one of a view's points is in the root: the Viewer's or the Canvas's zoom.
    private func zoom(of view: CALayer) -> CGFloat { Self.zoom(of: view, root: rootLayer) }

    private static func zoom(of view: CALayer, root: CALayer) -> CGFloat {
        let width = view.bounds.width
        guard width > 0 else { return 1 }
        let shown = view.convert(view.bounds, to: root).width / width
        return shown.isFinite && shown > 0 ? shown : 1
    }

    /// Whether a layer is in the tree that is on screen. The views in a shader view are
    /// not: they are drawn into a picture of their own, with nothing behind them to read.
    private func isOnScreen(_ view: CALayer) -> Bool {
        var current: CALayer? = view
        while let layer = current {
            if layer === rootLayer { return true }
            current = layer.superlayer
        }
        return false
    }

    // MARK: Background blur

    /// The layer that shows what is behind a view, blurred and saturated. It is filled in
    /// `drawBackdrop`, once the whole tree is where it belongs.
    private func backdrop(for key: Key, in layer: CALayer, node: ResolvedLayer, filter: BackdropFilter, order: Int) -> CALayer {
        let back = backdrops[key] ?? CALayer()
        if backdrops[key] == nil {
            back.masksToBounds = true
            // The blurred picture, and over it the view's fill.
            let picture = CALayer(), tint = CALayer()
            picture.contentsGravity = .resize
            // The tree is drawn top down, and a picture taken of it is the other way up.
            picture.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
            back.sublayers = [picture, tint]
            backdrops[key] = back
        }
        back.frame = layer.bounds
        back.cornerRadius = layer.cornerRadius
        back.cornerCurve = layer.cornerCurve
        // The fill goes over the picture, so the view's own layer has none.
        let fill = node.paintedFill.cgColor
        back.sublayers?.last?.frame = back.bounds
        back.sublayers?.last?.backgroundColor = fill
        layer.backgroundColor = nil
        let shapeCorners = roundedCorners(of: node)
        if (shapeCorners.isPartial || node.origamiRectangle), !node.hasValue(.shapePath) {
            (layer as? CAShapeLayer)?.fillColor = nil
        }
        pendingBackdrops.append((layer, back, filter.radius, filter.saturation, filter.sampling, order))
        return back
    }

    /// What a view does to what is behind it: Background Blur, Background Saturation and
    /// Background Blur Scale, held to what the backdrop can draw.
    struct BackdropFilter: Equatable {
        /// The blur radius in the prototype's points, up to 100; 0 is no blur.
        var radius: CGFloat
        /// 1 leaves the colors, 0 makes them gray.
        var saturation: CGFloat
        /// How finely what is behind is sampled, from 0 to 1.
        var sampling: CGFloat

        init(radius: Double, saturation: Double, sampling: Double) {
            self.radius = radius.isFinite ? CGFloat(min(max(radius, 0), 100)) : 0
            self.saturation = saturation.isFinite ? CGFloat(max(saturation, 0)) : 1
            self.sampling = sampling.isFinite ? CGFloat(min(max(sampling, 0), 1)) : 1
        }

        /// Whether it changes what is behind the view at all. Origami's Blur Effect layer
        /// keeps its saturation step when its blur is off, so either one takes a picture;
        /// so does a coarser sampling, which a native backdrop shows even unfiltered.
        var readsBehind: Bool { radius > 0 || saturation != 1 || sampling < 1 }
    }

    /// Takes a picture of what is drawn before `view` where it stands, blurs and saturates
    /// it, lays the view's fill over it and gives it to `back`. The picture is made the way
    /// snapshots are, so it is the same in a window, in a recording and with no window at all.
    private func drawBackdrop(_ back: CALayer, behind view: CALayer, radius: CGFloat, saturation: CGFloat = 1, sampling: CGFloat = 1) {
        // The radius is in the prototype's points; on screen it is as much larger as the view is.
        let radius = finite(radius) * zoom(of: view)
        let area = isOnScreen(view) ? view.convert(view.bounds, to: rootLayer).intersection(rootLayer.bounds) : .zero
        // Half the pixels are plenty for something blurred, and a quarter of the work. The
        // Blur Scale samples fewer still, as Core Animation's backdrop does with its scale;
        // one too small to hold a pixel leaves no picture.
        let scale = min(max(contentsScale.isFinite ? contentsScale : 1, 0.25), 1) * (radius >= 4 ? 0.5 : 1) * finite(sampling)
        let margin = (radius * 2).rounded(.up)
        guard radius.isFinite, radius >= 0,
              area.origin.x.isFinite, area.origin.y.isFinite,
              area.width >= 1, area.height >= 1,
              let taken = picture(of: area.insetBy(dx: -margin, dy: -margin), without: view, scale: scale) else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            back.sublayers?.first?.contents = nil
            CATransaction.commit()
            return
        }
        let context = taken.context
        let width = CGFloat(context.width), height = CGFloat(context.height)

        guard let picture = context.makeImage() else { return }
        let image: CGImage?
        if radius == 0, saturation == 1 {
            // The Effects host can filter the captured pixels directly.
            image = picture
        } else {
            let extent = CGRect(x: 0, y: 0, width: width, height: height)
            let inner = CGRect(x: margin * scale, y: margin * scale, width: area.width * scale, height: area.height * scale)
            var soft = CIImage(cgImage: picture).clampedToExtent()
            if radius > 0 { soft = soft.applyingGaussianBlur(sigma: Double(radius * scale) / 2) }
            // Saturation follows the blur, as on Origami's backdrop.
            if saturation != 1 { soft = soft.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation]) }
            soft = soft.cropped(to: extent)
            image = LayerRenderer.blurContext.createCGImage(soft, from: inner, format: .RGBA8, colorSpace: ShaderSurface.colorSpace)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The view may reach past the screen: the picture covers the part that is on it.
        let frame = rootLayer.convert(area, to: view)
        if frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width.isFinite, frame.height.isFinite {
            back.sublayers?.first?.frame = frame
        }
        back.sublayers?.first?.contents = image
        CATransaction.commit()
    }

    /// The Core Animation layer currently showing a document layer.
    public func layer(for id: LayerID, instance: Int = 0) -> CALayer? { layers[Key(id: id, instance: instance)] }

    /// The live decoration of this imported screen instance, in paint order before its content.
    package func importedPushLayers(for id: LayerID, instance: Int = 0) -> PushDecoration? {
        pushes[Key(id: id, instance: instance)]
    }

    package func meteringItem(for hit: ResolvedLayer.Hit) -> AVPlayerItem? {
        let key = Key(id: hit.layer, instance: hit.instance)
        guard playsVideo, let item = videos[key]?.player?.meteringItem,
              let layer = layers[key], !layer.bounds.isEmpty else { return nil }
        // Effects hide their input to display a filtered copy. Its wrapper still carries
        // the view's opacity, as do ancestors of a video inside a hidden group.
        var ancestor: CALayer? = layer
        while let current = ancestor {
            guard current.opacity > 0 else { return nil }
            ancestor = current.superlayer
        }
        return item
    }

    // Internal inspection helpers for tests.
    func videoPlayer(for id: LayerID, instance: Int = 0) -> VideoPlayer? { videos[Key(id: id, instance: instance)]?.player }
    func hasVideoEntry(for id: LayerID, instance: Int = 0) -> Bool { videos[Key(id: id, instance: instance)] != nil }
    func hasDrawingEntry(for id: LayerID, instance: Int = 0) -> Bool { drawings[Key(id: id, instance: instance)] != nil }
    func hasBackdropEntry(for id: LayerID, instance: Int = 0) -> Bool { backdrops[Key(id: id, instance: instance)] != nil }

    // MARK: Reconciliation

    private func makeLayer(for node: ResolvedLayer, plainGroup: Bool) -> CALayer {
        switch node.kind {
        case .view where node.isPerspectiveGroup:
            return CATransformLayer()
        case .view where plainGroup:
            return CALayer()
        case .ellipse, .view:
            return CAShapeLayer()
        case .image:
            return ImageLayer()
        case .text where node.origamiTransform:
            return OrigamiTextLayer()
        case .text:
            let text = CATextLayer()
            text.isWrapped = true
            text.alignmentMode = .left
            text.truncationMode = .none
            return text
        default:
            return CALayer()
        }
    }

    /// Rounded corners as the model stores them: each corner's radius, already limited to
    /// half the shorter side (zero for a square corner), and whether the curves are continuous.
    private struct Corners {
        let topLeft: CGFloat
        let topRight: CGFloat
        let bottomLeft: CGFloat
        let bottomRight: CGFloat
        let continuous: Bool
        /// Whether a path draws the corners, because one `CALayer` radius cannot.
        let isPartial: Bool
        // Origami masks the fill and children together for unequal view corners.
        // A rectangle shape instead draws the path itself.
        let masksContent: Bool

        /// The largest corner radius: what a `CALayer` draws when the corners are not partial.
        var radius: CGFloat { max(topLeft, topRight, bottomLeft, bottomRight) }

        /// A positive inset draws inside the bounds, a negative one outside them. Round
        /// corners grow or shrink with it; square ones stay square.
        func path(in bounds: CGRect, inset: CGFloat = 0) -> CGPath {
            let box = inset != 0 ? bounds.insetBy(dx: inset, dy: inset) : bounds
            guard box.width > 0, box.height > 0 else { return CGMutablePath() }
            func adjusted(_ radius: CGFloat) -> CGFloat { radius > 0 ? max(radius - inset, 0) : 0 }
            let topLeft = adjusted(self.topLeft)
            let topRight = adjusted(self.topRight)
            let bottomLeft = adjusted(self.bottomLeft)
            let bottomRight = adjusted(self.bottomRight)
            if continuous {
                if topLeft == topRight, topRight == bottomLeft, bottomLeft == bottomRight {
                    return RoundedRectangle(cornerRadius: topLeft, style: .continuous).path(in: box).cgPath
                }
                return UnevenRoundedRectangle(
                    topLeadingRadius: topLeft,
                    bottomLeadingRadius: bottomLeft,
                    bottomTrailingRadius: bottomRight,
                    topTrailingRadius: topRight,
                    style: .continuous
                ).path(in: box).cgPath
            }
            // Origami's ShapePathForRectangle starts at the top midpoint. Starting at a
            // square corner lets Core Animation drop subpixel strokes on rectangles.
            let path = CGMutablePath()
            let minX = box.minX, maxX = box.maxX, minY = box.minY, maxY = box.maxY
            // PathBuilder stores opposite corners. Reconstruct the arc as CGPathFromPath
            // does: even a last-bit change in its control bounds can shift a shadow pixel.
            func arc(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, quarter: CGFloat) {
                guard radius > 0 else { return }
                let right = x + radius, bottom = y + radius
                let rx = (right - (x - radius)) / 2
                let ry = (bottom - (y - radius)) / 2
                path.addArc(center: CGPoint(x: right - rx, y: bottom - ry), radius: rx,
                            startAngle: quarter * .pi / 2, endAngle: (quarter + 1) * .pi / 2, clockwise: false)
            }
            path.move(to: CGPoint(x: box.midX, y: minY))
            path.addLine(to: CGPoint(x: maxX - topRight, y: minY))
            arc(maxX - topRight, minY + topRight, topRight, quarter: 3)
            path.addLine(to: CGPoint(x: maxX, y: maxY - bottomRight))
            arc(maxX - bottomRight, maxY - bottomRight, bottomRight, quarter: 0)
            path.addLine(to: CGPoint(x: minX + bottomLeft, y: maxY))
            arc(minX + bottomLeft, maxY - bottomLeft, bottomLeft, quarter: 1)
            path.addLine(to: CGPoint(x: minX, y: minY + topLeft))
            arc(minX + topLeft, minY + topLeft, topLeft, quarter: 2)
            path.closeSubpath()
            return path
        }
    }

    /// Origami's PathBuilder.ellipse emits four cubics, starting at the right midpoint.
    /// Core Graphics' ellipse primitive rasterizes differently along the curved edge.
    private func ellipsePath(for node: ResolvedLayer, in bounds: CGRect, inset: CGFloat = 0) -> CGPath {
        let box = inset == 0 ? bounds : bounds.insetBy(dx: inset, dy: inset)
        guard node.origamiTransform else { return CGPath(ellipseIn: box, transform: nil) }

        let path = CGMutablePath()
        let c: CGFloat = 0.552284749
        let rx = box.width / 2, ry = box.height / 2
        let x = box.midX, y = box.midY
        let left = x - rx, right = x + rx, top = y - ry, bottom = y + ry
        path.move(to: CGPoint(x: right, y: y))
        path.addCurve(to: CGPoint(x: x, y: bottom),
                      control1: CGPoint(x: right, y: y + c * ry),
                      control2: CGPoint(x: right - (1 - c) * rx, y: bottom))
        path.addCurve(to: CGPoint(x: left, y: y),
                      control1: CGPoint(x: x - c * rx, y: bottom),
                      control2: CGPoint(x: left, y: bottom - (1 - c) * ry))
        path.addCurve(to: CGPoint(x: x, y: top),
                      control1: CGPoint(x: left, y: y - c * ry),
                      control2: CGPoint(x: left + (1 - c) * rx, y: top))
        path.addCurve(to: CGPoint(x: right, y: y),
                      control1: CGPoint(x: x + c * rx, y: top),
                      control2: CGPoint(x: right, y: top + (1 - c) * ry))
        path.closeSubpath()
        return path
    }

    private func roundedCorners(of node: ResolvedLayer) -> Corners {
        let width = max(finite(node.size.width), 0)
        let height = max(finite(node.size.height), 0)
        // Each corner is limited on its own, as Origami's ConstrainedCornerRadius does.
        func limited(_ radius: Double) -> CGFloat { CGFloat(max(min(finite(radius), min(width, height) / 2), 0)) }
        let mask = CACornerMask(rawValue: UInt(node.value(.cornerMask).numberValue.clampedFinite(0...15)))
        let radii = node.value(.cornerRadii).arrayValue
        let radius = limited(node.value(.cornerRadius).numberValue)
        func corner(_ flag: CACornerMask, _ index: Int) -> CGFloat {
            guard mask.contains(flag) else { return 0 }
            return radii.count == 4 ? limited(radii[index].numberValue) : radius
        }
        let tl = corner(.layerMinXMinYCorner, 0)
        let tr = corner(.layerMaxXMinYCorner, 1)
        let bl = corner(.layerMinXMaxYCorner, 2)
        let br = corner(.layerMaxXMaxYCorner, 3)
        let partial = tl != tr || tl != bl || tl != br
        return Corners(topLeft: tl, topRight: tr, bottomLeft: bl, bottomRight: br,
                       continuous: node.continuousCorners, isPartial: partial,
                       masksContent: partial && node.kind == .view && node.origamiTransform
                           && !node.origamiRectangle && !node.hasValue(.shapePath))
    }

    private func supportsCorners(_ kind: LayerKind) -> Bool {
        switch kind {
        case .screen, .camera, .video, .lottie, .view, .textField, .image: true
        default: false
        }
    }

    private func cornerMaskShape(for key: Key, path: CGPath, bounds: CGRect) -> CAShapeLayer {
        let shape = cornerMasks[key] ?? {
            let shape = CAShapeLayer()
            shape.fillColor = ColorValue.black.cgColor
            shape.strokeColor = nil
            shape.masksToBounds = true
            cornerMasks[key] = shape
            return shape
        }()
        shape.frame = bounds
        shape.path = path
        return shape
    }

    private func applyCornerMask(to node: ResolvedLayer, key: Key, layer: CALayer) {
        let corners = roundedCorners(of: node)
        if corners.isPartial, supportsCorners(node.kind) {
            let shape = cornerMaskShape(for: key, path: corners.path(in: layer.bounds), bounds: layer.bounds)
            if layer.mask !== shape { layer.mask = shape }
        } else if let shape = cornerMasks[key] {
            if layer.mask === shape { layer.mask = nil }
            shape.removeFromSuperlayer()
            cornerMasks[key] = nil
        }
    }

    /// The layer showing `node`: its own, or, when it has Effects to draw, the layer that
    /// stands in its place and shows it filtered once the tree is in place.
    private func sync(_ node: ResolvedLayer, seen: inout Set<Key>, insideCamera: Bool = false) -> CALayer {
        let chain = node.hasValue(.effects) ? LayerEffect.drawn(node.value(.effects), on: node.kind) : []
        let layer = syncContent(node, seen: &seen, insideCamera: insideCamera, filtersBackdrop: node.origamiBackdrop && !chain.isEmpty)
        let key = Key(id: node.id, instance: node.instance)
        guard !chain.isEmpty else {
            if effectHosts.removeValue(forKey: key) != nil { layer.isHidden = false }
            return layer
        }
        let host = effectHosts[key] ?? LayerEffectsHost()
        effectHosts[key] = host
        host.host(layer, name: node.name)
        host.maskProvider = effectMaskProvider
        // A Video or Lottie view's frame changes with its playhead; a player's frames are
        // IOSurfaces, drawn into the filtered picture as the frame showing now.
        videos[key]?.effects = host
        if let entry = videos[key], let player = entry.player {
            host.liveFrame = (picture: entry.picture, buffer: { [weak player] in player?.displayedBuffer })
        } else {
            host.liveFrame = nil
        }
        pendingEffects.append((host, chain, visits))
        return host.wrapper
    }

    private func syncContent(_ node: ResolvedLayer, seen: inout Set<Key>, insideCamera: Bool, filtersBackdrop: Bool) -> CALayer {
        let key = Key(id: node.id, instance: node.instance)
        seen.insert(key)
        let order = visits
        visits += 1
        let layer: CALayer
        let surface = node.kind == .view && node.shader != nil ? surfaces[key] ?? ShaderCompiler.shared.map(ShaderSurface.init) : nil
        let corners = roundedCorners(of: node)
        let outline = node.kind == .view ? outline(of: node, corners: corners) : nil
        // Origami uses a plain layer for groups. A shape layer clips fractional
        // text bounds differently, even with no path.
        let camera = node.isPerspectiveGroup
        let plainGroup = camera || (node.origamiTransform && node.shader == nil && outline?.drawsPath == false)
        let swapsViewClass = node.kind == .view && kinds[key] == .view
            && layers[key].map { ($0 is CAShapeLayer) == plainGroup || ($0 is CATransformLayer) != camera } == true
        if let existing = layers[key], kinds[key] == node.kind, (surfaces[key] == nil) == (surface == nil),
           (existing is OrigamiTextLayer) == (node.kind == .text && node.origamiTransform), !swapsViewClass {
            layer = existing
        } else {
            // The clipper, masks and border hang off the old layer itself.
            if swapsViewClass { layers[key]?.mask = nil }
            if kinds[key] != node.kind || swapsViewClass {
                clippers[key] = nil
                cornerMasks[key]?.removeFromSuperlayer()
                cornerMasks[key] = nil
                maskContainers[key]?.sublayers?.forEach { $0.removeFromSuperlayer() }
                maskContainers[key]?.mask = nil
                maskContainers[key] = nil
                borders[key]?.removeFromSuperlayer()
                borders[key] = nil
            }
            if kinds[key] != node.kind {
                drawings[key] = nil
                scenes[key] = nil
                particles[key] = nil
                backdrops[key] = nil
                gradients[key] = nil
                videos.removeValue(forKey: key)?.player?.stop()
            }
            layer = makeLayer(for: node, plainGroup: plainGroup)
            layers[key] = layer
            kinds[key] = node.kind
        }

        surfaces[key] = surface
        let strokes = !camera && (node.kind == .view || node.kind == .ellipse)
        let gradient = strokes && node.shader == nil && node.hasValue(.strokeGradient)
            ? LayerGradient(node.value(.strokeGradient)) : nil
        let strokeColor = gradient?.firstColor ?? (strokes ? node.value(.strokeColor).colorValue : .clear)
        // Clone Layer uses only the first color, even for a multi-stop stroke.
        let strokeGradient = gradient?.isGradient == true && !node.isClone ? gradient : nil
        let strokeWidth = strokes ? visibleStrokeWidth(of: node, color: strokeColor, gradient: strokeGradient) : 0
        if !strokeGradients.isEmpty, strokeGradient == nil || strokeWidth == 0 {
            strokeGradients.removeValue(forKey: key)?.removeFromSuperlayer()
        }
        apply(node, to: layer, strokeWidth: strokeWidth, strokeColor: strokeColor, corners: corners, outline: outline, insideCamera: insideCamera)
        if camera {
            let children = node.paintOrder.map { sync($0, seen: &seen, insideCamera: true) }
                .sorted { $0.zPosition < $1.zPosition }
            let current = layer.sublayers ?? []
            if current.count != children.count || !zip(current, children).allSatisfy({ $0 === $1 }) {
                layer.sublayers = children
            }
            return layer
        }
        if node.kind != .view {
            applyCornerMask(to: node, key: key, layer: layer)
        }

        if let surface, let shader = node.shader {
            // The view's fill and the views in it go into a picture; the layer on screen
            // shows what the shader makes of it, and keeps the corners, border and shadow.
            clippers[key] = nil
            borders.removeValue(forKey: key)?.removeFromSuperlayer()
            drawings[key] = nil
            scenes[key] = nil
            backdrops[key] = nil
            gradients[key] = nil
            videos.removeValue(forKey: key)?.player?.stop()
            let children = node.paintOrder.map { sync($0, seen: &seen) }
            let current = surface.content.sublayers ?? []
            if current.count != children.count || !zip(current, children).allSatisfy({ $0 === $1 }) {
                surface.content.sublayers = children
            }
            surface.content.backgroundColor = node.value(.fill).colorValue.cgColor
            surface.display.name = node.name
            surface.display.bounds = layer.bounds
            surface.display.position = .zero
            surface.display.cornerRadius = layer.cornerRadius
            surface.display.cornerCurve = layer.cornerCurve
            if corners.isPartial {
                if !node.hasValue(.shapePath) { (layer as? CAShapeLayer)?.fillColor = nil }
                let shape = cornerMaskShape(for: key, path: corners.path(in: layer.bounds), bounds: layer.bounds)
                if surface.display.mask !== shape { surface.display.mask = shape }
            } else if let shape = cornerMasks[key] {
                if surface.display.mask === shape { surface.display.mask = nil }
                shape.removeFromSuperlayer()
                cornerMasks[key] = nil
            }
            if let container = maskContainers[key] {
                container.sublayers?.forEach { $0.removeFromSuperlayer() }
                container.mask = nil
                if layer.mask === container { layer.mask = nil }
                maskContainers[key] = nil
            }
            if layer.sublayers?.first !== surface.display || layer.sublayers?.count != 1 { layer.sublayers = [surface.display] }
            layer.backgroundColor = nil
            layer.masksToBounds = false
            pendingShaders.append((surface, shader, layer.bounds.size, layer, order))
            return layer
        }

        // A Camera view's only sublayer is the live camera picture, managed in `apply`.
        // A text field's sublayers are its text and caret, managed there too.
        if node.kind != .view {
            scenes[key] = nil
            backdrops[key] = nil
        }
        if !node.kind.hasPlayhead {
            videos.removeValue(forKey: key)?.player?.stop()
        }
        if node.kind == .camera || node.kind == .textField {
            clippers[key] = nil
            drawings[key] = nil
            return layer
        }
        if node.kind.hasPlayhead {
            clippers[key] = nil
            drawings[key] = nil
            showVideo(node, key: key, in: layer)
            return layer
        }
        var children: [CALayer] = []
        children.reserveCapacity(node.children.count + node.cloneMirror.count + (node.importedPush == nil ? 0 : 2))
        // What a Clone Layer mirrors fills it from its top-left corner, under its border.
        for mirror in node.cloneMirror { children.append(sync(mirror, seen: &seen)) }
        // ios.Screen clips its backdrop, shadow and sliding placeholder together.
        // Keep all three in page coordinates so they share the page's transform and opacity.
        if node.isPage, let push = node.importedPush, let content = node.children.first(where: \.isScreenContent) {
            let decoration = pushDecoration(for: key, size: node.size, push: push, edge: content.origin.x)
            children.append(decoration.backdrop)
            children.append(decoration.shadow)
        }
        for child in node.paintOrder {
            let content = sync(child, seen: &seen)
            // Without a placeholder the page itself slides, so its shadow must stay outside its clip.
            if child.isPage, let push = child.importedPush, !child.children.contains(where: \.isScreenContent) {
                let pageKey = Key(id: child.id, instance: child.instance)
                let decoration = pushDecoration(for: pageKey, size: child.size, push: push, edge: child.origin.x,
                                                backdropX: child.value(.pageOffsetX).numberValue, z: content.zPosition)
                children.append(decoration.backdrop)
                children.append(decoration.shadow)
            }
            children.append(content)
        }
        let mask = node.isMaskGroup && !children.isEmpty ? children.removeFirst() : nil
        // Offscreen CALayer.render(in:) paints in sublayer order, ignoring zPosition.
        if children.contains(where: { $0.zPosition != 0 }) {
            children.sort { $0.zPosition < $1.zPosition }
        }
        if let outline {
            let layerCornerMask = corners.isPartial && outline.customPath
                ? cornerMaskShape(for: key, path: corners.path(in: layer.bounds), bounds: layer.bounds)
                : nil
            let targetMask: CALayer?
            if let layerCornerMask {
                if let mask {
                    let container = maskContainers[key] ?? {
                        let container = CALayer()
                        container.backgroundColor = nil
                        maskContainers[key] = container
                        return container
                    }()
                    container.frame = layer.bounds
                    container.bounds = CGRect(origin: .zero, size: layer.bounds.size)
                    container.mask = layerCornerMask
                    if mask.superlayer !== container {
                        mask.removeFromSuperlayer()
                        container.sublayers = [mask]
                    } else if container.sublayers?.first !== mask || container.sublayers?.count != 1 {
                        container.sublayers = [mask]
                    }
                    targetMask = container
                } else {
                    if let container = maskContainers[key] {
                        container.sublayers?.forEach { $0.removeFromSuperlayer() }
                        container.mask = nil
                        maskContainers[key] = nil
                    }
                    targetMask = layerCornerMask
                }
            } else {
                if let container = maskContainers[key] {
                    container.sublayers?.forEach { $0.removeFromSuperlayer() }
                    container.mask = nil
                    maskContainers[key] = nil
                }
                if let shape = cornerMasks[key], layer.mask === shape { layer.mask = nil }
                targetMask = mask
            }
            if layer.mask !== targetMask {
                if targetMask === mask { mask?.removeFromSuperlayer() }
                else if let old = layer.mask, old === cornerMasks[key] || old === maskContainers[key] { old.removeFromSuperlayer() }
                layer.mask = targetMask
            }
        }
        let backdropFilter = node.kind == .view ? BackdropFilter(
            radius: node.value(.backgroundBlur).numberValue,
            saturation: node.value(.backgroundSaturation).numberValue,
            sampling: node.value(.backgroundBlurScale).numberValue
        ) : nil
        let readsBehind = filtersBackdrop || backdropFilter?.readsBehind == true
        // Read before a blur backdrop or a shimmer takes the fill off the layer.
        let gradientFill = gradientLayer(for: node, key: key, in: layer)
        var shimmerBase: CALayer?
        if node.hasValue(.shimmer), case let .number(progress) = node.value(.shimmer), progress.isFinite, progress >= 0 {
            let shimmer = shimmers[key] ?? ShimmerLayers()
            shimmers[key] = shimmer
            let width = layer.bounds.width
            let height = layer.bounds.height
            let slope = max(node.hasValue(.shimmerWidth) ? CGFloat(finite(node.value(.shimmerWidth).numberValue)) : width * 0.5, 0)
            // A view's fill becomes the Base Fill: an opaque color whose layer opacity is the
            // fill's alpha. Core Animation rounds a layer's opacity differently from a color's alpha.
            // A blur backdrop already supplies its own tint.
            if node.kind == .view, !readsBehind {
                var fill = finiteColor(node.value(.fill).colorValue)
                shimmer.base.opacity = Float(fill.alpha)
                fill.alpha = 1
                shimmer.base.backgroundColor = fill.cgColor
                shimmer.base.frame = CGRect(origin: .zero, size: layer.bounds.size)
                layer.backgroundColor = nil
                (layer as? CAShapeLayer)?.fillColor = nil
                shimmerBase = shimmer.base
            }
            // Shimmer Start X places Up Slope; Down Slope starts one slope width to its right.
            let start = finite((-2 * slope).addingProduct(width + 4 * slope, CGFloat(progress)))
            shimmer.up.frame = CGRect(x: start, y: 0, width: slope, height: height)
            shimmer.down.frame = CGRect(x: finite(start + slope), y: 0, width: slope, height: height)
            shimmer.upFill.frame = shimmer.up.bounds
            shimmer.downFill.frame = shimmer.down.bounds
            layer.masksToBounds = true
            children.append(shimmer.down)
            children.append(shimmer.up)
        } else {
            shimmers[key] = nil
        }
        // What an extension drew goes under the views inside the view.
        if let drawing = node.drawing {
            children.insert(drawn(drawing, for: key, in: layer), at: 0)
        } else {
            drawings[key] = nil
        }
        // A scene is drawn there too, over the view's fill.
        if node.kind == .view, let scene = node.scene {
            if let emitter = scene.origamiParticle {
                scenes[key] = nil
                let surface = particles[key] ?? OrigamiParticleSurface()
                particles[key] = surface
                surface.display.name = node.name
                surface.display.cornerRadius = layer.cornerRadius
                surface.display.cornerCurve = layer.cornerCurve
                children.insert(surface.display, at: 0)
                pendingParticles.append((surface, emitter.settings, emitter.time, node.value(.image).textValue, layer))
            } else if let surface = scenes[key] ?? SceneRendering.shared.map(SceneSurface.init) {
                particles[key] = nil
                scenes[key] = surface
                surface.display.name = node.name
                surface.display.frame = CGRect(origin: .zero, size: layer.bounds.size)
                surface.display.cornerRadius = layer.cornerRadius
                surface.display.cornerCurve = layer.cornerCurve
                children.insert(surface.display, at: 0)
                pendingScenes.append((surface, scene, layer.bounds.size))
            } else {
                scenes[key] = nil
                particles[key] = nil
            }
        } else {
            scenes[key] = nil
            particles[key] = nil
        }
        // And under that, what is behind the view, blurred and saturated, when it asks for it.
        if let backdropFilter, readsBehind {
            children.insert(backdrop(for: key, in: layer, node: node, filter: backdropFilter, order: order), at: 0)
        } else {
            backdrops[key] = nil
        }
        // The Base Fill stands in for the view's fill, under everything else drawn in the view.
        if let shimmerBase {
            children.insert(shimmerBase, at: 0)
            gradients[key] = nil
        } else if let gradientFill {
            // As is a gradient, over a blurred backdrop.
            children.insert(gradientFill, at: readsBehind ? 1 : 0)
        }
        let host = contentHost(of: node, key: key, in: layer, strokeWidth: strokeWidth)
        if node.kind == .view || node.kind == .ellipse {
            let shape = layer as? CAShapeLayer
            let centered = node.origamiBorderPosition == nil || node.origamiBorderPosition == .center
            let followsShape = outline?.customPath == true || (node.kind == .ellipse && centered)
                || (outline?.trimmed == true && outline?.drawsCornerPath == false && !corners.masksContent)
            // A shape's own stroke would disappear under its gradient fill.
            let separate = followsShape ? gradientFill != nil || !centered
                : node.kind == .ellipse || corners.isPartial || node.origamiRectangle || node.origamiBorderPosition != nil || strokeGradient != nil
            if strokeGradient != nil || (followsShape && separate) {
                layer.borderWidth = 0
                shape?.strokeColor = nil
                shape?.lineWidth = 0
            }
            if separate, strokeWidth > 0 {
                let border = borders[key] ?? {
                    let border = CAShapeLayer()
                    border.fillColor = nil
                    border.masksToBounds = false
                    borders[key] = border
                    return border
                }()
                border.frame = CGRect(origin: .zero, size: layer.bounds.size)
                let inset: CGFloat
                switch node.origamiBorderPosition {
                case .center: inset = 0
                case .outside: inset = -strokeWidth / 2
                case .inside: inset = min(strokeWidth / 2, min(layer.bounds.width, layer.bounds.height) / 4)
                case nil: inset = strokeWidth / 2
                }
                if followsShape {
                    border.path = shape?.path
                } else {
                    border.path = node.kind == .ellipse
                        ? ellipsePath(for: node, in: layer.bounds, inset: inset)
                        : corners.path(in: layer.bounds, inset: inset)
                }
                // Origami casts from the border centerline, including its inside/outside adjustment.
                if node.origamiBorderPosition != nil, layer.shadowOpacity > 0 {
                    layer.shadowPath = border.path
                }
                let inside = !followsShape && node.origamiBorderPosition == .inside
                let width = inside ? inset * 2 : strokeWidth
                if node.isClone {
                    // A Clone Layer's stroke is a plain border: its trim, cap and join are not drawn.
                    border.lineCap = .butt
                    border.lineJoin = .miter
                    border.strokeStart = 0
                    border.strokeEnd = 1
                } else {
                    applyStrokeStyle(node, to: border, inside: inside)
                    border.strokeStart = finite(node.value(.strokeStart).numberValue).clampedFinite(0...1)
                    border.strokeEnd = finite(node.value(.strokeEnd).numberValue, or: 1).clampedFinite(0...1)
                }
                if let strokeGradient {
                    border.strokeColor = nil
                    border.lineWidth = 0
                    let paint = gradientStroke(strokeGradient, key: key, pathLayer: border, width: width,
                                               position: node.origamiBorderPosition ?? (followsShape ? .center : .inside))
                    if paint.superlayer !== border { border.addSublayer(paint) }
                } else {
                    border.strokeColor = strokeColor.cgColor
                    border.lineWidth = width
                }
                // Clip the content, never the part of a border outside the view.
                if host === layer || node.origamiBorderPosition == nil {
                    children.append(border)
                } else if border.superlayer !== layer {
                    layer.addSublayer(border)
                }
            } else if let border = borders[key] {
                border.removeFromSuperlayer()
                borders[key] = nil
            }
            if !separate, let strokeGradient, strokeWidth > 0, let shape {
                children.append(gradientStroke(strokeGradient, key: key, pathLayer: shape, width: strokeWidth, position: .center))
            }
        }
        let current = host.sublayers ?? []
        if current.count != children.count || !zip(current, children).allSatisfy({ $0 === $1 }) {
            host.sublayers = children
        }
        if let shape = cornerMasks[key] {
            let used = layer.mask === shape || host.mask === shape
                || (maskContainers[key]?.mask === shape && layer.mask === maskContainers[key])
            if !used {
                shape.removeFromSuperlayer()
                cornerMasks[key] = nil
            }
        }
        if let container = maskContainers[key], layer.mask !== container {
            container.sublayers?.forEach { $0.removeFromSuperlayer() }
            container.mask = nil
            maskContainers[key] = nil
        }
        return layer
    }

    /// DRLayerPropertyConfigurator measures the gradient across the padded frame, not
    /// the view. Move only the mask path so the stroke stays on its original centerline.
    private func gradientStroke(_ gradient: LayerGradient, key: Key, pathLayer: CAShapeLayer,
                                width: CGFloat, position: Layer.BorderPosition) -> OrigamiGradientLayer {
        let paint = strokeGradients[key] ?? OrigamiGradientLayer()
        strokeGradients[key] = paint
        let outside: CGFloat = switch position {
        case .inside: 0
        case .center: width / 2
        case .outside: width
        }
        let padding = finite(outside + (pathLayer.lineJoin == .miter ? width : 0))
        paint.frame = CGRect(x: -padding, y: -padding,
                             width: finite(pathLayer.bounds.width + 2 * padding),
                             height: finite(pathLayer.bounds.height + 2 * padding))
        if paint.contentsScale != safeContentsScale {
            paint.contentsScale = safeContentsScale
            paint.setNeedsDisplay()
        }
        let mask = (paint.mask as? CAShapeLayer) ?? CAShapeLayer()
        mask.frame = paint.bounds
        var translation = CGAffineTransform(translationX: padding, y: padding)
        mask.path = padding == 0 ? pathLayer.path : pathLayer.path?.copy(using: &translation)
        mask.fillColor = nil
        mask.strokeColor = ColorValue.white.cgColor
        mask.lineWidth = width
        mask.lineCap = pathLayer.lineCap
        mask.lineJoin = pathLayer.lineJoin
        mask.strokeStart = pathLayer.strokeStart
        mask.strokeEnd = pathLayer.strokeEnd
        if paint.mask !== mask { paint.mask = mask }
        paint.show(gradient)
        return paint
    }

    /// The layer that draws a view's gradient, shaped as its fill: through the fill's path
    /// where the view draws one (a shape, an ellipse, partial corners), otherwise with the
    /// view's own corners. Nil, and the old one dropped, without a gradient to draw.
    private func gradientLayer(for node: ResolvedLayer, key: Key, in layer: CALayer) -> OrigamiGradientLayer? {
        guard let gradient = node.fillGradient, gradient.isGradient else {
            gradients[key] = nil
            return nil
        }
        let fill = gradients[key] ?? OrigamiGradientLayer()
        gradients[key] = fill
        fill.frame = CGRect(origin: .zero, size: layer.bounds.size)
        if fill.contentsScale != safeContentsScale {
            fill.contentsScale = safeContentsScale
            fill.setNeedsDisplay()
        }
        if let shape = layer as? CAShapeLayer, shape.fillColor != nil, let path = shape.path {
            let mask = (fill.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.frame = fill.bounds
            mask.path = path
            mask.fillRule = shape.fillRule
            fill.mask = mask
            fill.cornerRadius = 0
            fill.masksToBounds = false
        } else {
            fill.mask = nil
            fill.cornerRadius = layer.cornerRadius
            fill.cornerCurve = layer.cornerCurve
            fill.maskedCorners = layer.maskedCorners
            fill.masksToBounds = layer.cornerRadius > 0
        }
        fill.show(gradient)
        return fill
    }

    /// The layer that shows a drawing, with its picture made again if the drawing, the
    /// view's size or the scale changed.
    private func drawn(_ drawing: Drawing, for key: Key, in layer: CALayer) -> CALayer {
        let size = layer.bounds.size
        let scale = safeContentsScale
        var entry = drawings[key] ?? (CALayer(), -1, .zero, 0)
        if entry.stamp != drawing.stamp || entry.size != size || entry.scale != scale {
            let provider = imageProvider
            entry.layer.contents = DrawingRasterizer.image(drawing, size: size, scale: scale) { provider?($0) }
            entry.layer.contentsScale = scale
            entry.layer.contentsGravity = .resize
            entry.layer.masksToBounds = true
            entry.stamp = drawing.stamp
            entry.size = size
            entry.scale = scale
        }
        entry.layer.frame = CGRect(origin: .zero, size: size)
        entry.layer.cornerRadius = layer.cornerRadius
        entry.layer.cornerCurve = layer.cornerCurve
        drawings[key] = entry
        return entry.layer
    }

    /// ios.Screen eases the dimming and edge shadow with Quadratic Out.
    private func pushDecoration(
        for key: Key, size: Size2, push: ImportedPush, edge: Double, backdropX: Double = 0, z: CGFloat = 0
    ) -> PushDecoration {
        let decoration: PushDecoration
        if let existing = pushes[key] {
            decoration = existing
        } else {
            decoration = PushDecoration()
            pushes[key] = decoration
        }
        decoration.active = true
        let progress = finite(push.progress).clampedFinite(0...1)
        let eased = -progress * (progress - 2)
        // Yoga rounds the gradient's own offset, not the already rounded placeholder's.
        let shadowX: Double
        if let offset = push.edge {
            let x = finite(offset) - ImportedPush.edgeWidth
            shadowX = finite(Double(Float(x)), or: x)
        } else {
            shadowX = finite(edge) - ImportedPush.edgeWidth
        }
        let width = max(finite(size.width), 0)
        let height = max(finite(size.height), 0)
        decoration.backdrop.zPosition = z
        decoration.shadow.zPosition = z
        decoration.backdrop.frame = CGRect(x: finite(backdropX), y: 0, width: width, height: height)
        decoration.backdropOpacity = ImportedPush.backdropAlpha * eased
        decoration.shadow.frame = CGRect(x: shadowX, y: 0,
                                         width: ImportedPush.edgeWidth, height: height)
        decoration.fill.frame = decoration.shadow.bounds
        decoration.gradient.frame = decoration.fill.bounds
        decoration.shadowOpacity = push.presenting ? 1 - eased : eased
        return decoration
    }

    /// Takes an imported screen's Push decoration out of the layer tree and lets it go.
    private func dropPushDecoration(for key: Key) {
        guard let decoration = pushes.removeValue(forKey: key) else { return }
        decoration.backdrop.removeFromSuperlayer()
        decoration.shadow.removeFromSuperlayer()
    }

    private struct ViewOutline {
        let customPath: Bool
        let separateBorder: Bool
        let trimmed: Bool
        let drawsCornerPath: Bool
        var drawsPath: Bool { customPath || trimmed || drawsCornerPath }
    }

    private func outline(of node: ResolvedLayer, corners: Corners) -> ViewOutline {
        let customPath = node.hasValue(.shapePath)
        let separateBorder = node.origamiBorderPosition != nil && !customPath
        return ViewOutline(
            customPath: customPath,
            separateBorder: separateBorder,
            // A Clone Layer's stroke is a plain border whatever its Start and End.
            trimmed: !separateBorder && !node.isClone && (node.value(.strokeStart).numberValue != 0 || node.value(.strokeEnd).numberValue != 1),
            drawsCornerPath: !customPath && !corners.masksContent && (corners.isPartial || node.origamiRectangle)
        )
    }

    private func applyStrokeStyle(_ node: ResolvedLayer, to shape: CAShapeLayer, inside: Bool = false) {
        switch ResolvedLayer.strokeCode(node.value(.lineCap)) {
        case 1: shape.lineCap = .round
        case 2: shape.lineCap = .square
        default: shape.lineCap = .butt
        }
        switch ResolvedLayer.strokeCode(node.value(.lineJoin)) {
        case 1 where !inside: shape.lineJoin = .round
        case 2 where !inside: shape.lineJoin = .bevel
        default: shape.lineJoin = .miter
        }
    }

    private func visibleStrokeWidth(of node: ResolvedLayer, color: ColorValue, gradient: LayerGradient?) -> CGFloat {
        let width = max(finite(node.value(.strokeWidth).numberValue), 0)
        if node.isClone {
            // DRViewRenderer draws a clone's stroke as its layer's border, in the first color
            // at the width; of the trim, only Start equal to End with a Butt cap hides it.
            let start = finite(node.value(.strokeStart).numberValue)
            let end = finite(node.value(.strokeEnd).numberValue, or: 1)
            guard width > 0, color.alpha > 0,
                  abs(start - end) >= Double.ulpOfOne || ResolvedLayer.strokeCode(node.value(.lineCap)) != 0 else { return 0 }
            return width
        }
        guard width > 0, node.origamiBorderPosition != nil || (node.origamiTransform && node.hasValue(.lineCap)) else { return width }
        // StrokeSettingsIsVisible omits empty butt-cap trims entirely. An invisible
        // border must not create a wrapper or replace a group's composite shadow.
        let start = finite(node.value(.strokeStart).numberValue)
        let end = finite(node.value(.strokeEnd).numberValue, or: 1)
        guard width > 0.0001, gradient?.stops.contains(where: { $0.color.alpha > 0.01 }) ?? (color.alpha > 0.01),
              abs(start - end) >= Double.ulpOfOne || ResolvedLayer.strokeCode(node.value(.lineCap)) != 0 else { return 0 }
        return width
    }

    /// When an imported view clips and casts a shadow, Origami composites its fill with
    /// the clipped children, not the shadow wrapper. They differ at fractional offsets.
    private func contentHost(of node: ResolvedLayer, key: Key, in layer: CALayer, strokeWidth: CGFloat) -> CALayer {
        let castsShadow = layer.shadowOpacity > 0
        let corners = roundedCorners(of: node)
        let customPath = node.hasValue(.shapePath)
        let clipsCorners = corners.masksContent
            || (!customPath && node.clips && (corners.isPartial || (node.origamiRectangle && corners.radius > 0)))
        let bordered = node.origamiBorderPosition != nil && !customPath && strokeWidth > 0
        guard node.kind == .view, (node.clips && (castsShadow || bordered)) || clipsCorners else {
            if let clipper = clippers.removeValue(forKey: key) {
                if let shape = cornerMasks[key], clipper.mask === shape { clipper.mask = nil }
                clipper.sublayers = nil
                clipper.removeFromSuperlayer()
            }
            return layer
        }
        let clipper = clippers[key] ?? CALayer()
        if clippers[key] == nil {
            clippers[key] = clipper
            layer.sublayers = [clipper]
        }
        clipper.frame = layer.bounds
        clipper.masksToBounds = node.clips
        clipper.cornerCurve = layer.cornerCurve
        clipper.maskedCorners = CACornerMask(rawValue: 15)
        if corners.masksContent || (node.origamiTransform && node.clips && (castsShadow || bordered)) {
            clipper.name = castsShadow ? PerspectiveSnapshot.shadowContent : nil
            clipper.backgroundColor = layer.backgroundColor
            layer.backgroundColor = nil
        } else {
            clipper.name = nil
            clipper.backgroundColor = nil
        }
        if clipsCorners {
            clipper.cornerRadius = 0
            let shape = cornerMaskShape(for: key, path: corners.path(in: clipper.bounds), bounds: clipper.bounds)
            if clipper.mask !== shape { clipper.mask = shape }
        } else {
            clipper.cornerRadius = layer.cornerRadius
            if let shape = cornerMasks[key], clipper.mask === shape { clipper.mask = nil }
        }
        return clipper
    }

    /// The transform of a view. Native views keep Tango's affine approximation: rotation X
    /// and Y fold the layer onto its own plane, a scaled Z axis is dropped because
    /// CALayer.render(in:) ignores non-affine transforms, and zPosition is left to the layer.
    /// Views imported from Origami ask for the transform Origami's renderer makes
    /// (`transformFromRenderLayerProperties`): perspective from the screen width, rotation
    /// X then Y then Z, then scale, then a Z translation.
    private func transform(for node: ResolvedLayer) -> CATransform3D {
        let axes = node.scaleAxes
        guard node.origamiTransform else {
            // Each row is one of the view's own axes, scaled before it is rotated.
            let scale = SIMD3(finite(axes.x, or: 1), finite(axes.y, or: 1), finite(axes.z, or: 1))
            let x = finite(node.rotationX) * .pi / 180
            let y = finite(node.rotationY) * .pi / 180
            let z = finite(node.rotation) * .pi / 180
            let cx = cos(x), sx = sin(x), cy = cos(y), sy = sin(y), cz = cos(z), sz = sin(z)
            var transform = CATransform3DIdentity
            transform.m11 = scale.x * (cy * cz + sy * sx * sz)
            transform.m12 = scale.x * cx * sz
            transform.m13 = scale.x * (-sy * cz + cy * sx * sz)
            transform.m21 = scale.y * (-cy * sz + sy * sx * cz)
            transform.m22 = scale.y * cx * cz
            transform.m23 = scale.y * (sy * sz + cy * sx * cz)
            transform.m31 = scale.z * sy * cx
            transform.m32 = -scale.z * sx
            // CALayer.render(in:) ignores non-affine transforms, including a scaled Z axis.
            transform.m33 = x == 0 && y == 0 ? 1 : scale.z * cy * cx
            return transform
        }
        let x = finite(node.rotationX), y = finite(node.rotationY), z = finite(node.rotation)
        let positionZ = finite(node.positionZ)
        let epsilon = Double.ulpOfOne
        var transform = CATransform3DIdentity
        // Origami opts into perspective before checking the individual rotation thresholds.
        if screenWidth > 0 && (x != 0 || y != 0 || positionZ != 0) {
            transform.m34 = -1.0 / screenWidth
        }
        transform = ResolvedLayer.rotated(transform, by: .init(x, y, z))
        // Scale includes depth even on a flat layer. Only software snapshots need an
        // affine substitute for this matrix.
        transform = ResolvedLayer.scaled(transform, by: axes)
        if abs(positionZ) >= epsilon { transform = CATransform3DTranslate(transform, 0, 0, positionZ) }
        return transform
    }

    private func apply(
        _ node: ResolvedLayer, to layer: CALayer, strokeWidth: CGFloat, strokeColor: ColorValue,
        corners: Corners, outline: ViewOutline?, insideCamera: Bool
    ) {
        let size = node.size
        let width = max(finite(size.width), 0)
        let height = max(finite(size.height), 0)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let scaleFactor = safeContentsScale

        layer.bounds = bounds
        let pivot = node.pivot
        let px = finite(pivot.x, or: 0.5), py = finite(pivot.y, or: 0.5)
        layer.anchorPoint = CGPoint(x: px, y: py)
        layer.anchorPointZ = finite(node.pivotZ)
        if node.origamiTransform {
            // RenderStateBuilder applies the anchor-to-pivot offset in one step. Going
            // through the top left rounds fractional pivots twice.
            let offset = node.anchorOffset, position = node.position, anchor = node.anchor
            layer.position = CGPoint(
                x: finite(offset.x + position.x + width * (px - anchor.x)),
                y: finite(offset.y + position.y + height * (py - anchor.y))
            )
        } else {
            let origin = node.origin
            layer.position = CGPoint(x: finite(finite(origin.x) + width * px), y: finite(finite(origin.y) + height * py))
        }
        layer.zPosition = finite(node.positionZ)
        layer.opacity = Float(min(max(finite(node.opacity, or: 1), 0), 1))
        if layer is CATransformLayer {
            layer.transform = insideCamera ? node.perspectiveChildTransform : CATransform3DIdentity
            layer.sublayerTransform = insideCamera ? CATransform3DIdentity : node.perspectiveCamera
            layer.contentsScale = scaleFactor
            return
        }
        layer.transform = insideCamera ? node.perspectiveChildTransform : transform(for: node)
        #if os(macOS)
        // Reused layers must also forget a previous frame's filter.
        let filter = node.origamiTransform && node.hasValue(.blendMode)
            ? OrigamiBlendMode(node.value(.blendMode)).compositingFilter : nil
        if layer.compositingFilter as? String != filter { layer.compositingFilter = filter }
        #endif
        if node.kind != .image, layer.contentsScale != scaleFactor {
            layer.contentsScale = scaleFactor
            // Text keeps the picture it made at the old density, and inside a shader view,
            // which is drawn off screen, nothing makes it draw another: on iOS it then
            // shows twice, at two sizes. So it is drawn again here, at once.
            if layer is CATextLayer || layer is OrigamiTextLayer {
                layer.contents = nil
                layer.setNeedsDisplay()
                layer.displayIfNeeded()
            }
        }

        let cornerRadius = corners.radius
        let partialCorners = corners.isPartial
        let cornerCurve: CALayerCornerCurve = corners.continuous ? .continuous : .circular
        let nativeRadius: CGFloat = partialCorners ? 0 : cornerRadius

        switch node.kind {
        case .screen:
            layer.backgroundColor = node.paintedFill.cgColor
            layer.cornerRadius = nativeRadius
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.masksToBounds = true

        case .camera:
            layer.backgroundColor = ColorValue(white: 0.12).cgColor
            layer.cornerRadius = nativeRadius
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.masksToBounds = true
            // The camera's one picture stays with the Camera view, not a mirror of it.
            if !node.isMirrored, let live = cameraLayerProvider?() {
                // The glyph shown until the camera came would stay under the picture.
                if layer.contents != nil { layer.contents = nil }
                if live.superlayer !== layer {
                    live.removeFromSuperlayer()
                    layer.sublayers = [live]
                }
                live.frame = bounds
            } else {
                // No camera here (the Canvas, or a player without one): a camera glyph.
                layer.sublayers = nil
                layer.contentsGravity = .center
                layer.contents = symbolImage("camera.fill", weight: 400, color: ColorValue(white: 0.45), height: min(height * 0.25, 44))
                layer.contentsScale = scaleFactor
            }

        case .video, .lottie:
            layer.backgroundColor = node.value(.fill).colorValue.cgColor
            layer.cornerRadius = nativeRadius
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.masksToBounds = true

        case .component:
            // Only seen when the component's definition is missing.
            layer.backgroundColor = ColorValue(white: 0.5, alpha: 0.2).cgColor

        case .symbol:
            layer.contentsGravity = .resizeAspect
            layer.contents = iconImage(
                node.value(.symbol).textValue,
                weight: finite(node.value(.fontWeight).numberValue, or: 400),
                color: node.value(.fill).colorValue,
                width: width,
                height: height
            )

        case .view:
            guard let parts = outline else { preconditionFailure("Missing view outline") }
            let shape = layer as? CAShapeLayer
            let customPath = parts.customPath
            let separateBorder = parts.separateBorder
            let trimmed = parts.trimmed
            let fill = node.paintedFill.cgColor
            let stroke = strokeColor.cgColor
            let drawsCornerPath = parts.drawsCornerPath
            // An imported group without a border casts from its composited alpha.
            // A separate border supplies its own adjusted path when it is installed.
            // So does a Clone Layer, from its mirror and its border.
            let compositeShadow = node.isClone
                || (node.origamiTransform && !customPath && strokeWidth == 0 && !node.children.isEmpty)
            let borderShadow = separateBorder && strokeWidth > 0
            let path: CGPath?
            if customPath {
                path = origamiShapePath(node.value(.shapePath), fitting: node.value(.fitShape).boolValue ? bounds : nil)
            } else if !drawsCornerPath && !trimmed && (compositeShadow || borderShadow) {
                path = nil
            } else if drawsCornerPath || node.origamiTransform {
                path = corners.path(in: bounds)
            } else {
                path = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            }
            shape?.path = parts.drawsPath ? path : nil
            // Origami appends Union contours unchanged and fills by parity.
            shape?.fillRule = customPath && node.origamiTransform ? .evenOdd : .nonZero
            shape?.lineWidth = strokeWidth
            shape?.strokeStart = finite(node.value(.strokeStart).numberValue).clampedFinite(0...1)
            shape?.strokeEnd = finite(node.value(.strokeEnd).numberValue, or: 1).clampedFinite(0...1)
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.borderColor = stroke
            if drawsCornerPath || corners.masksContent {
                shape?.fillColor = corners.masksContent ? nil : fill
                shape?.strokeColor = nil
                layer.backgroundColor = corners.masksContent ? fill : nil
                layer.cornerRadius = 0
                layer.borderWidth = 0
            } else {
                shape?.fillColor = customPath ? fill : nil
                shape?.strokeColor = customPath || trimmed ? stroke : nil
                if let shape { applyStrokeStyle(node, to: shape) }
                layer.backgroundColor = customPath ? nil : fill
                layer.cornerRadius = partialCorners ? 0 : cornerRadius
                layer.borderWidth = customPath || trimmed || separateBorder ? 0 : strokeWidth
            }
            applyShadow(node, to: layer, path: compositeShadow || borderShadow ? nil : path)
            layer.masksToBounds = node.clips && layer.shadowOpacity == 0 && !borderShadow && !corners.masksContent

        case .ellipse:
            guard let shape = layer as? CAShapeLayer else { break }
            let path = ellipsePath(for: node, in: bounds)
            shape.path = path
            shape.fillColor = node.paintedFill.cgColor
            shape.lineWidth = strokeWidth
            applyStrokeStyle(node, to: shape)
            shape.strokeStart = finite(node.value(.strokeStart).numberValue).clampedFinite(0...1)
            shape.strokeEnd = finite(node.value(.strokeEnd).numberValue, or: 1).clampedFinite(0...1)
            let centered = node.origamiBorderPosition == nil || node.origamiBorderPosition == .center
            shape.strokeColor = centered && strokeWidth > 0 ? strokeColor.cgColor : nil
            applyShadow(node, to: layer, path: path)

        case .text:
            if let imported = layer as? OrigamiTextLayer {
                showImported(node, in: imported)
                break
            }
            guard let text = layer as? CATextLayer else { break }
            let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
            let baseFont = font(of: node, size: fontSize)
            let string = node.value(.text).textValue
            let styles = node.value(.textStyles).arrayValue
            if styles.isEmpty { text.string = string }
            else { text.string = styledText(string, styles: styles, font: baseFont, color: node.value(.textColor).colorValue) }
            text.font = baseFont
            text.fontSize = fontSize
            text.foregroundColor = node.value(.textColor).colorValue.cgColor
            let singleLine = node.value(.singleLine).boolValue
            text.isWrapped = !singleLine
            // Text that sizes itself to its content always fits, so it is never cut short.
            text.truncationMode = singleLine && node.value(.widthMode).textValue != "Auto" ? .end : .none
            switch node.value(.textAlignment).textValue {
            case "Center": text.alignmentMode = .center
            case "Right": text.alignmentMode = .right
            default: text.alignmentMode = .left
            }
            let vertical = node.value(.textVerticalAlignment).textValue
            if vertical != "Top", height > 0 {
                let measured = TextMeasurer.measure(
                    string, fontSize: fontSize, weight: node.value(.fontWeight).numberValue,
                    family: node.value(.fontFamily).textValue, italic: node.value(.italic).boolValue,
                    styles: styles, maxWidth: singleLine ? nil : width
                )
                if measured.height > 0, measured.height < height {
                    // CATextLayer draws at the top. Inset its drawing box without
                    // moving the pivot about which the full view rotates and scales.
                    let offset = (height - measured.height) * (vertical == "Middle" ? 0.5 : 1)
                    text.bounds.size.height = measured.height
                    text.anchorPoint.y = (height * py - offset) / measured.height
                }
            }

        case .textField:
            layer.backgroundColor = node.value(.fill).colorValue.cgColor
            layer.cornerRadius = nativeRadius
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.borderWidth = max(finite(node.value(.strokeWidth).numberValue), 0)
            layer.borderColor = node.value(.strokeColor).colorValue.cgColor
            applyField(node, to: layer, width: width, height: height)

        case .image:
            let name = node.value(.image).textValue
            let image = name.isEmpty ? nil : imageProvider?(name)
            // DRViewRenderer passes the picture's scale to configureDefaultLayerPropertiesForLayer.
            // Core Animation uses rasterizationScale for an intermediate 3D surface even
            // without shouldRasterize. Changing contentsScale alone leaves that surface at 1×.
            var activeScale = scaleFactor
            if node.origamiTransform, image != nil, let scale = imageScales?[name] ?? imageScaleProvider?(name),
               scale.isFinite, scale > 0 {
                activeScale = CGFloat(scale)
            }
            if layer.contentsScale != activeScale { layer.contentsScale = activeScale }
            let rasterScale = node.origamiTransform ? activeScale : 1
            if layer.rasterizationScale != rasterScale { layer.rasterizationScale = rasterScale }
            let mode = node.value(.contentMode).textValue
            if let image, node.origamiTransform, mode == "Tile", let picture = layer as? ImageLayer {
                picture.tile(image, scale: activeScale, displayScale: scaleFactor)
            } else {
                (layer as? ImageLayer)?.clearTile()
                layer.contents = image
                layer.contentsGravity = Self.contentsGravity(mode)
                // An imported view plays a GIF's frames over its still (DRViewRenderer.mm:1131),
                // only while the prototype plays: a picture of it (the Canvas, a snapshot)
                // is the still, and the Viewer put away holds the frame it reached. Effects are
                // drawn from the layer's contents, which an animation leaves alone, so a
                // filtered view holds its frame too.
                if let picture = layer as? ImageLayer {
                    let needsFrames = image != nil && node.origamiTransform && (playsVideo || picture.animated != nil)
                    let frames = needsFrames ? animatedImageProvider?(name) : nil
                    let filtered = frames != nil && node.hasValue(.effects)
                        && !LayerEffect.drawn(node.value(.effects), on: node.kind).isEmpty
                    picture.animate(frames, playing: playsVideo && !filtered)
                }
            }
            // Gray says there is no picture. One that is on its way (a fetched photo, a
            // picture an AI patch makes) leaves what is behind it showing, such as the
            // photo's color. Empty imported image slots also leave the background visible.
            let pending = name.hasPrefix("fetched:") || name.hasPrefix("ai:") || name.hasPrefix("capture:")
            let blank = name.isEmpty && node.origamiTransform
            layer.backgroundColor = image == nil && !pending && !blank ? ColorValue(white: 0.9).cgColor : nil
            layer.cornerRadius = nativeRadius
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.masksToBounds = true
        }
    }

    /// How a picture sits in its view for a Content Mode: Fit shows all of it, Stretch
    /// distorts it to the view's exact size, and Fill covers the view and crops the rest.
    static func contentsGravity(_ mode: String) -> CALayerContentsGravity {
        switch mode {
        case "Fit": .resizeAspect
        case "Stretch": .resize
        default: .resizeAspectFill
        }
    }

    /// The prototype started over: every animated GIF starts again from its first frame.
    package func restartAnimatedImages() {
        for layer in layers.values {
            (layer as? ImageLayer)?.restartAnimation()
        }
    }

    package func playerTime(for node: ResolvedLayer) -> Double {
        guard let entry = videos[Key(id: node.id, instance: node.instance)],
              entry.source == node.value(.video).textValue else { return 0 }
        return entry.player?.currentTime ?? 0
    }

    /// Read the frame already on screen. Never open another player or scan the
    /// preceding source during the tick before a changed layer is drawn.
    package func videoFrame(layer: LayerID, source: String) -> CGImage? {
        guard let entry = videos[Key(id: layer, instance: 0)], entry.source == source,
              let contents = entry.picture.contents else { return nil }
        if let buffer = entry.player?.displayedBuffer {
            let frame = CIImage(cvPixelBuffer: buffer)
            return Self.blurContext.createCGImage(frame, from: frame.extent)
        }
        guard CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return nil }
        return (contents as! CGImage)
    }

    /// A Video view shows the frame at its playhead: from its player while one plays it,
    /// and otherwise a picture made from the file at that very time.
    private func showVideo(_ node: ResolvedLayer, key: Key, in layer: CALayer) {
        // Origami puts preview frames on the video layer itself. A second clip
        // changes edge coverage when a rounded parent composites the frame.
        let direct = node.kind == .video && node.origamiTransform && !playsVideo
        let entry: VideoEntry
        if let current = videos[key], (current.picture === layer) == direct {
            entry = current
        } else {
            videos[key]?.player?.stop()
            layer.contents = nil
            entry = VideoEntry(preview: direct ? layer : nil)
            videos[key] = entry
            if !direct { layer.sublayers = [entry.picture] }
        }
        let bounds = layer.bounds
        let scaleFactor = safeContentsScale
        if !direct {
            entry.picture.frame = bounds
            entry.picture.cornerRadius = layer.cornerRadius
            entry.picture.cornerCurve = layer.cornerCurve
        }
        entry.picture.contentsGravity = Self.contentsGravity(node.value(.contentMode).textValue)
        if entry.glyph.contents == nil || entry.glyph.bounds.size != bounds.size || entry.glyph.contentsScale != scaleFactor {
            entry.glyph.contentsScale = scaleFactor
            entry.glyph.contents = symbolImage("play.rectangle.fill", weight: 400, color: ColorValue(white: 0.5), height: min(bounds.height * 0.25, 44))
        }
        entry.glyph.frame = bounds

        let source = node.value(.video).textValue
        let stored = node.value(.time).numberValue
        let rawTime = node.playhead?.time ?? stored
        let time = rawTime.isFinite ? max(rawTime, 0) : 0
        let moving = node.playhead?.isPlaying ?? false
        let sourceChanged = source != entry.source
        if sourceChanged {
            entry.player?.stop()
            entry.player = nil
            entry.source = source
            entry.picture.contents = nil
        }
        if node.kind == .video, VideoStream.isSource(source) {
            showStream(node, entry: entry)
            return
        }
        if node.kind == .lottie {
            if sourceChanged { entry.inlineAnimation = OrigamiLottie(source) }
            // An asset can be replaced under the same name. A generated resource is
            // immutable, and must never go to a file provider or the host’s metadata cache.
            if sourceChanged || entry.inlineAnimation == nil {
                let data: Data?
                if let inline = entry.inlineAnimation { data = inline.data }
                else { data = animationData?(source) }
                if entry.animation?.data != data {
                    entry.animation?.remove()
                    entry.animation = data.flatMap { LottieSurface($0, in: entry.picture) }
                }
            }
            entry.glyph.isHidden = entry.animation != nil || entry.inlineAnimation != nil || (source.isEmpty && node.origamiTransform)
            if let animation = entry.animation {
                if entry.inlineAnimation == nil { onVideoDuration?(source, animation.duration) }
                animation.show(time: time, resourceDuration: entry.inlineAnimation?.duration,
                               bounds: bounds, gravity: entry.picture.contentsGravity, scale: scaleFactor)
            } else if entry.inlineAnimation == nil, !source.isEmpty {
                onVideoFailure?(source)
            }
            return
        }
        if ResolvedLayer.isCameraFrame(source) || (node.origamiTransform && source.isEmpty) {
            layer.backgroundColor = nil
            entry.picture.contents = source.isEmpty ? nil : imageProvider?(source)
            entry.glyph.isHidden = true
            return
        }
        guard !source.isEmpty, let url = videoURL?(source) else {
            entry.player?.stop()
            entry.player = nil
            if !source.isEmpty { onVideoFailure?(source) }
            entry.picture.contents = nil
            entry.glyph.isHidden = false
            return
        }
        // The same name can come to mean another file (a movie chosen again in the Inspector).
        if let player = entry.player, player.url != url {
            player.stop()
            entry.player = nil
        }

        if playsVideo {
            let player = entry.player ?? {
                let made = VideoPlayer(url: url)
                made.picture = entry.picture
                made.glyph = entry.glyph
                made.onDuration = { [weak self] in self?.onVideoDuration?(source, $0) }
                made.onSize = { [weak self] in self?.onVideoSize?(source, $0) }
                made.onFailure = { [weak self] in self?.onVideoFailure?(source) }
                made.onFrame = { [weak entry] in entry?.effects?.redraw() }
                entry.player = made
                return made
            }()
            player.follow(
                time: time, playing: moving, rate: node.value(.playbackRate).numberValue,
                muted: node.value(.muted).boolValue, volume: node.value(.volume).numberValue
            )
            // Show an already-cached still while the player loads its first frame, without
            // blocking MainActor on synchronous AVAssetImageGenerator decoding.
            if !moving, url.isFileURL, entry.picture.contents == nil,
               let still = VideoStills.shared.cachedPicture(of: url, at: time) {
                entry.picture.contents = still
                entry.glyph.isHidden = true
            }
            return
        }

        if url.isFileURL, VideoStills.shared.duration(of: url) == nil {
            onVideoFailure?(source)
        }
        // A stopped DRAVPlayerLayer snapshots the player's position, not a pending seek.
        let previewTime = node.usesPlayerClock ? playerTime(for: node) : time
        if url.isFileURL, let still = VideoStills.shared.picture(of: url, at: previewTime, origamiPreview: node.origamiTransform) {
            if let seconds = VideoStills.shared.duration(of: url) { onVideoDuration?(source, seconds) }
            if let size = VideoStills.shared.naturalSize(of: url) { onVideoSize?(source, size) }
            entry.picture.contents = still
            entry.glyph.isHidden = true
        } else {
            entry.picture.contents = nil
            entry.glyph.isHidden = false
        }
    }

    /// The tint of the caret in a text field being typed in.
    public static let caretColor = ColorValue(red: 0, green: 0.478, blue: 1)

    /// A text field is a clipped line of text (or its placeholder) and, while it is being
    /// typed in, a blinking caret after the text. The blink is a Core Animation animation,
    /// so it costs the prototype no frames.
    private func applyField(_ node: ResolvedLayer, to layer: CALayer, width: Double, height: Double) {
        if let cursor = node.origamiFieldCursor {
            applyImportedField(node, to: layer, width: width, height: height, cursor: cursor)
            return
        }
        let clip: CALayer
        let text: CATextLayer
        let caret: CALayer
        if let parts = layer.sublayers, parts.count == 2, let existing = parts[0].sublayers?.first as? CATextLayer {
            clip = parts[0]
            text = existing
            caret = parts[1]
        } else {
            clip = CALayer()
            clip.masksToBounds = true
            clip.anchorPoint = .zero
            text = CATextLayer()
            text.anchorPoint = .zero
            text.isWrapped = false
            text.truncationMode = .none
            text.alignmentMode = .left
            clip.addSublayer(text)
            caret = CALayer()
            caret.anchorPoint = .zero
            caret.cornerRadius = 1
            layer.sublayers = [clip, caret]
        }

        let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
        let font = font(of: node, size: fontSize) as PlatformFont
        let typed = node.value(.text).textValue
        let shown = typed.isEmpty ? node.value(.placeholder).textValue : typed
        let color = finiteColor(node.value(.textColor).colorValue)
        let lineHeight = max(finite((font.ascender - font.descender + font.leading).rounded(.up)), 0)
        let textWidth = max(finite((shown as NSString).size(withAttributes: [.font: font]).width.rounded(.up)), 0)
        let typedWidth = typed.isEmpty ? 0 : textWidth

        let padding = max(min(finite(node.value(.padding).numberValue), width / 2), 0)
        let available = max(finite(width - padding * 2), 0)
        // Where the text starts inside the padding. Text longer than the field keeps its end,
        // where the typing happens, in view.
        var start = 0.0
        switch node.value(.textAlignment).textValue {
        case "Center": start = finite((available - textWidth) / 2)
        case "Right": start = finite(available - textWidth)
        default: break
        }
        if node.isEditing, typedWidth > available - 2 { start = finite(available - typedWidth - 2) }
        if !node.isEditing { start = max(start, 0) }
        let vertical = node.value(.textVerticalAlignment).textValue
        let lineY = finite(((height - lineHeight) * (vertical == "Top" ? 0 : vertical == "Bottom" ? 1 : 0.5)).rounded())

        clip.bounds = CGRect(x: 0, y: 0, width: available, height: height)
        clip.position = CGPoint(x: padding, y: 0)
        text.contentsScale = safeContentsScale
        text.string = shown
        text.font = font
        text.fontSize = fontSize
        if typed.isEmpty {
            text.foregroundColor = placeholderColor(of: node, typed: color).cgColor
        } else {
            text.foregroundColor = color.cgColor
        }
        text.truncationMode = node.isEditing ? .none : .end
        let textBoundsWidth = node.isEditing
            ? finite(textWidth + 2)
            : max(min(finite(textWidth + 2), finite(available - start)), 0)
        text.bounds = CGRect(x: 0, y: 0, width: max(textBoundsWidth, 0), height: lineHeight)
        text.position = CGPoint(x: start, y: lineY)

        caret.isHidden = !node.isEditing
        let styledCursor = node.hasValue(.cursorColor)
        let caretHeight = styledCursor ? fontSize * 1.3 : lineHeight
        caret.backgroundColor = (styledCursor ? node.value(.cursorColor).colorValue : Self.caretColor).cgColor
        caret.cornerRadius = styledCursor ? 1 : 0
        caret.bounds = CGRect(x: 0, y: 0, width: 2, height: caretHeight)
        let caretStart = typed.isEmpty
            ? max(start, 0) + (node.value(.textAlignment).textValue == "Center" ? textWidth / 2 : 0)
            : finite(start + typedWidth)
        caret.position = CGPoint(x: finite(padding + min(max(finite(caretStart), 0), available)),
                                 y: lineY + (lineHeight - caretHeight) / 2)
        blink(caret, editing: node.isEditing, styled: styledCursor)
    }

    private func placeholderColor(of node: ResolvedLayer, typed color: ColorValue) -> ColorValue {
        node.hasValue(.placeholderColor) ? finiteColor(node.value(.placeholderColor).colorValue)
            : ColorValue(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha * 0.3)
    }

    private func blink(_ caret: CALayer, editing: Bool, styled: Bool) {
        guard editing else {
            caret.removeAnimation(forKey: "blink")
            return
        }
        let duration = styled ? 1.0 : 1.1
        if caret.animation(forKey: "blink")?.duration != duration {
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = styled ? [0, 0, 1, 1] : [1, 1, 0, 0]
            blink.keyTimes = styled ? [0, 0.5, 0.5, 1] : [0, 0.55, 0.55, 1]
            blink.calculationMode = .discrete
            blink.duration = duration
            blink.repeatCount = .infinity
            caret.add(blink, forKey: "blink")
        }
    }

    /// The clear button of Origami's iOS Text Field (ios.TextField.diamond): its `Clear`
    /// shape layer, 17 points square, a circle with a cross cut out of it by parity.
    private static let clearGlyph: CGPath = {
        let path = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func curve(_ c1: (CGFloat, CGFloat), _ c2: (CGFloat, CGFloat), _ end: (CGFloat, CGFloat)) {
            path.addCurve(to: point(end.0, end.1), control1: point(c1.0, c1.1), control2: point(c2.0, c2.1))
        }
        func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: point(x, y)) }
        let near: CGFloat = 3.805579647421837, far: CGFloat = 13.194421112537384
        path.move(to: point(8.5, 17))
        curve((far, 17), (17, far), (17, 8.5))
        curve((17, near), (far, 0), (8.5, 0))
        curve((near, 0), (0, near), (0, 8.5))
        curve((0, far), (near, 17), (8.5, 17))
        path.closeSubpath()
        path.move(to: point(5.3179671466350555, 6.378679722547531))
        curve((5.025072783231735, 6.085785359144211), (5.02509406208992, 5.610892415046692), (5.3179671466350555, 5.318019330501556))
        curve((5.61083921790123, 5.0251467525959015), (6.085732668638229, 5.025124967098236), (6.37862703204155, 5.318019330501556))
        line(8.499947309494019, 7.439339607954025)
        line(10.621267080307007, 5.318019330501556)
        curve((10.914141178131104, 5.0251467525959015), (11.389033615589142, 5.025124967098236), (11.681927978992462, 5.318019330501556))
        curve((11.974822342395782, 5.610913693904877), (11.974800050258636, 6.085806638002396), (11.681927978992462, 6.378679722547531))
        line(9.560607194900513, 8.5)
        line(11.681927978992462, 10.62132078409195)
        curve((11.974822342395782, 10.914214134216309), (11.974800050258636, 11.389107584953308), (11.681927978992462, 11.681979656219482))
        curve((11.389054894447327, 11.974853754043579), (10.914161443710327, 11.974874019622803), (10.621267080307007, 11.681979656219482))
        line(8.499947309494019, 9.560659885406494)
        line(6.37862703204155, 11.681979656219482)
        curve((6.085754454135895, 11.974853754043579), (5.610861510038376, 11.974874019622803), (5.3179671466350555, 11.681979656219482))
        curve((5.025072783231735, 11.389085292816162), (5.02509406208992, 10.914192855358124), (5.3179671466350555, 10.62132078409195))
        line(7.439287424087524, 8.5)
        line(5.3179671466350555, 6.378679722547531)
        path.closeSubpath()
        return path
    }()

    /// The clear glyph's color: the Start and End of the component's Transition, whose
    /// Progress is the Clear layer's Interaction Down.
    private static let clearColor = ColorValue(red: 84.0 / 255, green: 84.0 / 255, blue: 88.0 / 255, alpha: 0.65)
    private static let pressedClearColor = ColorValue(red: 0, green: 0, blue: 0, alpha: 0.1)

    /// Origami's iOS Text Field is a component, drawn here as its layers lay out. A Text
    /// Container with 2 points of padding each side holds a row of the Placeholder Group
    /// (no width, the Placeholder text hung from it), the Display Text and the Cursor; a
    /// 32-point Clear column follows it while the clear button shows. Both text layers are
    /// Text Layers the size of their text, centered in the field's height.
    private func applyImportedField(_ node: ResolvedLayer, to layer: CALayer, width: Double, height: Double, cursor: ColorValue) {
        let container: CALayer
        let caret: CAShapeLayer
        let text: OrigamiTextLayer
        let placeholder: OrigamiTextLayer
        let clear: CAShapeLayer
        if let parts = layer.sublayers, parts.count == 2, let glyph = parts[1] as? CAShapeLayer,
            let row = parts[0].sublayers, row.count == 3, let shape = row[0] as? CAShapeLayer,
            let existing = row[1] as? OrigamiTextLayer, let hung = row[2] as? OrigamiTextLayer {
            container = parts[0]
            caret = shape
            text = existing
            placeholder = hung
            clear = glyph
        } else {
            container = CALayer()
            container.masksToBounds = true
            container.anchorPoint = .zero
            caret = CAShapeLayer()
            caret.anchorPoint = .zero
            text = OrigamiTextLayer()
            placeholder = OrigamiTextLayer()
            for part in [text, placeholder] {
                part.anchorPoint = .zero
                // A Text Layer keeps RenderLayer's clipping default (`showImported`).
                part.masksToBounds = true
            }
            // The Text Container's layers in order: the Cursor, drawn under the text, the
            // Display Text, then the Placeholder Group.
            container.sublayers = [caret, text, placeholder]
            clear = CAShapeLayer()
            clear.anchorPoint = .zero
            clear.bounds = CGRect(x: 0, y: 0, width: 17, height: 17)
            clear.path = Self.clearGlyph
            clear.fillRule = .evenOdd
            layer.sublayers = [container, clear]
        }

        let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
        let baseFont = font(of: node, size: fontSize)
        let family = node.value(.fontFamily).textValue
        let weight = finite(node.value(.fontWeight).numberValue, or: 400)
        let italic = node.value(.italic).boolValue
        // Character Spacing is bound to the Display Text, the Placeholder text and the Text
        // Size that measures the Display Text, so it spaces whichever is drawn and the overflow.
        let typography = OrigamiTextLayout.Typography(characterSpacing: node.value(.characterSpacing).numberValue)
        func measure(_ string: String) -> Size2 {
            let size = TextMeasurer.measure(string, fontSize: fontSize, weight: weight, family: family, italic: italic,
                                            maxWidth: nil, origami: true, fallbackFace: node.origamiFallbackFace,
                                            typography: typography)
            return Size2(width: max(finite(size.width), 0), height: max(finite(size.height), 0))
        }
        let typed = node.value(.text).textValue
        // Secure Text swaps bullets in for the Display Text (`fieldDisplayText`); the field
        // measures, cuts and places those, and its Text stays as typed.
        let secure = node.value(.secureText).boolValue
        let display = node.fieldDisplayText
        let editing = node.isEditing
        let clearShown = node.showsClearButton
        let containerWidth = node.fieldContainerWidth
        let inner = max(containerWidth - 4, 0)
        // The field compares the text's width (Text Size's, 0 for none) with the Text
        // Container's width as its Layer Info reports it: the last layout's, and 0 on the
        // frame the field is first laid out (`fieldInfoWidth`). Once editing ends, text that
        // overflows is cut to the longest start that fits, less 2 characters, and "..." is
        // added. Secure Text is left out of the And that cuts it: its longest start that fits
        // stays whole, with no "...". So an empty field still draws "..." until its Text
        // Container has been laid out once.
        let measuredWidth = node.fieldInfoWidth ?? containerWidth
        let fullSize = display.isEmpty ? nil : measure(display)
        let overflows = (fullSize?.width ?? 0) >= measuredWidth
        var shown = display
        if overflows, !editing {
            var fit = 0, over = display.count + 1
            while over - fit > 1 {
                let middle = (fit + over) / 2
                if measure(String(display.prefix(middle))).width <= measuredWidth { fit = middle } else { over = middle }
            }
            shown = secure ? String(display.prefix(fit)) : String(display.prefix(max(fit - 2, 0))) + "..."
        }
        let drawn = shown.isEmpty ? Size2(width: 0, height: 0) : shown == display ? fullSize ?? measure(shown) : measure(shown)
        let alignment = node.value(.textAlignment).textValue
        // The Text Container's alignment, which overflow while editing pins to the end.
        let lean: Double = editing && overflows ? 1 : alignment == "Center" ? 0.5 : alignment == "Right" ? 1 : 0
        let start = finite(2 + (inner - drawn.width) * lean)

        container.bounds = CGRect(x: 0, y: 0, width: containerWidth, height: height)
        container.position = .zero
        let scale = safeContentsScale
        let textColor = finiteColor(node.value(.textColor).colorValue)
        let textAlignment: NSTextAlignment = alignment == "Center" ? .center : alignment == "Right" ? .right : .left
        func set(_ part: OrigamiTextLayer, _ string: String, color: ColorValue, background: ColorValue) {
            if part.contentsScale != scale {
                part.contentsScale = scale
                part.setNeedsDisplay()
            }
            let inputs = ImportedText(
                text: string, styles: [], family: family, fallbackFace: node.origamiFallbackFace, size: fontSize,
                weight: weight, italic: italic, color: color, alignment: alignment, vertical: "Middle",
                singleLine: false, fonts: FontBook.generation, typography: typography
            )
            part.show(ImportedFieldText(text: inputs, background: background), alignment: textAlignment, vertical: .middle) {
                var base: [NSAttributedString.Key: Any] = [:]
                base[.foregroundColor] = PlatformColor(cgColor: inputs.color.cgColor)
                if background.alpha > 0 {
                    base[NSAttributedString.Key(kCTBackgroundColorAttributeName as String)] = background.cgColor
                }
                return OrigamiTextLayout(inputs.text, styles: [], font: baseFont, family: inputs.family,
                                         fallbackFace: inputs.fallbackFace, alignment: textAlignment,
                                         typography: inputs.typography, base: base)
            }
        }
        // The Display Text takes the Placeholder Color until there is text (Has Text), and
        // the Text Background, its own Background (DRTextLayer's bgColor).
        let placeholderTint = placeholderColor(of: node, typed: textColor)
        text.isHidden = shown.isEmpty
        if !shown.isEmpty {
            text.bounds = CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height)
            text.position = CGPoint(x: start, y: finite((height - drawn.height) / 2))
            set(text, shown, color: typed.isEmpty ? placeholderTint : textColor,
                background: finiteColor(node.value(.textBackground).colorValue))
        }
        // The Placeholder Group shows while there is no text. It starts the row and has no
        // width; the Placeholder text hangs from it by the alignment, with no Background.
        placeholder.isHidden = !typed.isEmpty
        if typed.isEmpty {
            let hint = node.value(.placeholder).textValue
            let hung = measure(hint)
            placeholder.bounds = CGRect(x: 0, y: 0, width: hung.width, height: hung.height)
            placeholder.position = CGPoint(x: finite(start - hung.width * lean), y: finite((height - hung.height) / 2))
            set(placeholder, hint, color: placeholderTint, background: .clear)
        }

        // The Animated Cursor: 2 points wide, 1.3 times the font size tall, fully rounded,
        // centered on the end of the row. Its fade is the runtime's, on the prototype's clock.
        let caretHeight = fontSize * 1.3
        caret.isHidden = !editing
        caret.fillColor = finiteColor(cursor).cgColor
        caret.contentsScale = scale
        // Animated Cursor is a Rectangle Layer. CALayer.cornerRadius rasterizes its caps differently.
        if caret.bounds.height != caretHeight {
            caret.bounds = CGRect(x: 0, y: 0, width: 2, height: caretHeight)
            let r = min(1, caretHeight / 2)
            caret.path = Corners(topLeft: r, topRight: r, bottomLeft: r, bottomRight: r,
                                 continuous: false, isPartial: false, masksContent: false).path(in: caret.bounds)
        }
        caret.position = CGPoint(x: finite(start + drawn.width - 1), y: finite((height - caretHeight) / 2))
        caret.opacity = Float(finite(node.caretOpacity ?? 1))

        // The Clear Icon is 24 points square, centered in its column, and the glyph in it.
        clear.isHidden = !clearShown
        clear.fillColor = (node.isClearPressed ? Self.pressedClearColor : Self.clearColor).cgColor
        clear.contentsScale = scale
        clear.position = CGPoint(x: finite(width - 24.5), y: finite(height / 2 - 8.5))
    }

    /// What an imported iOS Text Field's Display Text is set from: its text and the
    /// background its Text Background gives it.
    nonisolated private struct ImportedFieldText: Hashable {
        var text: ImportedText
        var background: ColorValue
    }

    /// What imported text is set from. The faces Core Text knows are part of it: a family
    /// whose file has arrived sets differently from then on.
    nonisolated private struct ImportedText: Hashable {
        var text: String
        var styles: [Value]
        var family: String
        var fallbackFace: String?
        var size: Double
        var weight: Double
        var italic: Bool
        var color: ColorValue
        var alignment: String
        var vertical: String
        var singleLine: Bool
        var fonts: Int
        var typography = OrigamiTextLayout.Typography()
    }

    /// Imported text is DRTextLayer's: DTTextBuilder's lines, placed in the whole view.
    private func showImported(_ node: ResolvedLayer, in text: OrigamiTextLayer) {
        // Origami's Text Layer has no Masks To Bounds port and keeps RenderLayer's clipping
        // default. Core Animation blends translucent fills underneath unclipped text differently.
        text.masksToBounds = true
        let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
        let baseFont = font(of: node, size: fontSize)
        let inputs = ImportedText(
            text: node.value(.text).textValue, styles: node.value(.textStyles).arrayValue,
            family: node.value(.fontFamily).textValue, fallbackFace: node.origamiFallbackFace, size: fontSize,
            weight: finite(node.value(.fontWeight).numberValue, or: 400), italic: node.value(.italic).boolValue,
            color: node.value(.textColor).colorValue, alignment: node.value(.textAlignment).textValue,
            vertical: node.value(.textVerticalAlignment).textValue, singleLine: node.value(.singleLine).boolValue,
            fonts: FontBook.generation, typography: OrigamiTextLayout.Typography(node)
        )
        let alignment: NSTextAlignment = switch inputs.alignment {
        case "Center": .center
        case "Right": .right
        default: .left
        }
        let vertical: OrigamiTextLayer.Vertical = switch inputs.vertical {
        case "Middle": .middle
        case "Bottom": .bottom
        default: .top
        }
        text.show(inputs, alignment: alignment, vertical: vertical) {
            var base: [NSAttributedString.Key: Any] = [:]
            base[.foregroundColor] = PlatformColor(cgColor: inputs.color.cgColor)
            // Origami's End truncation, which Tango imports as a single line.
            return OrigamiTextLayout(
                inputs.text, styles: inputs.styles, font: baseFont, family: inputs.family,
                fallbackFace: inputs.fallbackFace, alignment: alignment, truncates: inputs.singleLine,
                typography: inputs.typography, base: base
            ) { fields, attributes in
                // DTTextBuilder's `_dictionaryAttribute` for a Text Style Builder run.
                attributes[.foregroundColor] = PlatformColor(cgColor: fields[4].colorValue.cgColor)
                attributes[.backgroundColor] = PlatformColor(cgColor: fields[5].colorValue.cgColor)
                attributes[.strokeColor] = PlatformColor(cgColor: fields[6].colorValue.cgColor)
                // The sign is the mode: negative fills and strokes.
                attributes[.strokeWidth] = -fields[7].numberValue
                let decoration = fields[9].numberValue
                attributes[.underlineStyle] = decoration == 1 ? NSUnderlineStyle.single.rawValue
                    : decoration == 2 ? NSUnderlineStyle.double.rawValue : 0
                attributes[OrigamiTextLayer.strikethrough] = decoration == 3 ? NSUnderlineStyle.single.rawValue
                    : decoration == 4 ? NSUnderlineStyle.double.rawValue : 0
            }
        }
    }

    private func styledText(_ string: String, styles: [Value], font: CTFont, color: ColorValue) -> NSAttributedString {
        var base: [NSAttributedString.Key: Any] = [:]
        base[.foregroundColor] = PlatformColor(cgColor: color.cgColor)
        return TextMeasurer.styledText(string, styles: styles, font: font, base: base) { fields, attributes in
            attributes[.strokeWidth] = fields[7].numberValue
            for (key, index) in [(NSAttributedString.Key.foregroundColor, 4), (.backgroundColor, 5), (.strokeColor, 6)] {
                attributes[key] = PlatformColor(cgColor: fields[index].colorValue.cgColor)
            }
            switch fields[9].numberValue {
            case 1: attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            case 2: attributes[.underlineStyle] = NSUnderlineStyle.double.rawValue
            case 3: attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            case 4: attributes[.strikethroughStyle] = NSUnderlineStyle.double.rawValue
            default: break
            }
        }
    }

    /// The font a text or a text field is set in: the same `FontBook` face layout measured.
    private func font(of node: ResolvedLayer, size: Double) -> CTFont {
        let family = node.value(.fontFamily).textValue
        let weight = finite(node.value(.fontWeight).numberValue, or: 400), italic = node.value(.italic).boolValue
        if !FontBook.isSystemDesign(family), onDrawnWebAssets != nil, let asset = fontAsset(family, weight, italic) {
            drawing.insert(asset)
        }
        if !FontBook.isSystemDesign(family), onFont != nil {
            // Once per face, and again after fonts are registered (one may have failed).
            if reportedGeneration != FontBook.generation {
                reportedFonts.removeAll()
                reportedGeneration = FontBook.generation
            }
            // A cable can name a new family every frame: what was heard is forgotten past a
            // few hundred faces, and only means some are heard again.
            if reportedFonts.count >= Self.mostReportedFonts { reportedFonts.removeAll() }
            if reportedFonts.insert("\(family)|\(GoogleFonts.weight(weight))|\(italic)").inserted { onFont?(family, weight, italic) }
        }
        return FontBook.font(family: family, size: size, weight: weight, italic: italic)
    }

    /// Hears every family other than the system's that text is set in, with its weight and
    /// slant, before it is set: the host makes sure a Google family is registered (or on its
    /// way) and the editor keeps its file in the document.
    /// Hears the fetched fonts and icons (`web.…` assets) the last render drew, whenever
    /// that set changes: the whole set, which replaces what it said before, so what a
    /// document stops drawing can be let go.
    public var onDrawnWebAssets: ((Set<String>) -> Void)?
    private var drawing: Set<String> = []
    private var drawn: Set<String> = []
    private var fontAssets: [String: String?] = [:]

    private func fontAsset(_ family: String, _ weight: Double, _ italic: Bool) -> String? {
        let key = "\(family)|\(GoogleFonts.weight(weight))|\(italic)"
        if let known = fontAssets[key] { return known }
        let name = GoogleFonts.family(family).flatMap { found in
            GoogleFonts.style(of: found, weight: weight, italic: italic).map { GoogleFonts.assetName(family: found, style: $0) }
        }
        if fontAssets.count > 500 { fontAssets.removeAll() }
        fontAssets[key] = name
        return name
    }

    public var onFont: ((String, Double, Bool) -> Void)? {
        didSet { reportedFonts.removeAll() }
    }
    private var reportedFonts: Set<String> = []
    private var reportedGeneration = -1
    /// How many faces a renderer remembers having reported.
    static let mostReportedFonts = 512
    /// How many faces it remembers now; for tests.
    var reportedFontCount: Int { reportedFonts.count }

    /// Hears every face again on the next render: after a fetch failed, say, or when the
    /// document's assets changed.
    public func reportFontsAgain() { reportedFonts.removeAll() }

    /// Finds the glyphs of icon sets that are not shipped (Material Symbols): from the
    /// document's assets, or fetched. Nil, or nil for an icon, draws nothing until it is
    /// there; the host draws again when it arrives.
    public var iconProvider: ((IconName, Double) -> VectorGlyph?)?

    /// The most pixels an icon or system symbol rasterization may have on either side.
    static let maxIconPixels = 4096

    /// What a Symbol view shows: an SF Symbol sized to its height, or an icon of another set
    /// fitted into its frame.
    private func iconImage(_ value: String, weight: Double, color: ColorValue, width: Double, height: Double) -> CGImage? {
        guard let icon = IconName(value) else { return nil }
        let weight = finite(weight, or: 400)
        let color = finiteColor(color)
        if icon.set.isMaterial, onDrawnWebAssets != nil, let asset = MaterialSymbols.assetName(icon, weight: weight) {
            drawing.insert(asset)
        }
        if icon.set == .sf { return symbolImage(icon.name, weight: weight, color: color, height: height) }
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let limit = Double(Self.maxIconPixels)
        let scale = Double(safeContentsScale)
        let effectiveScale = min(scale, limit / max(width, height))
        let pixelWidth = max(min(Int((width * effectiveScale).rounded(.up)), Self.maxIconPixels), 1)
        let pixelHeight = max(min(Int((height * effectiveScale).rounded(.up)), Self.maxIconPixels), 1)
        let key = "\(icon.value)|\(weight.whole)|\(color.hex)|\(pixelWidth)x\(pixelHeight)"
        if let cached = symbolCache.image(for: key) { return cached }
        let glyph = icon.set == .lucide ? LucideIcons.glyph(icon.name, weight: weight) : iconProvider?(icon, weight)
        guard let glyph, let rendered = glyph.image(width: pixelWidth, height: pixelHeight, color: color.cgColor) else { return nil }
        symbolCache.insert(rendered, for: key)
        return rendered
    }

    /// Drawn icons and symbols, the one used longest ago let go first: one at a time, not
    /// all at once, which drew every icon of a busy screen again on the next frame.
    private var symbolCache = ImageCache(mostBytes: LayerRenderer.mostSymbolBytes, mostEntries: 400)
    /// How many bytes of drawn icons and symbols a renderer keeps.
    static let mostSymbolBytes = 32 * 1024 * 1024
    /// What the drawn icons and symbols hold now; for tests.
    var symbolCacheUse: (entries: Int, bytes: Int) { (symbolCache.count, symbolCache.bytes) }

    /// A system symbol drawn in one color, sized to the layer's height.
    private func symbolImage(_ name: String, weight: Double, color: ColorValue, height: Double) -> CGImage? {
        guard height.isFinite, height > 0, !name.isEmpty else { return nil }
        let weight = finite(weight, or: 400)
        let color = finiteColor(color)
        let limit = Double(Self.maxIconPixels)
        let rawPixels = (height * Double(safeContentsScale)).rounded(.up)
        let pixels = rawPixels.isFinite ? max(min(Int(min(rawPixels, limit)), Self.maxIconPixels), 1) : Self.maxIconPixels
        let key = "\(name)|\(weight.whole)|\(color.hex)|\(pixels)"
        if let cached = symbolCache.image(for: key) { return cached }
        let pointSize = min(height, limit) * 0.8
        guard pointSize > 0 else { return nil }
        #if canImport(AppKit)
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: fontWeight(weight))
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(cgColor: color.cgColor) ?? .black]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration), image.size.width > 0, image.size.height > 0
        else { return nil }
        let scale = Double(pixels) / max(image.size.height, 1)
        let rawWidth = (image.size.width * scale).rounded(.up)
        guard rawWidth.isFinite, rawWidth >= 1 else { return nil }
        let width: Int
        let drawHeight: Int
        if rawWidth > limit {
            let down = limit / rawWidth
            width = Self.maxIconPixels
            drawHeight = max(min(Int((Double(pixels) * down).rounded(.up)), Self.maxIconPixels), 1)
        } else {
            width = max(Int(rawWidth), 1)
            drawHeight = pixels
        }
        guard let context = CGContext(
            data: nil, width: width, height: drawHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: drawHeight))
        NSGraphicsContext.restoreGraphicsState()
        let rendered = context.makeImage()
        #else
        let configuration = UIImage.SymbolConfiguration(font: .systemFont(ofSize: pointSize, weight: fontWeight(weight)))
            .applying(UIImage.SymbolConfiguration(paletteColors: [UIColor(cgColor: color.cgColor)]))
        guard let image = UIImage(systemName: name, withConfiguration: configuration),
              image.size.width > 0, image.size.height > 0
        else { return nil }
        let scale = Double(pixels) / max(image.size.height, 1)
        let rawWidth = (image.size.width * scale).rounded(.up)
        guard rawWidth.isFinite, rawWidth >= 1 else { return nil }
        let width: Int
        let drawHeight: Int
        if rawWidth > limit {
            let down = limit / rawWidth
            width = Self.maxIconPixels
            drawHeight = max(min(Int((Double(pixels) * down).rounded(.up)), Self.maxIconPixels), 1)
        } else {
            width = max(Int(rawWidth), 1)
            drawHeight = pixels
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: width, height: drawHeight)
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
        #endif
        if let rendered { symbolCache.insert(rendered, for: key) }
        return rendered
    }

    private func applyShadow(_ node: ResolvedLayer, to layer: CALayer, path: CGPath?) {
        let radius = finite(node.value(.shadowRadius).numberValue).clampedFinite(0...LayerRenderer.maxShadowRadius)
        // Origami can cast a hard shadow. Older Tango documents use zero radius for off.
        let separateOpacity = node.origamiTransform && node.hasValue(.shadowOpacity)
        let opacity = finite(node.value(.shadowOpacity).numberValue).clampedFinite(0...1)
        guard opacity > 0, radius > 0 || separateOpacity else {
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            return
        }
        let color = finiteColor(node.value(.shadowColor).colorValue)
        let offset = node.value(.shadowOffset).pointValue
        if separateOpacity {
            layer.shadowColor = color.cgColor
            layer.shadowOpacity = Float(opacity)
        } else {
            layer.shadowColor = ColorValue(red: color.red, green: color.green, blue: color.blue).cgColor
            layer.shadowOpacity = Float(color.alpha * opacity)
        }
        layer.shadowRadius = radius
        layer.shadowOffset = CGSize(width: finite(offset.x), height: finite(offset.y))
        layer.shadowPath = path
    }

    private func fontWeight(_ value: Double) -> PlatformFont.Weight {
        switch finite(value, or: 400) {
        case ..<150: .ultraLight
        case ..<250: .thin
        case ..<350: .light
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        case ..<750: .bold
        case ..<850: .heavy
        default: .black
        }
    }
}

extension ColorValue {
    public nonisolated var cgColor: CGColor {
        func component(_ value: Double, fallback: Double = 0) -> CGFloat {
            value.isFinite ? min(max(value, 0), 1) : fallback
        }
        return CGColor(
            srgbRed: component(red),
            green: component(green),
            blue: component(blue),
            alpha: component(alpha, fallback: 1)
        )
    }
}

/// Pictures kept by a name, the one used longest ago let go first, held to a number of
/// entries and of bytes. A picture larger than the bytes allowed is still kept, alone.
struct ImageCache {
    let mostBytes: Int
    let mostEntries: Int
    private var images: [String: (image: CGImage, cost: Int)] = [:]
    private var order: [String] = []
    private(set) var bytes = 0

    init(mostBytes: Int, mostEntries: Int) {
        self.mostBytes = mostBytes
        self.mostEntries = mostEntries
    }

    var count: Int { images.count }

    /// The picture, which now counts as just used.
    mutating func image(for key: String) -> CGImage? {
        guard let entry = images[key] else { return nil }
        if order.last != key, let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
        return entry.image
    }

    mutating func insert(_ image: CGImage, for key: String) {
        if let old = images.removeValue(forKey: key) {
            bytes -= old.cost
            order.removeAll { $0 == key }
        }
        let cost = max(image.bytesPerRow * image.height, image.width * image.height * 4)
        images[key] = (image, cost)
        order.append(key)
        bytes += cost
        while order.count > 1, order.count > mostEntries || bytes > mostBytes {
            let first = order.removeFirst()
            if let gone = images.removeValue(forKey: first) { bytes -= gone.cost }
        }
    }
}
