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
    /// Captures the first rendered instance of a view in its own coordinate space.
    public func snapshot(layer id: LayerID) -> CGImage? {
        guard let layer = layers[Key(id: id, instance: 0)] else { return nil }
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
    /// The inside border of a view whose partial corner mask is drawn with a path, since
    /// the layer's own border cannot follow that path.
    private var borders: [Key: CAShapeLayer] = [:]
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
    private final class VideoEntry {
        let picture = CALayer()
        let glyph = CALayer()
        var source = ""
        var player: VideoPlayer?
        var animation: LottieSurface?

        init() {
            picture.masksToBounds = true
            glyph.contentsGravity = .center
            picture.addSublayer(glyph)
        }
    }

    private var videos: [Key: VideoEntry] = [:]
    /// For views that blur what is behind them: the layer under the view's children that
    /// shows the blurred picture with the view's fill over it.
    private var backdrops: [Key: CALayer] = [:]
    /// An imported ios.Screen's Push backdrop and edge shadow, under its content while it
    /// is being pushed or dismissed (`ResolvedLayer.importedPush`).
    private struct PushDecoration {
        let backdrop: CALayer
        let shadow: CAGradientLayer
    }
    private var pushes: [Key: PushDecoration] = [:]
    /// Width of the edge shadow Origami's ios.Screen rides just left of its content.
    static let importedPushEdgeWidth = 10.0
    /// The Push Background's black at full Progress, and the edge shadow's black on its
    /// right edge, as fractions of a point's alpha.
    static let importedPushBackdropAlpha = 0.1
    static let importedPushEdgeAlpha = 0.166
    /// The blurring views of the tree being rendered, each with its place in `visits`.
    private var pendingBackdrops: [(view: CALayer, backdrop: CALayer, radius: CGFloat, order: Int)] = []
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
    /// Supplies the live picture for Camera views. Without one they show a placeholder.
    public var cameraLayerProvider: (() -> CALayer?)?
    /// Finds the file or web address a Video view's `video` names. Without one, or for a
    /// name it does not know, the view shows a placeholder.
    public var videoURL: ((String) -> URL?)?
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
        let screen = sync(tree, seen: &seen)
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
            surfaces[key] = nil
            drawings[key] = nil
            scenes[key] = nil
            particles[key] = nil
            backdrops[key] = nil
            dropPushDecoration(for: key)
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
        // What only reads the views inside it is drawn first, innermost first. Then, back to
        // front in one pass, whatever reads what is behind it: blurring views and shaders
        // that ask, mixed as the tree has them, so each sees this frame's of those behind it.
        var plain: [(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)] = []
        var behind: [BehindReader] = blurred.map { .blur(view: $0.view, backdrop: $0.backdrop, radius: $0.radius, order: $0.order) }
        for item in shaders {
            if ShaderSource.interface(of: item.shader.source).readsBehind {
                behind.append(.glass(surface: item.surface, shader: item.shader, size: item.size, view: item.view, order: item.order))
            } else {
                plain.append(item)
            }
        }
        behind = LayerRenderer.backToFront(behind)
        // Only Background Blur still reads back on the CPU. For glass, the
        // backdrop and effect follow earlier scene and shader passes on the
        // same queue. Give the compositor the surfaces submitted this frame.
        let waits = waitsForGPU || !blurred.isEmpty || (!usesMetalBackdrop && !behind.isEmpty)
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
        for item in plain {
            item.surface.draw(item.shader, size: item.size, scale: contentsScale, textureURL: shaderTextureURL, timing: timing, synchronous: waits)
            if !waits, !behind.isEmpty { latest[ObjectIdentifier(item.surface.display)] = item.surface.latest }
        }
        for (index, reader) in behind.enumerated() {
            switch reader {
            case let .blur(view, backdrop, radius, _):
                drawBackdrop(backdrop, behind: view, radius: radius)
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

    /// A view that reads what is drawn behind it: one that blurs it, or a shader that asks for it.
    enum BehindReader {
        case blur(view: CALayer, backdrop: CALayer, radius: CGFloat, order: Int)
        case glass(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)

        var order: Int {
            switch self {
            case let .blur(_, _, _, order), let .glass(_, _, _, _, order): order
            }
        }
    }

    /// The views that read what is behind them, back to front: the order the tree paints
    /// them in, so each is drawn after everything it can see.
    static func backToFront(_ readers: [BehindReader]) -> [BehindReader] {
        readers.sorted { $0.order < $1.order }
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

    /// The layer that shows what is behind a view, blurred. It is filled in `drawBackdrop`,
    /// once the whole tree is where it belongs.
    private func backdrop(for key: Key, in layer: CALayer, node: ResolvedLayer, radius: CGFloat, order: Int) -> CALayer {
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
        let fill = node.value(.fill).colorValue.cgColor
        back.sublayers?.last?.frame = back.bounds
        back.sublayers?.last?.backgroundColor = fill
        layer.backgroundColor = nil
        let shapeCorners = roundedCorners(of: node)
        if (shapeCorners.isPartial || node.origamiRectangle), !node.hasValue(.shapePath) {
            (layer as? CAShapeLayer)?.fillColor = nil
        }
        pendingBackdrops.append((layer, back, radius, order))
        return back
    }

    /// Takes a picture of what is drawn before `view` where it stands, blurs it, lays the
    /// view's fill over it and gives it to `back`. The picture is made the way snapshots
    /// are, so it is the same in a window, in a recording and with no window at all.
    private func drawBackdrop(_ back: CALayer, behind view: CALayer, radius: CGFloat) {
        // The radius is in the prototype's points; on screen it is as much larger as the view is.
        let radius = finite(radius) * zoom(of: view)
        let area = isOnScreen(view) ? view.convert(view.bounds, to: rootLayer).intersection(rootLayer.bounds) : .zero
        // Half the pixels are plenty for something blurred, and a quarter of the work.
        let scale = min(max(contentsScale.isFinite ? contentsScale : 1, 0.25), 1) * (radius >= 4 ? 0.5 : 1)
        let margin = (radius * 2).rounded(.up)
        guard radius.isFinite, radius > 0, area.origin.x.isFinite, area.origin.y.isFinite,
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
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let inner = CGRect(x: margin * scale, y: margin * scale, width: area.width * scale, height: area.height * scale)
        let soft = CIImage(cgImage: picture).clampedToExtent()
            .applyingGaussianBlur(sigma: Double(radius * scale) / 2)
            .cropped(to: extent)
        let image = LayerRenderer.blurContext.createCGImage(soft, from: inner, format: .RGBA8, colorSpace: ShaderSurface.colorSpace)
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

    // Internal inspection helpers for tests.
    func videoPlayer(for id: LayerID, instance: Int = 0) -> VideoPlayer? { videos[Key(id: id, instance: instance)]?.player }
    func hasVideoEntry(for id: LayerID, instance: Int = 0) -> Bool { videos[Key(id: id, instance: instance)] != nil }
    func hasDrawingEntry(for id: LayerID, instance: Int = 0) -> Bool { drawings[Key(id: id, instance: instance)] != nil }
    func hasBackdropEntry(for id: LayerID, instance: Int = 0) -> Bool { backdrops[Key(id: id, instance: instance)] != nil }

    // MARK: Reconciliation

    private func makeLayer(for kind: LayerKind) -> CALayer {
        switch kind {
        case .ellipse, .view:
            return CAShapeLayer()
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
            path.move(to: CGPoint(x: box.midX, y: minY))
            path.addLine(to: CGPoint(x: maxX - topRight, y: minY))
            if topRight > 0 {
                path.addArc(center: CGPoint(x: maxX - topRight, y: minY + topRight), radius: topRight,
                            startAngle: -.pi / 2, endAngle: 0, clockwise: false)
            }
            path.addLine(to: CGPoint(x: maxX, y: maxY - bottomRight))
            if bottomRight > 0 {
                path.addArc(center: CGPoint(x: maxX - bottomRight, y: maxY - bottomRight), radius: bottomRight,
                            startAngle: 0, endAngle: .pi / 2, clockwise: false)
            }
            path.addLine(to: CGPoint(x: minX + bottomLeft, y: maxY))
            if bottomLeft > 0 {
                path.addArc(center: CGPoint(x: minX + bottomLeft, y: maxY - bottomLeft), radius: bottomLeft,
                            startAngle: .pi / 2, endAngle: .pi, clockwise: false)
            }
            path.addLine(to: CGPoint(x: minX, y: minY + topLeft))
            if topLeft > 0 {
                path.addArc(center: CGPoint(x: minX + topLeft, y: minY + topLeft), radius: topLeft,
                            startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: false)
            }
            path.closeSubpath()
            return path
        }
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

    private func sync(_ node: ResolvedLayer, seen: inout Set<Key>) -> CALayer {
        let key = Key(id: node.id, instance: node.instance)
        seen.insert(key)
        let order = visits
        visits += 1
        let layer: CALayer
        let surface = node.kind == .view && node.shader != nil ? surfaces[key] ?? ShaderCompiler.shared.map(ShaderSurface.init) : nil
        if let existing = layers[key], kinds[key] == node.kind, (surfaces[key] == nil) == (surface == nil) {
            layer = existing
        } else {
            if kinds[key] != node.kind {
                clippers[key] = nil
                cornerMasks[key]?.removeFromSuperlayer()
                cornerMasks[key] = nil
                maskContainers[key]?.sublayers?.forEach { $0.removeFromSuperlayer() }
                maskContainers[key]?.mask = nil
                maskContainers[key] = nil
                borders[key]?.removeFromSuperlayer()
                borders[key] = nil
                drawings[key] = nil
                scenes[key] = nil
                particles[key] = nil
                backdrops[key] = nil
                dropPushDecoration(for: key)
                videos.removeValue(forKey: key)?.player?.stop()
            }
            layer = makeLayer(for: node.kind)
            layers[key] = layer
            kinds[key] = node.kind
        }

        surfaces[key] = surface
        let strokeWidth = visibleStrokeWidth(of: node)
        apply(node, to: layer, strokeWidth: strokeWidth)
        if node.kind != .view {
            applyCornerMask(to: node, key: key, layer: layer)
        }

        if let surface, let shader = node.shader {
            // The view's fill and the views in it go into a picture; the layer on screen
            // shows what the shader makes of it, and keeps the corners, border and shadow.
            clippers[key] = nil
            drawings[key] = nil
            scenes[key] = nil
            backdrops[key] = nil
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
            let corners = roundedCorners(of: node)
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
        children.reserveCapacity(node.children.count)
        for child in node.paintOrder {
            let content = sync(child, seen: &seen)
            // Siblings below the page keep its fill undimmed and its children clipped.
            if child.isPage {
                let pageKey = Key(id: child.id, instance: child.instance)
                if let push = child.importedPush {
                    let decoration = pushDecoration(for: pageKey, node: child, push: push)
                    decoration.backdrop.zPosition = content.zPosition
                    decoration.shadow.zPosition = content.zPosition
                    children.append(decoration.backdrop)
                    children.append(decoration.shadow)
                } else if !pushes.isEmpty {
                    dropPushDecoration(for: pageKey)
                }
            }
            children.append(content)
        }
        let mask = node.isMaskGroup && !children.isEmpty ? children.removeFirst() : nil
        // Offscreen CALayer.render(in:) paints in sublayer order, ignoring zPosition.
        if children.contains(where: { $0.zPosition != 0 }) {
            children.sort { $0.zPosition < $1.zPosition }
        }
        if node.kind == .view {
            let corners = roundedCorners(of: node)
            let customPath = node.hasValue(.shapePath)
            let layerCornerMask = corners.isPartial && customPath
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
        if node.hasValue(.shimmer), case let .number(progress) = node.value(.shimmer), progress.isFinite, progress >= 0 {
            let width = layer.bounds.width
            let height = layer.bounds.height
            let slope = max(node.hasValue(.shimmerWidth) ? CGFloat(finite(node.value(.shimmerWidth).numberValue)) : width * 0.5, 0)
            let band = layer.sublayers?.last as? CAGradientLayer ?? CAGradientLayer()
            band.frame = CGRect(x: finite(-2 * slope + (width + 4 * slope) * CGFloat(progress)), y: 0,
                                width: 2 * slope, height: height)
            band.colors = [ColorValue.clear.cgColor, ColorValue.black.cgColor, ColorValue.clear.cgColor]
            band.locations = [NSNumber(value: 0.0), NSNumber(value: 0.5), NSNumber(value: 1.0)]
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            layer.masksToBounds = true
            children.append(band)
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
        // And under that, what is behind the view, blurred, when it asks for it.
        let blur = node.kind == .view ? CGFloat(finite(node.value(.backgroundBlur).numberValue)) : 0
        if blur > 0 {
            children.insert(backdrop(for: key, in: layer, node: node, radius: min(blur, 100), order: order), at: 0)
        } else {
            backdrops[key] = nil
        }
        let host = contentHost(of: node, key: key, in: layer, strokeWidth: strokeWidth)
        if node.kind == .view || node.kind == .ellipse {
            let corners = roundedCorners(of: node)
            let customPath = node.hasValue(.shapePath)
            let drawsBorder = node.kind == .ellipse
                ? node.origamiBorderPosition != nil && node.origamiBorderPosition != .center
                : !customPath && (corners.isPartial || node.origamiRectangle || node.origamiBorderPosition != nil)
            if drawsBorder, strokeWidth > 0 {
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
                border.path = node.kind == .ellipse
                    ? CGPath(ellipseIn: layer.bounds.insetBy(dx: inset, dy: inset), transform: nil)
                    : corners.path(in: layer.bounds, inset: inset)
                // Origami casts from the border centerline, including its inside/outside adjustment.
                if node.origamiBorderPosition != nil, layer.shadowOpacity > 0 {
                    layer.shadowPath = border.path
                }
                border.strokeColor = node.value(.strokeColor).colorValue.cgColor
                border.lineWidth = node.origamiBorderPosition == .inside ? inset * 2 : strokeWidth
                border.lineCap = .butt
                border.lineJoin = .miter
                border.strokeStart = finite(node.value(.strokeStart).numberValue).clampedFinite(0...1)
                border.strokeEnd = finite(node.value(.strokeEnd).numberValue, or: 1).clampedFinite(0...1)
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
    private func pushDecoration(for key: Key, node: ResolvedLayer, push: ImportedPush) -> PushDecoration {
        let decoration: PushDecoration
        if let existing = pushes[key] {
            decoration = existing
        } else {
            let backdrop = CALayer()
            backdrop.backgroundColor = ColorValue.black.cgColor
            let shadow = CAGradientLayer()
            shadow.colors = [ColorValue.clear.cgColor, ColorValue(white: 0, alpha: Self.importedPushEdgeAlpha).cgColor]
            shadow.startPoint = CGPoint(x: 0, y: 0.5)
            shadow.endPoint = CGPoint(x: 1, y: 0.5)
            decoration = PushDecoration(backdrop: backdrop, shadow: shadow)
            pushes[key] = decoration
        }
        let progress = finite(push.progress).clampedFinite(0...1)
        let eased = 1 - (1 - progress) * (1 - progress)
        let origin = node.origin
        let size = node.size
        let width = max(finite(size.width), 0)
        let height = max(finite(size.height), 0)
        decoration.backdrop.frame = CGRect(x: finite(node.value(.pageOffsetX).numberValue), y: 0, width: width, height: height)
        decoration.backdrop.opacity = Float(Self.importedPushBackdropAlpha * eased)
        decoration.shadow.frame = CGRect(x: finite(origin.x) - Self.importedPushEdgeWidth, y: 0,
                                         width: Self.importedPushEdgeWidth, height: height)
        decoration.shadow.opacity = Float(push.presenting ? 1 - eased : eased)
        return decoration
    }

    /// Takes an imported screen's Push decoration out of the layer tree and lets it go.
    private func dropPushDecoration(for key: Key) {
        guard let decoration = pushes.removeValue(forKey: key) else { return }
        decoration.backdrop.removeFromSuperlayer()
        decoration.shadow.removeFromSuperlayer()
    }

    private func visibleStrokeWidth(of node: ResolvedLayer) -> CGFloat {
        guard node.kind == .view || node.kind == .ellipse else { return 0 }
        let width = max(finite(node.value(.strokeWidth).numberValue), 0)
        guard width > 0, node.origamiBorderPosition != nil, !node.hasValue(.shapePath) else { return width }
        // StrokeSettingsIsVisible omits empty butt-cap trims entirely. An invisible
        // border must not create a wrapper or replace a group's composite shadow.
        let start = finite(node.value(.strokeStart).numberValue)
        let end = finite(node.value(.strokeEnd).numberValue, or: 1)
        guard width > 0.0001, node.value(.strokeColor).colorValue.alpha > 0.01,
              abs(start - end) >= Double.ulpOfOne else { return 0 }
        return width
    }

    /// When an imported view clips and casts a shadow, Origami composites its fill with
    /// the clipped children, not the shadow wrapper. They differ at fractional offsets.
    private func contentHost(of node: ResolvedLayer, key: Key, in layer: CALayer, strokeWidth: CGFloat) -> CALayer {
        let shadowRadius = finite(node.value(.shadowRadius).numberValue).clampedFinite(0...LayerRenderer.maxShadowRadius)
        let corners = roundedCorners(of: node)
        let customPath = node.hasValue(.shapePath)
        let clipsCorners = corners.masksContent
            || (!customPath && node.clips && (corners.isPartial || (node.origamiRectangle && corners.radius > 0)))
        let bordered = node.origamiBorderPosition != nil && !customPath && strokeWidth > 0
        guard node.kind == .view, (node.clips && (shadowRadius > 0 || bordered)) || clipsCorners else {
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
        if corners.masksContent || (node.origamiTransform && node.clips && (shadowRadius > 0 || bordered)) {
            clipper.name = shadowRadius > 0 ? PerspectiveSnapshot.shadowContent : nil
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
        let scale = finite(node.scale, or: 1)
        let x = finite(node.rotationX) * .pi / 180
        let y = finite(node.rotationY) * .pi / 180
        let z = finite(node.rotation) * .pi / 180
        guard node.origamiTransform else {
            let cx = cos(x), sx = sin(x), cy = cos(y), sy = sin(y), cz = cos(z), sz = sin(z)
            var transform = CATransform3DIdentity
            transform.m11 = scale * (cy * cz + sy * sx * sz)
            transform.m12 = scale * cx * sz
            transform.m13 = scale * (-sy * cz + cy * sx * sz)
            transform.m21 = scale * (-cy * sz + sy * sx * cz)
            transform.m22 = scale * cx * cz
            transform.m23 = scale * (sy * sz + cy * sx * cz)
            transform.m31 = scale * sy * cx
            transform.m32 = -scale * sx
            // CALayer.render(in:) ignores non-affine transforms, including a scaled Z axis.
            transform.m33 = x == 0 && y == 0 ? 1 : scale * cy * cx
            return transform
        }
        // An angle this small moves no pixel, but its cosine is not exactly 1, which alone
        // makes the transform non-affine and so unrenderable by CALayer.render(in:). Origami
        // gates rotations on machine epsilon; treat angles this small as zero so a layer at
        // rest keeps the affine transform (Z rotation and scale still draw).
        let rest = 1e-5
        let rx = abs(x) < rest ? 0 : x
        let ry = abs(y) < rest ? 0 : y
        let rawZ = finite(node.positionZ)
        let positionZ = abs(rawZ) < rest ? 0 : rawZ
        var transform = CATransform3DIdentity
        if rx == 0 && ry == 0 && positionZ == 0 {
            if z != 0 { transform = CATransform3DRotate(transform, z, 0, 0, 1) }
            if scale != 1 { transform = CATransform3DScale(transform, scale, scale, 1) }
            return transform
        }
        // X or Y rotation and Z position bring perspective; Z rotation alone does not.
        if screenWidth > 0 { transform.m34 = -1.0 / screenWidth }
        if rx != 0 { transform = CATransform3DRotate(transform, rx, 1, 0, 0) }
        if ry != 0 { transform = CATransform3DRotate(transform, ry, 0, 1, 0) }
        if z != 0 { transform = CATransform3DRotate(transform, z, 0, 0, 1) }
        if scale != 1 { transform = CATransform3DScale(transform, scale, scale, scale) }
        if positionZ != 0 { transform = CATransform3DTranslate(transform, 0, 0, positionZ) }
        return transform
    }

    private func apply(_ node: ResolvedLayer, to layer: CALayer, strokeWidth: CGFloat) {
        let size = node.size
        let origin = node.origin
        let width = max(finite(size.width), 0)
        let height = max(finite(size.height), 0)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let scaleFactor = safeContentsScale

        layer.bounds = bounds
        let pivot = node.pivot
        let px = finite(pivot.x, or: 0.5), py = finite(pivot.y, or: 0.5)
        layer.anchorPoint = CGPoint(x: px, y: py)
        layer.anchorPointZ = finite(node.pivotZ)
        layer.position = CGPoint(x: finite(finite(origin.x) + width * px), y: finite(finite(origin.y) + height * py))
        layer.zPosition = finite(node.positionZ)
        layer.transform = transform(for: node)
        layer.opacity = Float(min(max(finite(node.opacity, or: 1), 0), 1))
        if layer.contentsScale != scaleFactor {
            layer.contentsScale = scaleFactor
            // Text keeps the picture it made at the old density, and inside a shader view,
            // which is drawn off screen, nothing makes it draw another: on iOS it then
            // shows twice, at two sizes. So it is drawn again here, at once.
            if layer is CATextLayer {
                layer.contents = nil
                layer.setNeedsDisplay()
                layer.displayIfNeeded()
            }
        }

        let corners = roundedCorners(of: node)
        let cornerRadius = corners.radius
        let partialCorners = corners.isPartial
        let cornerCurve: CALayerCornerCurve = corners.continuous ? .continuous : .circular
        let nativeRadius: CGFloat = partialCorners ? 0 : cornerRadius

        switch node.kind {
        case .screen:
            layer.backgroundColor = node.value(.fill).colorValue.cgColor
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
            if let live = cameraLayerProvider?() {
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
            // The picture is a sublayer, managed in `showVideo`; around it, the fill.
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
            guard let shape = layer as? CAShapeLayer else { break }
            let customPath = node.hasValue(.shapePath)
            let separateBorder = node.origamiBorderPosition != nil && !customPath
            let trimmed = !separateBorder && (node.value(.strokeStart).numberValue != 0 || node.value(.strokeEnd).numberValue != 1)
            let fill = node.value(.fill).colorValue.cgColor
            let stroke = node.value(.strokeColor).colorValue.cgColor
            let drawsCornerPath = !customPath && !corners.masksContent && (partialCorners || node.origamiRectangle)
            // An imported group without a border casts from its composited alpha.
            // A separate border supplies its own adjusted path when it is installed.
            let compositeShadow = node.origamiTransform && !customPath && strokeWidth == 0 && !node.children.isEmpty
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
            shape.path = customPath || trimmed || drawsCornerPath ? path : nil
            // Origami appends Union contours unchanged and fills by parity.
            shape.fillRule = customPath && node.origamiTransform ? .evenOdd : .nonZero
            shape.lineWidth = strokeWidth
            shape.strokeStart = finite(node.value(.strokeStart).numberValue).clampedFinite(0...1)
            shape.strokeEnd = finite(node.value(.strokeEnd).numberValue, or: 1).clampedFinite(0...1)
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.borderColor = stroke
            if drawsCornerPath || corners.masksContent {
                shape.fillColor = corners.masksContent ? nil : fill
                shape.strokeColor = nil
                shape.lineCap = .butt
                layer.backgroundColor = corners.masksContent ? fill : nil
                layer.cornerRadius = 0
                layer.borderWidth = 0
            } else {
                shape.fillColor = customPath ? fill : nil
                shape.strokeColor = customPath || trimmed ? stroke : nil
                shape.lineCap = customPath ? .round : .butt
                layer.backgroundColor = customPath ? nil : fill
                layer.cornerRadius = partialCorners ? 0 : cornerRadius
                layer.borderWidth = customPath || trimmed || separateBorder ? 0 : strokeWidth
            }
            applyShadow(node, to: layer, path: compositeShadow || borderShadow ? nil : path)
            layer.masksToBounds = node.clips && layer.shadowOpacity == 0 && !borderShadow && !corners.masksContent

        case .ellipse:
            guard let shape = layer as? CAShapeLayer else { break }
            let path = CGPath(ellipseIn: bounds, transform: nil)
            shape.path = path
            shape.fillColor = node.value(.fill).colorValue.cgColor
            shape.lineWidth = strokeWidth
            shape.strokeStart = finite(node.value(.strokeStart).numberValue).clampedFinite(0...1)
            shape.strokeEnd = finite(node.value(.strokeEnd).numberValue, or: 1).clampedFinite(0...1)
            let centered = node.origamiBorderPosition == nil || node.origamiBorderPosition == .center
            shape.strokeColor = centered && strokeWidth > 0 ? node.value(.strokeColor).colorValue.cgColor : nil
            applyShadow(node, to: layer, path: path)

        case .text:
            guard let text = layer as? CATextLayer else { break }
            // Origami text keeps RenderLayer's clipping default. Core Animation blends
            // translucent fills underneath unclipped text differently.
            text.masksToBounds = node.origamiTransform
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
                    styles: styles, maxWidth: singleLine ? nil : width, origami: node.origamiTransform
                )
                if measured.height > 0, measured.height < height {
                    // CATextLayer draws at the top. Inset its drawing box without
                    // moving the pivot about which the full view rotates and scales.
                    let offset = (height - measured.height) * (vertical == "Middle" ? 0.5 : 1)
                    // DRTextLayer covers the whole view, so imported text runs on to the
                    // view's bottom edge. A clip that stops short of the view's edges
                    // brings back the translucent-fill compositing the clip removes.
                    let drawn = node.origamiTransform ? height - offset : measured.height
                    text.bounds.size.height = drawn
                    text.anchorPoint.y = (height * py - offset) / drawn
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
            layer.contents = name.isEmpty ? nil : imageProvider?(name)
            // Gray says there is no picture. One that is on its way (a fetched photo, a
            // picture an AI patch makes) leaves what is behind it showing, such as the
            // photo's color. Empty imported image slots also leave the background visible.
            let pending = name.hasPrefix("fetched:") || name.hasPrefix("ai:") || name.hasPrefix("capture:")
            let blank = name.isEmpty && node.origamiTransform
            layer.backgroundColor = layer.contents == nil && !pending && !blank ? ColorValue(white: 0.9).cgColor : nil
            layer.contentsGravity = node.value(.contentMode).textValue == "Fit" ? .resizeAspect : .resizeAspectFill
            layer.cornerRadius = nativeRadius
            layer.cornerCurve = cornerCurve
            layer.maskedCorners = CACornerMask(rawValue: 15)
            layer.masksToBounds = true
        }
    }

    /// A Video view shows the frame at its playhead: from its player while one plays it,
    /// and otherwise a picture made from the file at that very time.
    private func showVideo(_ node: ResolvedLayer, key: Key, in layer: CALayer) {
        let entry = videos[key] ?? VideoEntry()
        videos[key] = entry
        if layer.sublayers?.first !== entry.picture || layer.sublayers?.count != 1 { layer.sublayers = [entry.picture] }
        let bounds = layer.bounds
        let scaleFactor = safeContentsScale
        entry.picture.frame = bounds
        entry.picture.cornerRadius = layer.cornerRadius
        entry.picture.cornerCurve = layer.cornerCurve
        entry.picture.contentsGravity = node.value(.contentMode).textValue == "Fit" ? .resizeAspect : .resizeAspectFill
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
        if source != entry.source {
            entry.player?.stop()
            entry.player = nil
            entry.source = source
            entry.picture.contents = nil
        }
        if node.kind == .lottie {
            let data = animationData?(source)
            if entry.animation?.data != data {
                entry.animation?.remove()
                entry.animation = data.flatMap { LottieSurface($0, in: entry.picture) }
            }
            entry.glyph.isHidden = entry.animation != nil
            if let animation = entry.animation {
                onVideoDuration?(source, animation.duration)
                animation.show(time: time, bounds: bounds, fit: entry.picture.contentsGravity == .resizeAspect, scale: scaleFactor)
            } else if !source.isEmpty {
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
        if url.isFileURL, let still = VideoStills.shared.picture(of: url, at: time) {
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
            let placeholder = node.hasValue(.placeholderColor) ? finiteColor(node.value(.placeholderColor).colorValue)
                : ColorValue(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha * 0.3)
            text.foregroundColor = placeholder.cgColor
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
        if node.isEditing {
            let duration = styledCursor ? 1.0 : 1.1
            if caret.animation(forKey: "blink")?.duration != duration {
                let blink = CAKeyframeAnimation(keyPath: "opacity")
                blink.values = styledCursor ? [0, 0, 1, 1] : [1, 1, 0, 0]
                blink.keyTimes = styledCursor ? [0, 0.5, 0.5, 1] : [0, 0.55, 0.55, 1]
                blink.calculationMode = .discrete
                blink.duration = duration
                blink.repeatCount = .infinity
                caret.add(blink, forKey: "blink")
            }
        } else {
            caret.removeAnimation(forKey: "blink")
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
        guard radius > 0 else {
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            return
        }
        let color = finiteColor(node.value(.shadowColor).colorValue)
        let offset = node.value(.shadowOffset).pointValue
        layer.shadowColor = ColorValue(red: color.red, green: color.green, blue: color.blue).cgColor
        layer.shadowOpacity = Float(min(max(finite(color.alpha, or: 1), 0), 1))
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
