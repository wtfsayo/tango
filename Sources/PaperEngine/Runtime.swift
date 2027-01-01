import Foundation
import PaperModel

/// Something a person did, in screen coordinates.
public enum InputEvent: Sendable, Equatable {
    /// A finger came down. `id` tells fingers apart for as long as they are down; a
    /// player passes on the touches its screen reports.
    case touchBegan(id: Int, Point2)
    /// It moved. (Named apart from the one-finger `touchMoved` below.)
    case touchChanged(id: Int, Point2)
    case touchEnded(id: Int, Point2)
    /// A finger was taken away without lifting: the player lost the screen.
    case touchCancelled(id: Int)
    /// One finger, for a host that only has one: the same as the events above with id 0.
    case touchDown(Point2)
    case touchMoved(Point2)
    case touchUp(Point2)
    case keyDown(String)
    case keyUp(String)
    /// Characters typed into the text field that has focus.
    case text(String)
    case deleteBackward
    /// Return in a text field.
    case submit
    /// A pinch the host has already recognized, as a trackpad's, began over a point. It
    /// drives the Pinch and Rotation patches of the view there without any fingers.
    case pinchBegan(Point2)
    /// How far it has spread (1 = as it started) and turned, in degrees.
    case pinchChanged(scale: Double, rotation: Double)
    case pinchEnded
    /// Where a pointer is without touching, or nil once it has left.
    case hover(Point2?)
    /// The mouse buttons held over the screen now, all of them, and where the pointer is:
    /// sent when a button goes down or up, and as the pointer moves with right or middle
    /// held. Only a desktop pointer sends it (the Viewer's left button is also finger 0);
    /// a finger never does. Only the Mouse patch reads it.
    case mouseButtons(MouseButtons, Point2)
    /// A scroll wheel or trackpad scrolled by this much, unscaled (AppKit's scrolling
    /// delta). Only the Mouse patch reads it, for the frame it arrives in.
    case scrollWheel(dx: Double, dy: Double)
}

/// Mouse buttons held down, numbered as AppKit numbers them: 0 is left, 1 right, and any
/// other counts as middle, as Origami counts it.
public struct MouseButtons: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let left = MouseButtons(rawValue: 1)
    public static let right = MouseButtons(rawValue: 2)
    public static let middle = MouseButtons(rawValue: 4)

    /// The buttons a mask of AppKit button numbers holds (`NSEvent.pressedMouseButtons`).
    public static func pressed(_ mask: Int) -> MouseButtons {
        var buttons: MouseButtons = []
        if mask & 1 != 0 { buttons.insert(.left) }
        if mask & 2 != 0 { buttons.insert(.right) }
        if mask & ~3 != 0 { buttons.insert(.middle) }
        return buttons
    }

    /// The one button Origami's Mouse patch reports: left over right, right over middle.
    public var first: MouseButtons {
        contains(.left) ? .left : contains(.right) ? .right : contains(.middle) ? .middle : []
    }
}

/// A request a Network Request patch wants made. The runtime does no networking itself:
/// its host performs the request and reports back with `Runtime.complete`.
public struct NetworkRequest: Sendable, Hashable {
    public let id: UUID
    public let url: String
    public let method: String
    public let body: String
    /// Headers a script asked for. The Network Request patch sends none of its own.
    public var headers: [String: String] = [:]
    /// The id of the extension whose script asked, or nil for the Network Request patch.
    /// The host decides by it what the request may reach and carry.
    public var origin: String?
    /// Seconds to wait for an answer; 0 leaves it to the host.
    public var timeout: Double = 0
    /// A service a built-in patch asks for by name (`unsplash`): the host adds what that
    /// service needs, such as the person's key, and sends it only to that service's hosts.
    /// Nil for the Network Request patch and for scripts.
    public var service: String?

    public init(
        id: UUID = UUID(), url: String, method: String = "GET", body: String = "",
        headers: [String: String] = [:], origin: String? = nil, timeout: Double = 0
    ) {
        self.id = id
        self.url = url
        self.method = method
        self.body = body
        self.headers = headers
        self.origin = origin
        self.timeout = timeout
    }
}

extension NetworkRequest {
    /// The methods the Network Request patch offers.
    public static let patchMethods = ["GET", "POST", "PUT", "PATCH", "DELETE"]

    /// The name under which the host keeps a picture that came back for request `id`:
    /// what the patch's Image output gives, for an Image view to show.
    public static func pictureName(for id: UUID) -> String { "fetched:" + id.uuidString }

    /// What a Network Request patch's inputs ask for. `headers` and `query` are either a JSON
    /// object or one field per line (`Name: value`, `name=value`; a query may also be joined
    /// with `&`). Query fields are added to the address, encoded.
    public static func forPatch(
        url: String, method: String, body: String, headers: String, query: String
    ) -> NetworkRequest {
        let verb = method.trimmingCharacters(in: .whitespaces).uppercased()
        let chosen = patchMethods.contains(verb) ? verb : "GET"
        var address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let parameters = fields(query, separator: "=", splitsOnAmpersand: true)
        if !parameters.isEmpty, var parts = URLComponents(string: address) {
            // Appended as text, so what the address already had is sent exactly as written,
            // and encoded strictly, so a `+` or `&` in a value stays one.
            let added = parameters.map { encode($0.name) + "=" + encode($0.value) }.joined(separator: "&")
            let existing = parts.percentEncodedQuery ?? ""
            parts.percentEncodedQuery = existing.isEmpty ? added : existing + "&" + added
            address = parts.string ?? address
        }
        var named: [String: String] = [:]
        for field in fields(headers, separator: ":", splitsOnAmpersand: false) { named[field.name] = field.value }
        return NetworkRequest(url: address, method: chosen, body: chosen == "GET" ? "" : body, headers: named)
    }

    static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    static func fields(_ text: String, separator: Character, splitsOnAmpersand: Bool) -> [(name: String, value: String)] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        if trimmed.hasPrefix("{"), case let .object(entries)? = Value.parseJSON(Data(trimmed.utf8)) {
            return entries.keys.sorted().map { key in
                let value = entries[key]!
                if case let .text(text) = value { return (key, text) }
                return (key, value.coerced(to: .text)?.textValue ?? value.summary)
            }
        }
        var pieces = trimmed.split(whereSeparator: \.isNewline).map(String.init)
        if splitsOnAmpersand { pieces = pieces.flatMap { $0.split(separator: "&").map(String.init) } }
        return pieces.compactMap { piece in
            guard let cut = piece.firstIndex(of: separator) else {
                let name = piece.trimmingCharacters(in: .whitespaces)
                return name.isEmpty || separator == ":" ? nil : (name, "")
            }
            let name = piece[..<cut].trimmingCharacters(in: .whitespaces)
            let value = piece[piece.index(after: cut)...].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : (name, value)
        }
    }
}

public struct NetworkResponse: Sendable, Hashable {
    public var status: Int
    public var body: Data
    /// Set when the request did not get an answer at all.
    public var error: String?
    /// The answer's headers, by lowercased name. Only scripts read them.
    public var headers: [String: String]

    public init(status: Int = 200, body: Data = Data(), error: String? = nil, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.error = error
        self.headers = headers
    }
}

/// Runs a document: evaluates its graph frame by frame and resolves layer properties.
///
/// The runtime has no clock of its own. The host calls `tick(dt:)` once per frame, which
/// makes behavior reproducible in tests. It is not thread safe; use it from one isolation.
public final class Runtime {
    public private(set) var document: Document
    public private(set) var registry: PatchRegistry

    /// The layer tree with all graph-driven values applied, as of the last tick.
    public private(set) var resolved: ResolvedLayer
    /// The document with its component instances expanded: what actually runs.
    private var expanded: ExpandedDocument
    /// Translates the ids the editor asks about into the ids that are running. Set while
    /// the editor shows the inside of a component, which runs as one instance of it.
    public var inspectionMap: ((UUID) -> UUID)?
    // MARK: Device

    /// The services this prototype needs from its player, as of the last compile.
    public private(set) var capabilities: Set<DeviceCapability> = []
    /// Enabled hardware subscriptions from the most recent frame.
    public private(set) var hardwareRequests: [NodeID: HardwareRequest] = [:]
    private var device: [String: Value] = [:]
    private var pendingDeviceEvents: Set<String> = []
    private var deviceEvents: Set<String> = []
    private var effects: [DeviceEffect] = []

    /// The visible player presents the system picker and answers with the selected picture's name.
    public var pickPhoto: ((UUID) -> Void)?
    /// Mac Viewer presentation for the iOS shelf. Players without it use their native picker.
    public var previewPhotoSheet: ((UUID, Bool) -> Void)?
    public func isPickingPhoto(_ request: UUID) -> Bool { photoRequests.values.contains(request) }

    private var photoRequests: [NodeID: UUID] = [:]
    public struct PhotoOptions {
        public var multiple = false
        public var previewImages: [String] = []
    }
    private var photoOptions: [UUID: PhotoOptions] = [:]
    public func optionsForPhotoRequest(_ request: UUID) -> PhotoOptions { photoOptions[request] ?? PhotoOptions() }
    /// The link carries the lifetime of a visible iOS sheet, including interactive dismissal.
    public var onPhotoSheet: ((PhotoSheetEvent) -> Void)?
    /// A confirmed local selection. Names only have meaning on the host that produced them.
    public var onPhotoSelection: ((UUID, [String]) -> Void)?
    private var lastPhotoSheet: (request: UUID, node: NodeID)?
    public func acceptsPhotoSelection(_ request: UUID) -> Bool { lastPhotoSheet?.request == request }

    public func forgetPhotoSelection() { lastPhotoSheet = nil }

    /// A remote result may arrive after the mirrored dismissal finished its local request.
    public func receivePhotoSelection(_ request: UUID, names: [String]) {
        guard let sheet = lastPhotoSheet, sheet.request == request, !names.isEmpty else { return }
        lastPhotoSheet = nil
        publishPickedPhotos(names, node: sheet.node)
    }

    public var dismissPhotoSheet: ((UUID) -> Void)?
    public private(set) var applyingPhotoSheet = false
    public private(set) var visiblePhotoSheet: UUID?
    public private(set) var mirroredPhotoSheet: UUID?

    public func photoSheetDidPresent(_ request: UUID, dark: Bool) {
        guard let node = photoRequests.first(where: { $0.value == request })?.key else { return }
        lastPhotoSheet = (request, node)
        visiblePhotoSheet = request
        if applyingPhotoSheet { mirroredPhotoSheet = request }
        else { onPhotoSheet?(.present(request: request, node: node, multiple: optionsForPhotoRequest(request).multiple, dark: dark)) }
    }

    public func photoSheetDidDismiss(_ request: UUID) {
        guard visiblePhotoSheet == request else { return }
        visiblePhotoSheet = nil
        mirroredPhotoSheet = nil
        if !applyingPhotoSheet { onPhotoSheet?(.dismiss(request: request)) }
    }

    public func receivePhotoSheet(_ event: PhotoSheetEvent) {
        applyingPhotoSheet = true
        defer { applyingPhotoSheet = false }
        switch event {
        case let .present(request, node, multiple, dark):
            guard let index = indexByID[node], case .photoLibrary = nodes[index].role,
                  let previewPhotoSheet else { return }
            let inputs = gatherInputs(for: nodes[index])
            guard inputs[1].first?.textValue == "iOS Sheet" else { return }
            // The coordinator accepted this presentation. If both devices opened at once,
            // our local sheet will be dismissed; still route the winner's result to its patch.
            guard visiblePhotoSheet == nil, photoRequests.isEmpty else {
                lastPhotoSheet = (request, node)
                return
            }
            let preview = inputs[4].first?.arrayValue.compactMap { value -> String? in
                if case let .text(name) = value { return name }
                return nil
            } ?? []
            photoRequests[node] = request
            photoOptions[request] = PhotoOptions(multiple: multiple, previewImages: preview)
            previewPhotoSheet(request, dark)
        case let .dismiss(request):
            guard visiblePhotoSheet == request else { return }
            photoSheetDidDismiss(request)
            dismissPhotoSheet?(request)
        }
    }

    private var pickedPhotos: [NodeID: [String]] = [:]

    public func finishPickingPhoto(_ request: UUID, name: String?) {
        finishPickingPhotos(request, names: name.map { [$0] } ?? [])
    }

    public func finishPickingPhotos(_ request: UUID, names: [String]) {
        guard let node = photoRequests.first(where: { $0.value == request })?.key else { return }
        photoRequests[node] = nil
        photoOptions[request] = nil
        guard !names.isEmpty else { return }
        if lastPhotoSheet?.request == request {
            lastPhotoSheet = nil
            onPhotoSelection?(request, names)
        }
        publishPickedPhotos(names, node: node)
    }

    private func publishPickedPhotos(_ names: [String], node: NodeID) {
        pickedPhotos[node] = names
        needsFrame = true
        onWake?()
    }

    /// Supplies a value from the player's hardware, such as "microphone.level".
    public func setDevice(_ key: String, _ value: Value) {
        if key.hasPrefix("hardware.") {
            let parts = key.split(separator: ".", maxSplits: 2)
            guard parts.count == 3, let id = UUID(uuidString: String(parts[1])), indexByID[id] != nil else { return }
        }
        guard device[key] != value else { return }
        device[key] = value
        needsFrame = true
    }

    /// Reports something that happened on the hardware, such as "camera.captured".
    public func deviceEvent(_ key: String) {
        pendingDeviceEvents.insert(key)
        needsFrame = true
    }

    /// What patches asked the player to do since the last call. The player performs them.
    public func takeEffects() -> [DeviceEffect] {
        defer { effects = [] }
        return effects
    }

    /// Performs network requests for the prototype. Without one, requests fail.
    public var requestHandler: ((NetworkRequest) -> Void)?
    private var responses: [UUID: NetworkResponse] = [:]
    /// Requests still waited for. An answer to any other request is ignored.
    private var openRequests: Set<UUID> = []
    /// Requests made by extension scripts and still waited for: whose they are.
    private var scriptRequests: [UUID: (node: NodeID, row: Int, token: Int)] = [:]
    /// Answers that arrived for them, by patch, handed over at the patch's next turn.
    private var scriptReplies: [NodeID: [(row: Int, reply: ScriptReply)]] = [:]

    /// Makes the calls AI patches ask for. Without one, they fail.
    public var aiHandler: ((AIRequest) -> Void)?
    /// What the host reported, by request, handed to the patch at its next turn.
    var aiUpdates: [UUID: [AIUpdate]] = [:]
    /// AI requests a patch still waits on. Reports about any other are ignored.
    var openAIRequests: [UUID: AIRequest.Task] = [:]
    var webSockets = WebSocketBook()

    /// Reports progress or the outcome of a request passed to `aiHandler`. The host
    /// should then tick the runtime again.
    public func update(ai id: UUID, _ update: AIUpdate) {
        guard openAIRequests[id] != nil else { return }
        // A partial holds the whole answer. Meters keep the newest level and the
        // strongest peak between frames, without growing a queue behind a slow Viewer.
        switch (aiUpdates[id]?.last, update) {
        case (.partial?, .partial):
            aiUpdates[id]![aiUpdates[id]!.count - 1] = update
        case let (.audio(old)?, .audio(new)):
            let latest = AudioReading(level: new.level, peak: max(old.peak, new.peak), low: new.low,
                                      mid: new.mid, high: new.high, frequency: new.frequency, waveform: new.waveform)
            aiUpdates[id]![aiUpdates[id]!.count - 1] = .audio(latest)
        default:
            aiUpdates[id, default: []].append(update)
        }
        switch update {
        case .failed: openAIRequests[id] = nil
        case .finished: break
        case .playing(false): openAIRequests[id] = nil
        default: break
        }
        needsFrame = true
    }

    /// Reports the outcome of a request passed to `requestHandler`. The host should then
    /// tick the runtime again.
    public func complete(_ id: UUID, with response: NetworkResponse) {
        guard openRequests.contains(id) else { return }
        responses[id] = response
        needsFrame = true
    }
    // MARK: Video

    /// Where each video is. The runtime keeps the playhead, so a video is in the same place
    /// at the same moment of the prototype's time however it is drawn.
    private struct VideoState {
        var time: Double
        /// The `time` input as last seen: a change to it is a jump.
        var asked: Double
        var wasPlaying = false
        /// Held at an end it reached while not looping.
        var stopped = false
        /// The frame in which it last reached an end.
        var endedFrame = -1
    }

    /// Leaves every screen where it is stored, all of them there at once: for the Canvas,
    /// which lays them out side by side.
    public var showsEveryScreen = false
    /// The screen a fresh start (`restart()`, a new runtime) shows: the first when nil.
    /// The host's to set, as the Viewer's "Preview from Here" does; not saved.
    public var startPage: LayerID? {
        didSet { if oldValue != startPage { needsFrame = true } }
    }
    /// A finger that came down at the left edge of a pushed screen, dragging it back.
    private var edgeSwipe: (id: Int, startX: Double, lastX: Double, lastTime: Double, velocity: Double)?
    /// Which screen is showing, when the document has screens.
    public private(set) var navigation = Navigation()
    /// The Navigate patches attached to each screen, so a transition started by one
    /// patch is reflected in the screens' outputs on the same frame.
    private var navigateNodes: [LayerID: [Int]] = [:]

    private var videos: [ResolvedLayer.Hit: VideoState] = [:]
    /// An Origami Video Clock always owns the playhead; Video Scrub owns it only during a seek.
    private enum VideoDriver {
        case clock(node: Int, ended: Int)
        case scrub(node: Int, scrubbing: Int)
    }
    private var videoDrivers: [LayerID: VideoDriver] = [:]
    /// How long each video is, by its `video` value, as its player found out.
    private var videoDurations: [String: Double] = [:]
    /// How big each video is, in pixels, by its `video` value, as its player found out.
    private var videoSizes: [String: Size2] = [:]
    /// Whether any view is a video.
    private var hasVideos = false

    /// Tells the runtime how long the video a `video` value names is, once its player has
    /// loaded it. Until then a video plays on with no end.
    public func setVideoDuration(_ seconds: Double, for source: String) {
        guard seconds.isFinite, seconds > 0 else { return }
        // The player and the file can disagree by a frame; a prototype that scales a time
        // by the length would jump at each switch between them.
        if let known = videoDurations[source], abs(known - seconds) < 0.05 { return }
        videoDurations[source] = seconds
        unplayableVideos.remove(source)
        needsFrame = true
    }

    /// How long a video is, if its player has said.
    public func videoDuration(of source: String) -> Double? { videoDurations[source] }

    /// Tells the runtime how big the video a `video` value names is, once its player has
    /// loaded it. Until then a video is 0 by 0.
    public func setVideoSize(_ size: Size2, for source: String) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        if videoSizes[source] == size { return }
        videoSizes[source] = size
        needsFrame = true
    }

    /// How big a video is, if its player has said.
    public func videoSize(of source: String) -> Size2? { videoSizes[source] }

    /// Videos the host could not load (a missing asset, an address that is not a video).
    /// They stand still, so a typo does not keep the prototype asking for frames. Restart
    /// tries them again.
    private var unplayableVideos: Set<String> = []

    /// Says that the video `source` names cannot be played.
    public func setVideoUnplayable(_ source: String) {
        guard videoDurations[source] == nil, unplayableVideos.insert(source).inserted else { return }
        needsFrame = true
    }

    /// Seconds of prototype time elapsed.
    public private(set) var time: Double = 0
    public private(set) var frameCount = 0

    // MARK: Compiled graph

    /// Whether any view is drawn through a shader.
    private var hasShaders = false
    /// Whether any view is drawn by an extension.
    private var hasCustomViews = false
    /// Whether any view shows a scene.
    private var hasScenes = false
    /// Whether the graph reads the screen-wide two-finger input.
    private var usesTwoFinger = false
    public var sceneHeightField: ((String) -> SceneHeightField?)?
    /// The size and scale of a picture that lives with the host (a photo the Camera took, a
    /// picture a Network Request fetched or an AI patch made), by the name an Image value
    /// gives it; nil when the host does not have it. Imported Origami Image Info patches ask.
    public var pictureMetadata: ((String) -> PictureMetadata?)?
    /// Fitted model triangles arrive after the tick that requested the render.
    public var sceneModels: [String: SceneSpace.Model] = [:] {
        didSet {
            // Recheck a stationary pointer once when the host replaces geometry.
            guard sceneHovered != nil, !needsFrame else { return }
            if oldValue.count != sceneModels.count || sceneModels.contains(where: { oldValue[$0.key] !== $0.value }) {
                setNeedsFrame()
            }
        }
    }
    /// Runs the scripts of views that extensions draw.
    private let painter: ViewPainter

    private enum Role {
        case patch(PatchDefinition)
        /// A view's patch: each cabled input drives that property of the layer. `instance`
        /// marks the patch of a component instance, which wins over the patch the
        /// component's own root has inside when both drive the same input.
        /// `scrolls` marks a scroll view, whose patch also runs the scrolling.
        case view(LayerID, instance: Bool, scrolls: Bool)
        case interaction(LayerID, observesDescendants: Bool, origami: Bool)
        case scenePick(LayerID)
        case sceneRead(LayerID)
        case drag3D(LayerID)
        case scroll(LayerID)
        case textInput(LayerID)
        case swipe(LayerID)
        case pinch(LayerID)
        case tap(LayerID)
        case longPress(LayerID)
        case pan(LayerID)
        case rotation(LayerID)
        case hover(LayerID)
        case origamiHover(LayerID)
        /// Reads the laid-out size of a layer from the previous frame, as view patches read
        /// their frame outputs (`laidOut`).
        case layerSize(LayerID)
        /// Reports an imported Origami layer's state from the last layout, or defaults on
        /// the first frame, as Origami's Layer Info patch does.
        case origamiLayerInfo(LayerID)
        /// Reads where a video's playhead was at the end of the previous frame.
        case videoTime(LayerID)
        /// Shows a screen (`navigation`); nil when what it is attached to is not one.
        case navigate(LayerID?)
        case navigateBack
        /// Outputs come from the player's hardware; the definition may also ask for effects.
        case device(PatchDefinition, keys: [String])
        case photoLibrary
        case network
        case webSocket
        /// An AI patch: the host makes the call (`aiHandler`) and reports back.
        case ai(AIRequest.Task)
        /// Reads the input of the Broadcast patch with the same name (nil when there is none).
        case receive(broadcaster: Int?)
        case keyboard
        case origamiMouse
        case origamiSingleTouch
        case origamiTwoFinger
        case unknown
    }

    private enum Source {
        case literal(Value)
        case cable(node: Int, output: Int)
    }

    /// A patch as it runs. A class, and never changed once made: every frame reads each of
    /// them, and a struct this size was copied field by field each time it was.
    private final class CompiledNode {
        let id: NodeID
        let kind: String
        let valueType: PortType
        let role: Role
        let ports: NodePorts
        let sources: [Source]
        /// For each input with no cable, its value as the one-row loop every frame gives
        /// the patch; made once, so gathering inputs makes no array for it.
        let literals: [[Value]?]
        let pulseOutputs: [Int]
        let script: String?
        /// Set on a component's published input fed by a cable: a loop arriving there
        /// repeats this instance layer.
        let repeatsLayer: LayerID?
        /// On a view's patch whose frame outputs are cabled or shown: the index of the
        /// first of them (x, y, width, height follow in order). nil leaves them alone, so
        /// a view nobody reads costs nothing.
        let frameSlot: Int?

        init(
            id: NodeID, kind: String, valueType: PortType, role: Role, ports: NodePorts, sources: [Source],
            pulseOutputs: [Int], script: String?, repeatsLayer: LayerID?, frameSlot: Int?
        ) {
            self.id = id
            self.kind = kind
            self.valueType = valueType
            self.role = role
            self.ports = ports
            self.sources = sources
            literals = sources.map { if case let .literal(value) = $0 { [value] } else { nil } }
            self.pulseOutputs = pulseOutputs
            self.script = script
            self.repeatsLayer = repeatsLayer
            self.frameSlot = frameSlot
        }
    }

    /// Where layout put a view: its position in its parent and its size.
    private struct LaidOutFrame: Equatable {
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        /// Layer Info's position: the top-left a layout parent placed it at, or the
        /// position input for a view the parent does not arrange.
        var layerX = 0.0, layerY = 0.0
        /// Layer Info's anchor: zero in a layout parent, the view's anchor otherwise.
        var anchorX = 0.0, anchorY = 0.0
        /// Layer Info's scale: the one the view was drawn at, on every axis.
        var scale = 1.0
        /// Whether the layer was in the last layout.
        var enabled = false
    }

    /// The layers whose frame is read by a View Size patch or a view's frame outputs.
    private var framedLayers: Set<LayerID> = []
    /// View outputs available before any patch runs, unlike a scroll view's live offset.
    private var frameSources: [(index: Int, slot: Int, layer: LayerID)] = []
    /// Their frames in the last layout, one per repetition. Patches read them on the next
    /// frame, since layout runs after every patch: a view's outputs can feed its own inputs
    /// without a cycle inside one frame.
    private var laidOut: [LayerID: [LaidOutFrame]] = [:]

    /// Nodes in evaluation order.
    private var nodes: [CompiledNode] = []
    /// The layers that run, by id, for the stored half of a position or size driven in part.
    private var layersByID: [LayerID: Layer] = [:]
    private var indexByID: [NodeID: Int] = [:]

    // Per-node storage, parallel to `nodes`. A patch fed by a loop runs once per loop index,
    // so outputs and state are kept as one row per index (`outputs[node][row][port]`). Most
    // patches have exactly one row.
    private var outputs: [[[Value]]] = []
    private var states: [[(any Sendable)?]] = []
    /// What arrived on each input last tick: `lastInputs[node][port]` is that port's whole loop.
    private var lastInputs: [[[Value]]?] = []
    private var wantsFrame: [Bool] = []
    /// How many times each layer appeared in the last resolved tree. An Interaction on a
    /// repeated layer outputs a loop with one value per repetition.
    private var instanceCounts: [LayerID: Int] = [:]
    private var instanceReaders: Set<LayerID> = []

    // MARK: Input state

    private struct ScrollState {
        var offset = 0.0
        /// Where the finger has pulled the content, before rubber-banding.
        var raw = 0.0
        var velocity = 0.0
        var grab: Double?
        /// Where paging decided the content should come to rest.
        var pageTarget: Double?
        var jumpTarget: Double?
        var holdOutside = false
        var pageLength = 0.0
        /// The range the offset rests in, as of the last frame.
        var low = 0.0, high = 0.0
        /// An imported Origami Scroll runs Origami's own physics instead of the above.
        var origami: OrigamiScroll?
        /// Both axes of an imported Origami Scroll, with the anchor taken out, for the
        /// arena's questions about where it can still move.
        var offsetX = 0.0, offsetY = 0.0
        var velocityX = 0.0, velocityY = 0.0
        var lowX = 0.0, highX = 0.0, lowY = 0.0, highY = 0.0
    }

    /// An opt-in observer of the exact input and frame sequence supplied by the host.
    public var interactionRecording: ((InputEvent?, Double?) -> Void)?
    private var pendingEvents: [InputEvent] = []
    /// Tells gestures apart from the touches the host sends (`Gestures.swift`). Each patch
    /// that listens for one is a recognizer there, named by its place in `nodes`.
    private var arena = GestureArena()
    /// Two fingers anywhere on the screen, or a trackpad pinch, for the Origami two-finger input.
    private struct OrigamiTwoFingerState {
        var physicalActive = false
        var firstID: Int?
        var secondID: Int?
        var startSpread = 1.0
        var startAngle = 0.0
        var startCenter = Point2.zero
        var scale = 1.0
        var rotation = 0.0
        var x = 0.0
        var y = 0.0
        var indirectActive = false
        var indirectScale = 1.0
        var indirectRotation = 0.0

        var active: Bool { physicalActive || indirectActive }
        var currentScale: Double { physicalActive ? scale : indirectActive ? indirectScale : scale }
        var currentRotation: Double { physicalActive ? rotation : indirectActive ? indirectRotation : rotation }
        var currentX: Double { physicalActive ? x : 0 }
        var currentY: Double { physicalActive ? y : 0 }
    }
    private var twoFinger = OrigamiTwoFingerState()
    /// Receives actual gesture ownership changes. Owner and destination are patch IDs.
    public var gestureTrace: (@Sendable (GestureArena.TraceEvent) -> Void)? {
        get { arena.trace }
        set { arena.trace = newValue }
    }
    /// The patch that stands for each scroll view in the arena: the first that scrolls it.
    private var scrollOwners: [LayerID: Int] = [:]
    /// The scroll views of `resolved`, each copy of a repeated one at its instance (nil
    /// for a copy left out), found in one walk when first asked for: let go when
    /// `resolved` is laid out again or the scroll views change.
    private var shownScrollViews: [LayerID: [ResolvedLayer?]]?

    /// A copy of a scroll view as it was last laid out.
    private func shownScrollView(_ layer: LayerID, instance: Int = 0) -> ResolvedLayer? {
        if shownScrollViews == nil {
            var found: [LayerID: [ResolvedLayer?]] = [:]
            // The walk stops once every copy the last layout counted is found: one walk
            // to the first of each when nothing repeats.
            var missing = scrollOwners.keys.reduce(0) { $0 + max(instanceCounts[$1] ?? 0, 1) }
            func walk(_ node: ResolvedLayer) {
                if scrollOwners[node.id] != nil, node.instance < 10_000 {
                    let known = found[node.id]?.count ?? 0
                    if known <= node.instance {
                        found[node.id, default: []].append(contentsOf: repeatElement(nil, count: node.instance + 1 - known))
                    }
                    if found[node.id]?[node.instance] == nil {
                        found[node.id]?[node.instance] = node
                        missing -= 1
                    }
                }
                for child in node.children where missing > 0 { walk(child) }
            }
            if !scrollOwners.isEmpty { walk(resolved) }
            shownScrollViews = found
        }
        guard let copies = shownScrollViews?[layer], copies.indices.contains(instance) else { return nil }
        return copies[instance]
    }

    /// Two taps on a layer within this many seconds are a double tap.
    public static let doubleTapInterval = GestureMetrics.doubleTapInterval
    /// Holding still this long is a long press.
    public static let longPressDelay = GestureMetrics.longPressDelay
    private var keysDown: Set<String> = []
    private var keysPressed: Set<String> = []
    private var needsFrame = true

    // Text fields. A field keeps what was typed in it until the prototype restarts.
    private var focus: ResolvedLayer.Hit?
    private struct KeyboardStatus: Equatable {
        let field: ResolvedLayer.Hit
        let type: Value
        let appearance: Value
    }
    private var keyboardStatus: KeyboardStatus?
    private var fieldText: [ResolvedLayer.Hit: String] = [:]
    private var fieldChanged: Set<ResolvedLayer.Hit> = []
    private var fieldSubmitted: Set<ResolvedLayer.Hit> = []
    /// Fields a Clear emptied this frame: their Text still gave the old words, and the next
    /// frame gives the empty Text with a Changed pulse.
    private var fieldsCleared: Set<ResolvedLayer.Hit> = []
    /// Those of the frame before, handed over at the start of each tick, so a field that
    /// is gone by then is forgotten rather than waited for.
    private var fieldsClearedBefore: Set<ResolvedLayer.Hit> = []
    /// The text field (or nothing) under the finger that just came down. A tap there moves focus.
    private var focusCandidate: (id: Int, hit: ResolvedLayer.Hit?, start: Point2)?

    /// Whether any patch listens for a pointer that is not touching.
    public var usesHover: Bool { !hoverLayers.isEmpty || !sceneHoverLayers.isEmpty || !origamiHoverReaders.isEmpty || usesMouse }

    public private(set) var usesMouse = false

    /// Whether a text field has focus, so typing belongs to it.
    public var isEditingText: Bool { focus != nil }

    private var hoverPoint: Point2?
    /// The mouse buttons held (`InputEvent.mouseButtons`), and where the pointer is while
    /// one is: nil with none held.
    private var mouseButtons: MouseButtons = []
    private var mousePoint: Point2?
    /// The last scroll of this frame; zero in a frame without one.
    private var scrollDelta = Point2.zero
    /// Where the screen's center is, the origin of Origami pointer positions.
    private var origamiPointerOrigin: Point2 {
        Point2(x: resolved.size.width / 2, y: resolved.size.height / 2)
    }
    private var hovered: ResolvedLayer.Hit?
    // Origami observes each hit independently, without competing with native Hover.
    private var origamiHoverReaders: [(index: Int, layer: LayerID)] = []
    private var origamiHoverHits: Set<ResolvedLayer.Hit> = []

    private func origamiHoverPosition(_ layer: LayerID, copies: Int, row: Int, enabled: [Value]) -> Point2? {
        guard let hoverPoint, !enabled.isEmpty, enabled[row % enabled.count].boolValue,
              origamiHoverHits.contains(.init(layer: layer, instance: row % copies)) else { return nil }
        return hoverPoint - origamiPointerOrigin
    }
    private var sceneHovered: ResolvedLayer.Hit?
    private var sceneHoverLayers: Set<LayerID> = []
    private struct PickSample {
        var point: Point2
        var result: (SceneUse, SceneSpace.Hit)?
    }
    private var picks: [ResolvedLayer.Hit: PickSample] = [:]
    /// Projecting several labels on one scene should build its world matrices once.
    private var sceneFrames: [ResolvedLayer.Hit: SpatialPatches.Frame] = [:]
    /// The layers with a Hover patch, as of the last compile.
    private var hoverLayers: Set<LayerID> = []

    /// A swipe is a touch that moved at least this far and was still moving this fast when lifted.
    public static let swipeDistance = GestureMetrics.swipeDistance
    public static let swipeSpeed = GestureMetrics.swipeSpeed

    /// How far a touch may move and still count as a tap.
    public static let tapSlop = GestureMetrics.tapSlop
    /// Points a second a scroll view must still be moving for a finger to catch it rather
    /// than tap what is in it.
    static let caughtScrollSpeed: Double = 30

    /// `painter` draws the views of extensions; one that outlives the runtime keeps their
    /// scripts loaded, as the Canvas does while it is redrawn again and again.
    public init(document: Document, registry: PatchRegistry = .standard, painter: ViewPainter = ViewPainter()) {
        self.document = document
        self.registry = registry
        self.painter = painter
        expanded = ComponentExpansion.expand(document)
        resolved = ResolvedLayer(expanded.screen)
        compile(keepingState: false)
    }

    // MARK: Editing while running

    /// Replaces the document. Patches that still exist keep their state and outputs, so a
    /// Switch stays on and a spring keeps moving while the graph is rewired.
    public func update(document: Document) {
        guard document != self.document else { return }
        // Changing the pose, camera or materials leaves the compiled graph intact.
        // Reuse only when the scene mirrors (IDs, shapes and names) still match.
        if !compilesWhole, hasScenes, updateSceneValues(document) {
            self.document = document
            needsFrame = true
            return
        }
        // A slider in the Tools panel changes one stored value many times a second. When
        // that is all that changed, only the patches it is on are made again.
        if !compilesWhole, let changed = Self.literalChanges(from: self.document, to: document), updateLiterals(changed) {
            self.document = document
            needsFrame = true
            return
        }
        self.document = document
        expanded = ComponentExpansion.expand(document)
        compile(keepingState: true)
        needsFrame = true
    }

    private func updateSceneValues(_ next: Document) -> Bool {
        guard next.graph == document.graph else { return false }
        var comparison = document
        var changes: [LayerID: SceneUse] = [:]
        for layer in next.screen.flattened {
            guard let scene = layer.scene, let previous = document.screen.find(layer.id)?.scene,
                  scene != previous, scene.entries == previous.entries,
                  layersByID[layer.id]?.scene == previous else { continue }
            changes[layer.id] = scene
            comparison.screen.update(layer.id) { $0.scene = scene }
        }
        // A component edit, layout change or any other structural difference falls
        // through to ordinary expansion and compilation. No partial updates.
        guard !changes.isEmpty, comparison == next else { return false }
        for (id, scene) in changes { expanded.screen.update(id) { $0.scene = scene } }
        layersByID = Dictionary(expanded.screen.flattened.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return true
    }

    /// Buttons of the Tools panel pressed since the last frame (`press(control:)`).
    private var pressedControls: Set<NodeID> = []
    /// Told when something from outside the document wants a frame while the host may be
    /// idle (a press of a Tools button), so its frame clock starts again.
    public var onWake: (() -> Void)?

    /// Fires a Button control's Pressed pulse on the next frame, as the person pressed it in
    /// the Tools panel. Not an edit of the document: a press is not undone.
    public func press(control id: NodeID) {
        // Inside a component the id is the patch as written; it runs under its instance's.
        let id = inspectionMap?(id) ?? id
        guard indexByID[id] != nil else { return }
        pressedControls.insert(id)
        needsFrame = true
        onWake?()
    }

    /// For tests: every update compiles the whole document, as the quick way is checked against.
    var compilesWhole = false

    /// Patches whose stored values say something about the shape of what runs, rather than
    /// a value passed along: a change to one of them is compiled whole.
    private static let shapedByValues: Set<String> = [
        PatchKind.view, PatchKind.componentInput, PatchKind.componentOutput, PatchKind.component,
        PatchKind.layerProperty, "broadcast", "receive",
    ]

    /// The patches of the screen's graph whose stored values are all that differs between
    /// the two documents; nil when anything else differs too.
    private static func literalChanges(from old: Document, to new: Document) -> [PatchNode]? {
        guard old.graph.nodes.count == new.graph.nodes.count, old.graph.connections == new.graph.connections else { return nil }
        var changed: [PatchNode] = []
        for (a, b) in zip(old.graph.nodes, new.graph.nodes) where a != b {
            guard a.id == b.id, a.kind == b.kind, !shapedByValues.contains(a.kind),
                  a.kind != PatchKind.picker || a.inputs["options"] == b.inputs["options"] else { return nil }
            var plain = a
            plain.inputs = b.inputs
            guard plain == b else { return nil }
            changed.append(b)
        }
        guard !changed.isEmpty else { return nil }
        var rest = old
        rest.graph = new.graph
        return rest == new ? changed : nil
    }

    /// Gives each of these patches its new stored values, in the expanded graph and as it
    /// runs, and has it evaluated again. False, changing nothing, when one of them does not
    /// run as it is written (it was expanded into something else).
    private func updateLiterals(_ changed: [PatchNode]) -> Bool {
        var places: [(expanded: Int, compiled: Int)] = []
        for node in changed {
            guard let e = expanded.graph.nodes.firstIndex(where: { $0.id == node.id }),
                  let c = indexByID[node.id], nodes[c].kind == node.kind, nodes[c].ports.inputs.count == nodes[c].sources.count
            else { return false }
            var written = expanded.graph.nodes[e]
            written.inputs = node.inputs
            guard written == node else { return false }
            places.append((e, c))
        }
        for (node, place) in zip(changed, places) {
            expanded.graph.nodes[place.expanded] = node
            let old = nodes[place.compiled]
            let sources: [Source] = zip(old.ports.inputs, old.sources).map { port, source in
                if case .literal = source { return .literal(registry.literal(for: port, of: node)) }
                return source
            }
            nodes[place.compiled] = CompiledNode(
                id: old.id, kind: old.kind, valueType: old.valueType, role: old.role, ports: old.ports, sources: sources,
                pulseOutputs: old.pulseOutputs, script: old.script, repeatsLayer: old.repeatsLayer, frameSlot: old.frameSlot
            )
            // Evaluated once more, as every patch is after an edit.
            lastInputs[place.compiled] = nil
        }
        return true
    }

    /// Replaces the patch definitions, as when an extension is installed, updated or
    /// switched off. A patch keeps its state unless its own script changed.
    public func update(registry: PatchRegistry) {
        self.registry = registry
        compile(keepingState: true)
        needsFrame = true
    }

    /// Starts the prototype over: clears all state and time.
    public func restart() {
        time = 0
        frameCount = 0
        arena.reset()
        twoFinger = OrigamiTwoFingerState()
        keysDown = []
        keysPressed = []
        focus = nil
        fieldText = [:]
        fieldChanged = []
        fieldSubmitted = []
        fieldsCleared = []
        fieldsClearedBefore = []
        focusCandidate = nil
        hovered = nil
        mouseButtons = []
        mousePoint = nil
        scrollDelta = .zero
        pendingEvents = []
        openRequests = []
        responses = [:]
        scriptRequests = [:]
        scriptReplies = [:]
        // Each is cancelled as the task it is, so the host stops the right thing.
        for (id, task) in openAIRequests { aiHandler?(AIRequest(id: id, task: task, phase: .cancel, model: "")) }
        openAIRequests = [:]
        aiUpdates = [:]
        closeWebSockets()
        effects = []
        pendingDeviceEvents = []
        hardwareRequests = [:]
        keyboardStatus = nil
        device = device.filter { !$0.key.hasPrefix("hardware.") && !$0.key.hasPrefix("keyboard.") }
        videos = [:]
        unplayableVideos = []
        edgeSwipe = nil
        painter.reset()
        compile(keepingState: false)
        needsFrame = true
    }

    private func compile(keepingState: Bool) {
        let graph = expanded.graph
        let liveHardware = Set(graph.nodes.filter { HardwareRequest.isHardware(kind: $0.kind) }.map { "hardware.\($0.id.uuidString)." })
        device = device.filter { key, _ in
            !key.hasPrefix("hardware.") || liveHardware.contains { key.hasPrefix($0) }
        }
        let previousIndex = indexByID
        let previousNodes = nodes
        let previousOutputs = outputs
        let previousStates = states
        let previousWants = wantsFrame

        // Evaluation order: every patch after the patches it reads from. A cable that closes
        // a cycle is left as a back edge, which reads the previous frame's value.
        let byID = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var incoming: [NodeID: [Connection]] = [:]
        // The views whose frame outputs a cable reads.
        var framesRead: Set<NodeID> = []
        for connection in graph.connections {
            incoming[connection.to.node, default: []].append(connection)
            if ViewOutput.ids.contains(connection.from.port) { framesRead.insert(connection.from.node) }
        }
        var order: [NodeID] = []
        var visited: Set<NodeID> = []
        var visiting: Set<NodeID> = []
        func dependencies(of id: NodeID, _ follow: (NodeID) -> Void) {
            guard let node = byID[id] else { return }
            // Coordinated gestures read inputs when a finger lands, from the last frame.
            // Frame ports likewise read the last layout, not this tick's view inputs.
            if !node.isCoordinatedGesture {
                for connection in incoming[id] ?? [] {
                    if ViewOutput.ids.contains(connection.from.port),
                       byID[connection.from.node]?.kind == PatchKind.view { continue }
                    follow(connection.from.node)
                }
            }
            if node.kind == "receive", let source = broadcaster(for: node, in: graph) { follow(source) }
        }
        func dismissal(of id: NodeID) -> NodeID? {
            guard let node = byID[id], node.kind == PatchKind.navigate, let back = node.origamiDismiss,
                  byID[back]?.kind == PatchKind.navigateBack else { return nil }
            return back
        }
        func reads(_ start: NodeID, from target: NodeID) -> Bool {
            var seen: Set<NodeID> = [start]
            var next = [start]
            func enqueue(_ source: NodeID) {
                if seen.insert(source).inserted { next.append(source) }
            }
            while let id = next.popLast() {
                if id == target { return true }
                dependencies(of: id, enqueue)
                if let back = dismissal(of: id) { enqueue(back) }
            }
            return false
        }
        func visit(_ id: NodeID) {
            guard byID[id] != nil, !visited.contains(id), !visiting.contains(id) else { return }
            visiting.insert(id)
            dependencies(of: id, visit)
            // Dismiss belongs to the same Origami screen as Progress. Run it first
            // unless it reads Progress itself, in which case that would add a cycle.
            if let back = dismissal(of: id), !visited.contains(back), !visiting.contains(back),
               !reads(back, from: id) {
                visit(back)
            }
            visiting.remove(id)
            visited.insert(id)
            order.append(id)
        }
        for node in graph.nodes { visit(node.id) }

        layersByID = Dictionary(expanded.screen.flattened.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shaders = layersByID.values.compactMap(\.shader)
        hasShaders = !shaders.isEmpty
        hasCustomViews = layersByID.values.contains { $0.custom != nil }
        hasScenes = layersByID.values.contains { $0.scene != nil }
        usesTwoFinger = order.contains { byID[$0]?.kind == "origamiTwoFinger" }
        hasVideos = layersByID.values.contains { $0.kind.hasPlayhead }
        if !keepingState { navigation = Navigation() }
        let pages = expanded.screen.pages
        navigation.settle(pages: pages.map(\.id))
        if !keepingState { navigation.start(at: startPage, screens: pages, navigates: graph.nodes) }
        indexByID = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let portsByID = Dictionary(uniqueKeysWithValues: order.map { id in
            let node = byID[id]!
            let used = node.scene == nil ? nil : Set((incoming[id] ?? []).map(\.to.port))
            return (id, registry.ports(for: node, sceneInputs: used))
        })

        nodes = order.map { id in
            let node = byID[id]!
            var ports = portsByID[id]!
            let role: Role
            if node.kind == PatchKind.view, let layer = node.layerID {
                role = .view(
                    layer, instance: node.componentID != nil,
                    scrolls: node.componentID == nil && layersByID[layer]?.arrangement == .scrollView
                )
            } else if node.kind == PatchKind.interaction, let layer = node.layerID {
                role = .interaction(
                    layer, observesDescendants: node.observesDescendantTouches == true,
                    origami: node.origamiInteraction == true)
            } else if node.kind == "scenePick", let layer = node.layerID {
                role = .scenePick(layer)
            } else if node.kind == "drag3D", let layer = node.layerID {
                role = .drag3D(layer)
            } else if SpatialPatches.readers.contains(where: { $0.kind == node.kind }), let layer = node.layerID {
                role = .sceneRead(layer)
            } else if node.kind == "scroll", let layer = node.layerID {
                role = .scroll(layer)
            } else if node.kind == "layerSize", let layer = node.layerID {
                role = .layerSize(layer)
            } else if node.kind == "origamiLayerInfo", let layer = node.layerID {
                role = .origamiLayerInfo(layer)
            } else if node.kind == PatchKind.videoTime, let layer = node.layerID {
                role = .videoTime(layer)
            } else if node.kind == PatchKind.navigate {
                role = .navigate(node.layerID)
            } else if node.kind == PatchKind.navigateBack {
                role = .navigateBack
            } else if node.kind == "textInput", let layer = node.layerID {
                role = .textInput(layer)
            } else if node.kind == "swipe", let layer = node.layerID {
                role = .swipe(layer)
            } else if node.kind == "pinch", let layer = node.layerID {
                role = .pinch(layer)
            } else if node.kind == PatchKind.tap, let layer = node.layerID {
                role = .tap(layer)
            } else if node.kind == PatchKind.longPress, let layer = node.layerID {
                role = .longPress(layer)
            } else if node.kind == PatchKind.pan, let layer = node.layerID {
                role = .pan(layer)
            } else if node.kind == PatchKind.rotation, let layer = node.layerID {
                role = .rotation(layer)
            } else if node.kind == "hover", let layer = node.layerID {
                role = .hover(layer)
            } else if node.kind == "origamiHover", let layer = node.layerID {
                role = .origamiHover(layer)
            } else if node.kind == "photoLibrary" {
                role = .photoLibrary
            } else if node.kind == "networkRequest" {
                role = .network
            } else if node.kind == StandardPatches.webSocket.kind {
                role = .webSocket
            } else if let task = StandardPatches.aiTasks[node.kind] {
                role = .ai(task)
            } else if let definition = registry.definition(node.kind), let keys = definition.deviceOutputs {
                role = .device(definition, keys: keys)
            } else if node.kind == "receive" {
                role = .receive(broadcaster: broadcaster(for: node, in: graph).flatMap { indexByID[$0] })
            } else if node.kind == "keyboard" {
                role = .keyboard
            } else if node.kind == "origamiMouse" {
                role = .origamiMouse
            } else if node.kind == "origamiSingleTouch" {
                role = .origamiSingleTouch
            } else if node.kind == "origamiTwoFinger" {
                role = .origamiTwoFinger
            } else if let definition = registry.definition(node.kind),
                      !SpatialPatches.readers.contains(where: { $0.kind == node.kind }),
                      !["interaction", "scenePick", "drag3D", "scroll", "layerSize", "origamiLayerInfo", PatchKind.videoTime, "networkRequest", "textInput", "swipe", "pinch", "hover", "origamiHover",
                        PatchKind.navigate, PatchKind.navigateBack, PatchKind.tap, PatchKind.longPress, PatchKind.pan, PatchKind.rotation].contains(node.kind),
                      StandardPatches.aiTasks[node.kind] == nil {
                role = .patch(definition)
            } else {
                role = .unknown
            }

            // The cables into this patch, in the graph's order (the first into a port wins, as
            // `graph.connection(into:)` has it): a view has an input for every property, and
            // searching every cable of the graph for each was most of compiling.
            let cablesIn = incoming[id] ?? []
            var sources: [Source] = ports.inputs.map { port in
                if let connection = cablesIn.first(where: { $0.to.port == port.id }),
                   let sourceIndex = indexByID[connection.from.node],
                   let sourcePorts = portsByID[connection.from.node],
                   let outputIndex = sourcePorts.outputs.firstIndex(where: { $0.id == connection.from.port }),
                   Value.canConnect(from: sourcePorts.outputs[outputIndex].type, to: port.type) {
                    return .cable(node: sourceIndex, output: outputIndex)
                }
                return .literal(registry.literal(for: port, of: node))
            }

            // A view has an input for every property, and nearly all of them have no cable.
            // Only the cabled ones are kept, so a frame costs nothing for the rest.
            if case .view = role {
                let cabled = sources.indices.filter { if case .cable = sources[$0] { true } else { false } }
                ports.inputs = cabled.map { ports.inputs[$0] }
                sources = cabled.map { sources[$0] }
            }

            // Frame outputs are filled only when something reads them: a cable, or the
            // person asked to see them on the patch.
            var frameSlot: Int?
            if case .view = role, let first = ports.outputs.firstIndex(where: { $0.id == ViewOutput.x.id }),
               framesRead.contains(id)
                || (node.shownPorts ?? []).contains(where: ViewOutput.ids.contains) {
                frameSlot = first
            }

            var repeatsLayer: LayerID?
            if node.kind == PatchKind.componentInput, case .cable = sources.first,
               node.inputs["loops"]?.textValue != PatchKind.passLoopInside {
                repeatsLayer = node.layerID
            }

            return CompiledNode(
                id: id,
                kind: node.kind,
                valueType: registry.valueType(for: node),
                role: role,
                ports: ports,
                sources: sources,
                pulseOutputs: ports.outputs.indices.filter { ports.outputs[$0].type == .pulse },
                // A patch from an extension runs the script its definition has.
                script: node.script ?? registry.definition(node.kind)?.script,
                repeatsLayer: repeatsLayer,
                frameSlot: frameSlot
            )
        }
        instanceReaders = Set(nodes.compactMap { node -> LayerID? in
            switch node.role {
            case let .interaction(id, _, _), let .scenePick(id), let .sceneRead(id), let .drag3D(id),
                 let .textInput(id), let .swipe(id), let .tap(id), let .longPress(id),
                 let .pan(id), let .pinch(id), let .rotation(id), let .hover(id), let .origamiHover(id),
                 // Each copy of a repeated scroll view scrolls by itself.
                 let .view(id, _, true), let .scroll(id): id
            default: nil
            }
        })
        instanceCounts = instanceReaders.isEmpty ? [:] : resolved.instanceCounts()
        videoDrivers = [:]
        for node in nodes {
            guard case let .view(layer, _, _) = node.role,
                  let slot = node.ports.inputs.firstIndex(where: { $0.id == LayerProperty.time.rawValue }),
                  case let .cable(node: source, output: output) = node.sources[slot],
                  nodes[source].ports.outputs[output].id == "time" else { continue }
            let ports = nodes[source].ports.outputs
            if nodes[source].kind == "origamiVideoClock", let ended = ports.firstIndex(where: { $0.id == "ended" }) {
                videoDrivers[layer] = .clock(node: source, ended: ended)
            } else if nodes[source].kind == "origamiVideoScrub", let scrub = ports.firstIndex(where: { $0.id == "scrubbing" }) {
                videoDrivers[layer] = .scrub(node: source, scrubbing: scrub)
            }
        }
        framedLayers = Set(nodes.compactMap { node -> LayerID? in
            switch node.role {
            case let .layerSize(layer), let .origamiLayerInfo(layer): layer
            case let .view(layer, _, _) where node.frameSlot != nil: layer
            default: nil
            }
        })
        laidOut = frames(in: resolved)
        scrollOwners = [:]
        shownScrollViews = nil
        navigateNodes = [:]
        frameSources.removeAll(keepingCapacity: true)
        for (index, node) in nodes.enumerated() {
            if let slot = node.frameSlot, case let .view(layer, _, _) = node.role {
                frameSources.append((index, slot, layer))
            }
            switch node.role {
            case let .view(layer, _, true), let .scroll(layer):
                if scrollOwners[layer] == nil { scrollOwners[layer] = index }
            case let .navigate(layer):
                if let layer { navigateNodes[layer, default: []].append(index) }
            default: break
            }
        }

        capabilities = Set(nodes.compactMap { registry.definition($0.kind)?.capability })
        if layersByID.values.contains(where: { $0.kind == .camera })
            || capabilities.contains(.faceTracking) || capabilities.contains(.handTracking) {
            capabilities.insert(.camera)
        }

        outputs = nodes.map { [$0.ports.outputs.map(\.defaultValue)] }
        states = nodes.map { _ in [nil] }
        lastInputs = nodes.map { _ in nil }
        wantsFrame = nodes.map { _ in false }

        // Gestures under way go on with their patches, which may have new places in the
        // order; one whose patch is gone or is no longer the same kind ends there.
        if keepingState {
            arena.renumberOwners { old in
                guard previousNodes.indices.contains(old), let new = indexByID[previousNodes[old].id],
                      nodes[new].kind == previousNodes[old].kind else { return nil }
                return new
            }
        }
        origamiHoverReaders.removeAll(keepingCapacity: true)
        hoverLayers.removeAll(keepingCapacity: true)
        usesMouse = false
        for (index, node) in nodes.enumerated() {
            switch node.role {
            case .origamiMouse: usesMouse = true
            case let .hover(layer): hoverLayers.insert(layer)
            case let .origamiHover(layer): origamiHoverReaders.append((index, layer))
            default: break
            }
        }

        sceneHoverLayers = Set(nodes.compactMap {
            if case let .scenePick(layer) = $0.role { return layer }
            return nil
        })
        var kept: Set<NodeID> = []
        if keepingState {
            for (index, node) in nodes.enumerated() {
                guard let old = previousIndex[node.id] else { continue }
                let before = previousNodes[old]
                guard before.kind == node.kind, before.valueType == node.valueType, before.script == node.script,
                      before.ports.outputs == node.ports.outputs
                else { continue }
                outputs[index] = previousOutputs[old]
                states[index] = previousStates[old]
                wantsFrame[index] = previousWants[old]
                kept.insert(node.id)
                // Last inputs are deliberately not carried over: every patch evaluates once
                // after an edit, so changed literals and cables take effect.
            }
        }
        // A script that starts over is not waiting for what its old self asked.
        forgetScriptRequests { !kept.contains($0.node) }
        if let lastPhotoSheet, !kept.contains(lastPhotoSheet.node) { self.lastPhotoSheet = nil }
        photoRequests = photoRequests.filter { kept.contains($0.key) }
        let activePhotoRequests = Set(photoRequests.values)
        if let visiblePhotoSheet, !activePhotoRequests.contains(visiblePhotoSheet) {
            photoSheetDidDismiss(visiblePhotoSheet)
            dismissPhotoSheet?(visiblePhotoSheet)
        }
        photoOptions = photoOptions.filter { activePhotoRequests.contains($0.key) }
        pickedPhotos = pickedPhotos.filter { kept.contains($0.key) }
        // Nor is an AI patch that was deleted or replaced: what it asked for is stopped (a
        // voice speaking, a microphone recording, a stream still coming), as the task it
        // is. A Network Request's answer, when it comes, is let go rather than kept for ever.
        for (old, node) in previousNodes.enumerated() where !kept.contains(node.id) {
            for state in previousStates[old] {
                if let ai = state as? AIState {
                    for id in ai.waitingOn {
                        guard let task = openAIRequests.removeValue(forKey: id) else { continue }
                        aiUpdates[id] = nil
                        aiHandler?(AIRequest(id: id, task: task, phase: .cancel, model: ""))
                    }
                } else if let network = state as? NetworkState, let pending = network.pending {
                    openRequests.remove(pending)
                    responses[pending] = nil
                } else if let socket = (state as? WebSocketState)?.socket {
                    closeWebSocket(socket)
                }
            }
        }
        // What was played and typed in views that are gone is forgotten with them.
        videos = videos.filter { layersByID[$0.key.layer] != nil }
        fieldText = fieldText.filter { layersByID[$0.key.layer] != nil }
    }

    /// Requests sent for Network Request patches and scripts that are still waited on: for tests.
    var openRequestCount: Int { openRequests.count }
    /// Answers that arrived and wait for their patch: for tests.
    var waitingResponseCount: Int { responses.count }

    /// Stops waiting for the scripts' requests that `gone` picks out; a late answer to one
    /// is then ignored.
    private func forgetScriptRequests(where gone: ((node: NodeID, row: Int, token: Int)) -> Bool) {
        for (id, owner) in scriptRequests where gone(owner) {
            scriptRequests[id] = nil
            openRequests.remove(id)
            responses[id] = nil
        }
        for (node, replies) in scriptReplies {
            let left = replies.filter { !gone((node, $0.row, $0.reply.token)) }
            scriptReplies[node] = left.isEmpty ? nil : left
        }
    }

    private func variableName(_ node: PatchNode) -> String {
        node.inputs["name"]?.textValue ?? "Variable"
    }

    /// The Broadcast patch a Receive listens to: same name and same type.
    private func broadcaster(for receiver: PatchNode, in graph: Graph) -> NodeID? {
        let name = variableName(receiver)
        let type = registry.valueType(for: receiver)
        return graph.nodes.first {
            $0.kind == "broadcast" && variableName($0) == name && registry.valueType(for: $0) == type
        }?.id
    }

    // MARK: Input

    public func send(_ event: InputEvent) {
        interactionRecording?(event, nil)
        pendingEvents.append(event)
        needsFrame = true
    }

    /// Whether another tick would change anything. When false the host can pause its frame clock.
    public var needsAnotherFrame: Bool { needsFrame }

    /// Asks for a frame because something the prototype is drawn with arrived from outside
    /// (a font, an icon): the next frame lays out and draws with it.
    public func setNeedsFrame() { needsFrame = true }

    private struct TouchTargets {
        /// The patches that listen for touches on each layer, in the order they run, as
        /// the arena's recognizers.
        var gestures: [LayerID: [(owner: Int, kind: GestureArena.Kind)]] = [:]
    }

    /// What an input of a patch holds now: its stored value, or what its cable last brought.
    private func setting(_ index: Int, _ slot: Int, instance: Int = 0) -> Value? {
        guard slot < nodes[index].sources.count else { return nil }
        switch nodes[index].sources[slot] {
        case let .literal(value): return value
        case let .cable(from, output):
            let rows = outputs[from]
            guard !rows.isEmpty else { return nil }
            let row = rows[instance % rows.count]
            return row.indices.contains(output) ? row[output] : nil
        }
    }

    // Scroll eligibility and direction belong to the copy under the finger, not the first loop row.
    private func scrollTarget(_ hit: ResolvedLayer.Hit) -> (owner: Int, horizontal: Bool, threshold: Double?)? {
        guard let owner = scrollOwners[hit.layer] else { return nil }
        if case .view = nodes[owner].role {
            return (owner, shownScrollView(hit.layer, instance: hit.instance)?.value(.axis).textValue == "Horizontal", nil)
        }
        func input(_ slot: Int) -> Value? { setting(owner, slot, instance: hit.instance) }
        guard input(9)?.boolValue != false else { return nil }
        let x = input(5)?.numberValue ?? -1, y = input(6)?.numberValue ?? -1
        if x < 0 || y < 0 { return (owner, input(0)?.textValue == "Horizontal", nil) }
        guard x > 0 || y > 0 else { return nil }
        let locked: Bool
        if case let .object(options)? = input(4) {
            locked = options["DirectionalLockEnabled"]?.boolValue ?? true
        } else {
            locked = true
        }
        return (owner, y <= 0 && x > 0, locked ? 8 : 0)
    }

    private func touchTargets() -> TouchTargets {
        var targets = TouchTargets()
        func count(_ index: Int, _ slot: Int, _ fallback: Int) -> Int {
            min(max(setting(index, slot)?.numberValue.whole ?? fallback, 0), 10)
        }
        for (index, node) in nodes.enumerated() {
            func listen(_ layer: LayerID, _ kind: GestureArena.Kind) {
                targets.gestures[layer, default: []].append((index, kind))
            }
            switch node.role {
            case let .interaction(layer, _, origami):
                if setting(index, 0)?.boolValue != false { listen(layer, origami ? .origamiTouch : .touch) }
            case let .scenePick(layer), let .drag3D(layer): listen(layer, .touch)
            case let .swipe(layer): listen(layer, .swipe(fingers: max(count(index, 0, 1), 1)))
            case let .tap(layer):
                listen(layer, .tap(taps: max(count(index, 0, 1), 1), fingers: max(count(index, 1, 1), 1)))
            case let .longPress(layer):
                let duration = setting(index, 0)?.numberValue ?? GestureMetrics.longPressDelay
                listen(layer, .longPress(duration: min(max(duration.clampedFinite, 0), 60), fingers: max(count(index, 1, 1), 1)))
            case let .pan(layer):
                let direction: GestureArena.PanDirection = switch setting(index, 0)?.textValue {
                case "Horizontal": .horizontal
                case "Vertical": .vertical
                default: .any
                }
                listen(layer, .pan(direction: direction, minFingers: max(count(index, 1, 1), 1), maxFingers: count(index, 2, 0)))
            case let .pinch(layer): listen(layer, .pinch)
            case let .rotation(layer): listen(layer, .rotation)
            default: break
            }
        }
        return targets
    }

    /// Whether a copy of a scroll view is coasting, bouncing or settling on a page.
    private func isScrolling(_ hit: ResolvedLayer.Hit) -> Bool {
        let layer = hit.layer
        return nodes.indices.contains { index in
            switch nodes[index].role {
            case .view(layer, _, true), .scroll(layer):
                // A finger at rest on it leaves no speed; a flick, a bounce or a page settling does.
                guard states[index].indices.contains(hit.instance),
                      let state = states[index][hit.instance] as? ScrollState else { return false }
                if let physics = state.origami { return physics.isMoving }
                return max(abs(state.velocity), abs(state.velocityX), abs(state.velocityY)) > Runtime.caughtScrollSpeed
            default: return false
            }
        }
    }

    /// Whether a finger moving `along` (points, positive toward a higher offset) could still
    /// move the content of the copy of a scroll view the arena's key names before it
    /// reaches an end. Copies of a repeated scroll view share their owner, not their state.
    private func canScroll(_ key: GestureArena.Key, _ along: Double) -> Bool {
        let owner = key.owner
        guard states.indices.contains(owner), states[owner].indices.contains(key.hit.instance),
              let state = states[owner][key.hit.instance] as? ScrollState else { return true }
        if state.origami != nil {
            func can(_ offset: Double, _ low: Double, _ high: Double) -> Bool {
                along > 0 ? offset < high - 0.5 : offset > low + 0.5
            }
            return can(state.offsetX, state.lowX, state.highX) || can(state.offsetY, state.lowY, state.highY)
        }
        return along > 0 ? state.offset < state.high - 0.5 : state.offset > state.low + 0.5
    }

    private func gestureCoordination(_ index: Int, instance: Int) -> GestureArena.Coordination {
        func value(_ name: String) -> Value? {
            guard let slot = nodes[index].ports.inputs.firstIndex(where: { $0.id == name }) else { return nil }
            return setting(index, slot, instance: instance)
        }
        var options = GestureArena.Coordination()
        options.priority = value("priority")?.numberValue.clampedFinite ?? 0
        options.simultaneousGroup = value("simultaneousGroup")?.textValue ?? ""
        options.requireFailure = value("requireFailure").flatMap { UUID(uuidString: $0.textValue) }
        options.directionalLock = value("directionalLock")?.boolValue ?? false
        options.handoff = value("handoff")?.boolValue ?? false
        options.moving = value("moving")?.boolValue ?? false
        return options
    }

    private func gestureCandidate(_ owner: Int, _ hit: ResolvedLayer.Hit, _ kind: GestureArena.Kind) -> GestureArena.Candidate {
        GestureArena.Candidate(owner: owner, hit: hit, kind: kind, identity: nodes[owner].id,
                               coordination: gestureCoordination(owner, instance: hit.instance))
    }

    /// A finger comes down: the arena is told which recognizers it could mean.
    ///
    /// The touch belongs to the topmost view under it that listens for touches; views that
    /// do not listen do not block it. It is offered to that view's gesture patches, to those
    /// of the views that view is in, and to the scroll views it is in: a button on a bar
    /// over a list neither scrolls the list nor is caught by it. Deeper views come first.
    ///
    /// The raw touch is separate, as a view's own touches are from its recognizers in
    /// UIKit: it goes to the Interactions of the topmost view under the finger that has an
    /// Interaction or a Swipe, whatever gesture patches lie over it. So a picture that only
    /// listens for a pinch does not keep a tap from the button behind it or the view it is in.
    /// Imported interactions also observe that touch on the hit's ancestors, not on siblings.
    private func touchBegan(_ id: Int, at point: Point2) {
        let targets = touchTargets()
        var hits = resolved.hits(at: point, options: .touch)[...]
        // Native screens block touches even when empty. Origami takes the first
        // interactive branch instead: skip an imported screen only if nothing at
        // this point listens, keeping raw touches and gestures on the same screen.
        while let page = hits.firstIndex(where: { layersByID[$0.layer]?.isPage == true }) {
            let pageLayer = hits[page].layer
            if layersByID[pageLayer]?.origamiTransform == true,
               !hits[...page].contains(where: { hit in
                   targets.gestures[hit.layer] != nil || isTextField(hit) || scrollTarget(hit) != nil
               }) {
                hits = hits[(page + 1)...]
                continue
            }
            // The page's own containers still hear gestures on the page they hold.
            let containers = hits[(page + 1)...].filter { hit in
                hit.layer != pageLayer && layersByID[hit.layer]?.contains(pageLayer) == true
            }
            hits = hits[...page] + containers
            break
        }
        // The first finger down, or the same finger come down again without lifting.
        if arena.fingersDown.allSatisfy({ $0.id == id }) {
            focusCandidate = (id, hits.first.flatMap { isTextField($0) ? $0 : nil }, point)
        }
        let target = hits.first { targets.gestures[$0.layer] != nil }
        // Handoff on a gesture of that view, or of a view it is in, lets the scroll views
        // inside it under the finger take part too: the innermost moves first and hands the
        // touch out at its end (a list in a sheet hands it to the sheet's Pan).
        let handsOff = target.map { target in
            hits.contains { hit in
                (hit == target || layersByID[hit.layer]?.contains(target.layer) == true)
                    && targets.gestures[hit.layer]?.contains { gestureCoordination($0.owner, instance: hit.instance).handoff } == true
            }
        } ?? false
        let touched = hits.first { hit in
            targets.gestures[hit.layer]?.contains { gesture in
                if case .swipe = gesture.kind { true } else { gesture.kind.isRawTouch }
            } == true
        }
        var candidates: [GestureArena.Candidate] = []
        var seen: Set<LayerID> = []
        var caught = false
        for hit in hits {
            let holdsTarget = target.map {
                hit == $0 || (hit.layer != $0.layer && layersByID[hit.layer]?.contains($0.layer) == true)
                    || (handsOff && hit.layer != $0.layer && layersByID[$0.layer]?.contains(hit.layer) == true)
            }
            for gesture in targets.gestures[hit.layer] ?? [] {
                if gesture.kind.isRawTouch {
                    if hit != touched {
                        guard case .interaction(_, true, _) = nodes[gesture.owner].role, let touched,
                              hit.layer != touched.layer, layersByID[hit.layer]?.contains(touched.layer) == true,
                              instanceCounts[hit.layer] == 1 || hit.instance == touched.instance else { continue }
                    }
                } else if holdsTarget != true { continue }
                candidates.append(gestureCandidate(gesture.owner, hit, gesture.kind))
            }
            if let scroll = scrollTarget(hit), holdsTarget != false, seen.insert(hit.layer).inserted {
                let moving = isScrolling(hit)
                caught = caught || moving
                var candidate = gestureCandidate(scroll.owner, hit, .scroll(horizontal: scroll.horizontal, moving: moving))
                candidate.coordination.scrollThreshold = scroll.threshold
                candidates.append(candidate)
            }
        }
        // Imported Interactions still observe the press that stops a coast. Native
        // controls wait for the next press, except a Pan that can take a handoff.
        if caught {
            let coasting = candidates.compactMap { candidate -> LayerID? in
                if case .scroll(_, moving: true) = candidate.kind { candidate.hit.layer } else { nil }
            }
            candidates.removeAll { candidate in
                switch candidate.kind {
                case .scroll: return false
                case .pan:
                    return !handsOff || !coasting.contains { layer in
                        layer != candidate.hit.layer && layersByID[candidate.hit.layer]?.contains(layer) == true
                    }
                case .origamiTouch: return false
                default: return true
                }
            }
        }
        // Enabling handoff on a participating gesture also enables it for the scroll chain.
        // A handoff goes outward only, so each is told which views under the finger it is in.
        if candidates.contains(where: { $0.coordination.handoff }) {
            for index in candidates.indices {
                if case .scroll = candidates[index].kind { candidates[index].coordination.handoff = true }
                let layer = candidates[index].hit.layer
                candidates[index].enclosing = Set(hits.lazy.map(\.layer).filter { other in
                    other != layer && self.layersByID[other]?.contains(layer) == true
                })
            }
        }
        candidates = candidates.enumerated().sorted {
            let a = $0.element.coordination.priority, b = $1.element.coordination.priority
            return a == b ? $0.offset < $1.offset : a > b
        }.map(\.element)
        arena.begin(id: id, at: point, time: time, candidates: candidates)
    }

    /// Origami's Text Input reports Enter Pressed without resigning. A background
    /// tap only dismisses it if the graph sends End Editing.
    private var requiresExplicitDismissal: Bool {
        guard let focus else { return false }
        return layersByID[focus.layer]?.origamiTextInput == true
    }

    /// A tap on another field always transfers focus.
    private func touchEnded(_ id: Int, at point: Point2) {
        let ended = arena.end(id: id, at: point, time: time)
        guard let candidate = focusCandidate, candidate.id == id else { return }
        if (point - candidate.start).length <= Runtime.tapSlop, ended?.heldLong != true, ended?.wasTaken != true {
            if candidate.hit != nil || !requiresExplicitDismissal { focus = candidate.hit }
        }
        focusCandidate = nil
    }

    private func finite(_ point: Point2) -> Point2 {
        Point2(x: point.x.clampedFinite, y: point.y.clampedFinite)
    }

    private func isTextField(_ hit: ResolvedLayer.Hit) -> Bool {
        layersByID[hit.layer]?.kind == .textField
    }

    /// What a text field holds: what was typed, or the text it starts with.
    private func text(of hit: ResolvedLayer.Hit) -> String {
        fieldText[hit] ?? layersByID[hit.layer]?.value(.text).textValue ?? ""
    }

    /// Hands an event to the swipe back from the edge, if it is that swipe's. Returns
    /// whether it took it.
    private func edgeSwipeTakes(_ event: InputEvent, begunThisTick: inout Set<Int>) -> Bool {
        let width = max(resolved.size.width, 1)
        switch event {
        case let .touchBegan(id, point):
            guard edgeSwipe == nil, !showsEveryScreen, navigation.canSwipeBack, point.x.isFinite,
                  point.x <= navigation.swipeBackWidth, arena.fingersDown.isEmpty else { return false }
            edgeSwipe = (id, point.x, point.x, time, 0)
            begunThisTick.insert(id)
            return true
        case let .touchChanged(id, point):
            guard var swipe = edgeSwipe, swipe.id == id, point.x.isFinite else { return false }
            if time > swipe.lastTime { swipe.velocity = (point.x - swipe.lastX) / (time - swipe.lastTime) }
            swipe.lastX = point.x
            swipe.lastTime = time
            edgeSwipe = swipe
            navigation.dragBack((point.x - swipe.startX) / width)
            return true
        case let .touchEnded(id, _), let .touchCancelled(id):
            guard let swipe = edgeSwipe, swipe.id == id else { return false }
            edgeSwipe = nil
            if case .touchCancelled = event {
                navigation.endDragBack(velocity: -1)
            } else {
                navigation.endDragBack(velocity: swipe.velocity / width)
            }
            needsFrame = true
            return true
        default:
            return false
        }
    }

    private func processEvents(dt: Double) {
        arena.beginFrame()
        keysPressed = []
        fieldChanged = []
        fieldSubmitted = []
        scrollDelta = .zero
        var begunThisTick: Set<Int> = []
        var buttonsPressedThisTick: MouseButtons = []
        var index = 0

        events: while index < pendingEvents.count {
            var event = pendingEvents[index]
            // One finger without a name is finger 0.
            switch event {
            case let .touchDown(point): event = .touchBegan(id: 0, point)
            case let .touchMoved(point): event = .touchChanged(id: 0, point)
            case let .touchUp(point): event = .touchEnded(id: 0, point)
            default: break
            }
            // A finger at the left edge of a pushed screen drags it back, as on iPhone. The
            // edge is the system's there: nothing under the finger hears it.
            if edgeSwipeTakes(event, begunThisTick: &begunThisTick) {
                index += 1
                continue
            }
            switch event {
            case let .touchBegan(id, point):
                arena.settle(canScroll: canScroll)
                touchBegan(id, at: finite(point))
                begunThisTick.insert(id)
            case let .touchChanged(id, point):
                // Fingers that move in one frame are looked at together (`settle`).
                arena.move(id: id, to: finite(point))
            case let .touchEnded(id, point):
                // Keep a down and its up in separate frames so Down is visible for a frame.
                if begunThisTick.contains(id) { break events }
                arena.settle(canScroll: canScroll)
                touchEnded(id, at: finite(point))
            case let .touchCancelled(id):
                if begunThisTick.contains(id) { break events }
                arena.settle(canScroll: canScroll)
                arena.cancel(id: id)
                if focusCandidate?.id == id { focusCandidate = nil }
            case .touchDown, .touchMoved, .touchUp:
                break
            case let .keyDown(key):
                let name = key.lowercased()
                if !keysDown.contains(name) { keysPressed.insert(name) }
                keysDown.insert(name)
            case let .keyUp(key):
                keysDown.remove(key.lowercased())
            case let .text(typed):
                if let focus, !typed.isEmpty {
                    fieldText[focus] = text(of: focus) + typed
                    fieldChanged.insert(focus)
                }
            case .deleteBackward:
                if let focus, !text(of: focus).isEmpty {
                    fieldText[focus] = String(text(of: focus).dropLast())
                    fieldChanged.insert(focus)
                }
            case .submit:
                if let focus {
                    fieldSubmitted.insert(focus)
                    if !requiresExplicitDismissal { self.focus = nil }
                }
            case let .pinchBegan(point):
                // The topmost view under it that listens for a pinch or a turn.
                let targets = touchTargets()
                func twoFingered(_ kind: GestureArena.Kind) -> Bool { kind == .pinch || kind == .rotation }
                let hit = resolved.hits(at: finite(point), options: .touch).first { hit in
                    targets.gestures[hit.layer]?.contains { twoFingered($0.kind) } == true
                }
                let candidates = hit.map { hit in
                    (targets.gestures[hit.layer] ?? []).filter { twoFingered($0.kind) }
                        .map { gestureCandidate($0.owner, hit, $0.kind) }
                } ?? []
                arena.indirectBegan(at: finite(point), candidates: candidates)
                twoFinger.indirectActive = true
                twoFinger.indirectScale = 1
                twoFinger.indirectRotation = 0
            case let .pinchChanged(scale, rotation):
                arena.indirectChanged(scale: scale, rotation: rotation)
                if twoFinger.indirectActive {
                    twoFinger.indirectScale = scale.clampedFinite
                    twoFinger.indirectRotation = rotation.clampedFinite
                }
            case .pinchEnded:
                arena.indirectEnded()
                twoFinger.indirectActive = false
            case let .hover(point):
                hoverPoint = point.map(finite)
            case let .mouseButtons(buttons, point):
                // A button that went down this frame goes up in the next, so it is seen for a frame.
                if !mouseButtons.subtracting(buttons).isDisjoint(with: buttonsPressedThisTick) { break events }
                buttonsPressedThisTick.formUnion(buttons.subtracting(mouseButtons))
                mouseButtons = buttons
                mousePoint = buttons.isEmpty ? nil : finite(point)
            case let .scrollWheel(dx, dy):
                // The last scroll of a frame counts, as in Origami: they are not added up.
                scrollDelta = Point2(x: dx.clampedFinite, y: dy.clampedFinite)
            }
            index += 1
        }
        pendingEvents.removeFirst(index)

        // What is under a still pointer can change as layers move, so this is asked every frame.
        if !picks.isEmpty { picks.removeAll(keepingCapacity: true) }
        if !origamiHoverHits.isEmpty { origamiHoverHits.removeAll(keepingCapacity: true) }
        if let hoverPoint, usesHover {
            let hits = resolved.hits(at: hoverPoint, options: .touch)
            if !origamiHoverReaders.isEmpty { origamiHoverHits.formUnion(hits) }
            hovered = hits.first { hoverLayers.contains($0.layer) }
            sceneHovered = hits.first { sceneHoverLayers.contains($0.layer) }
        } else {
            hovered = nil
            sceneHovered = nil
        }

        arena.settle(canScroll: canScroll)
        arena.advance(time: time, dt: dt)
        updateTwoFinger()
    }

    /// Two fingers anywhere on the screen: active from the moment both are down, with no
    /// recognition threshold, so Pop Switch follows the first small move.
    private func updateTwoFinger() {
        guard usesTwoFinger else {
            if twoFinger.active { twoFinger = OrigamiTwoFingerState() }
            return
        }
        let fingers = arena.fingersDown.sorted {
            $0.downTime == $1.downTime ? $0.id < $1.id : $0.downTime < $1.downTime
        }
        guard fingers.count >= 2 else {
            twoFinger.physicalActive = false
            twoFinger.firstID = nil
            twoFinger.secondID = nil
            return
        }
        let first = fingers[0], second = fingers[1]
        // The subtraction order matters even on a horizontal press: atan2(+0, -x)
        // starts at +π, and Origami does not wrap the subsequent angle difference.
        let arm = first.current - second.current
        let spread = max(arm.length, 1)
        let angle = atan2(arm.y, arm.x)
        let center = Point2(x: (first.current.x + second.current.x) * 0.5,
                            y: (first.current.y + second.current.y) * 0.5)
        if !twoFinger.physicalActive || twoFinger.firstID != first.id || twoFinger.secondID != second.id {
            if !twoFinger.physicalActive {
                twoFinger.scale = 1
                twoFinger.rotation = 0
                twoFinger.x = 0
                twoFinger.y = 0
            }
            twoFinger.startSpread = spread
            twoFinger.startAngle = angle
            twoFinger.startCenter = center
            twoFinger.firstID = first.id
            twoFinger.secondID = second.id
            twoFinger.physicalActive = true
            return
        }
        twoFinger.scale = (spread / twoFinger.startSpread).clampedFinite
        twoFinger.rotation = ((angle - twoFinger.startAngle) * 180 / .pi).clampedFinite
        twoFinger.x = (center.x - twoFinger.startCenter.x).clampedFinite
        twoFinger.y = (center.y - twoFinger.startCenter.y).clampedFinite
    }

    // MARK: Frame

    /// Advances the prototype by `dt` seconds. Returns whether another frame is needed.
    @discardableResult
    public func tick(dt: Double) -> Bool {
        interactionRecording?(nil, dt)
        time += dt
        frameCount += 1
        processEvents(dt: dt)
        if !sceneFrames.isEmpty { sceneFrames.removeAll(keepingCapacity: true) }
        deviceEvents = pendingDeviceEvents
        pendingDeviceEvents = []
        let previousHardwareRequests = hardwareRequests
        hardwareRequests.removeAll(keepingCapacity: true)
        // Answers to scripts' requests go to their patches, which run this frame for them.
        if !scriptRequests.isEmpty {
            for (id, response) in responses {
                guard let owner = scriptRequests.removeValue(forKey: id) else { continue }
                responses[id] = nil
                openRequests.remove(id)
                scriptReplies[owner.node, default: []].append((owner.row, ScriptReply(token: owner.token, response: response, id: id)))
            }
        }

        fieldsClearedBefore = fieldsCleared
        fieldsCleared = []

        var overrides: [LayerID: [LayerProperty: [Value]]] = [:]
        // What cables bring to view patches this frame, by layer and port id.
        var driven: [LayerID: [String: [Value]]] = [:]
        var drivenByInstance: [LayerID: [String: [Value]]] = [:]
        var repeats: [LayerID: Int] = [:]
        // Where each copy of a repeated scroll view has scrolled to, by layer and instance.
        var contentOffsets: [LayerID: [Value]] = [:]
        var stillActive = !pendingEvents.isEmpty
        var focusedKeyboard: KeyboardStatus?
        // Imported screens step their own springs before the patches read Progress, so
        // this frame's values are already this frame's.
        if navigation.hasPages, !showsEveryScreen, navigation.beginTick(dt: dt) { stillActive = true }

        // A frame reader can precede the view, or be the view itself.
        for (index, slot, layer) in frameSources {
            outputs[index] = frameRows(at: index, slot: slot, of: layer)
        }

        for index in nodes.indices {
            let node = nodes[index]

            // Gathered before this patch's pulses are cleared, so a patch cabled to itself
            // (a field's Submitted into its own Clear) reads its pulse from the last frame,
            // as any back edge does. Cleared after, it never saw it.
            let inputs = gatherInputs(for: node)

            // A pulse lasts one frame: it is cleared here, at the emitting patch's own turn,
            // so patches later in the order saw it this frame and back-edge readers see it
            // exactly once on the next.
            for row in outputs[index].indices {
                for output in node.pulseOutputs {
                    outputs[index][row][output] = .pulse(false)
                }
            }

            switch node.role {
            case let .view(layer, instance, scrolls):
                for (slot, port) in node.ports.inputs.enumerated() {
                    if instance {
                        drivenByInstance[layer, default: [:]][port.id] = inputs[slot]
                    } else {
                        driven[layer, default: [:]][port.id] = inputs[slot]
                    }
                }
                if scrolls {
                    // Each copy of a repeated scroll view scrolls by itself, with what its
                    // own row of each input brings.
                    let count = max(instanceCounts[layer] ?? 0, 1)
                    let properties = Runtime.scrollViewSettings
                    let slots = properties.map { property in node.ports.inputs.firstIndex { $0.id == property.rawValue } }
                    runScrolls(at: index, layer: layer, count: count) { row, state, finger in
                        // How far it can move comes from the last layout: content longer
                        // than the view scrolls by the difference.
                        let shown = shownScrollView(layer, instance: row)
                        // A copy left out of the last layout keeps where it was until it is back.
                        if shown == nil, count > 1 { return holdScroll(&state) }
                        let axis = shown?.value(.axis) ?? .text("Vertical")
                        let size = shown?.size ?? .zero
                        let room = (axis.textValue == "Horizontal" ? size.width : size.height) - (shown?.contentLength ?? 0)
                        var settings: [Value] = [axis, .number(min(room, 0)), .number(0)]
                        settings.reserveCapacity(3 + properties.count)
                        for (property, slot) in zip(properties, slots) {
                            if let slot, !inputs[slot].isEmpty {
                                settings.append(inputs[slot][row % inputs[slot].count])
                            } else {
                                settings.append(shown?.value(property) ?? property.defaultValue(for: .view))
                            }
                        }
                        return scrollStep(&state, finger: finger, inputs: settings[...], dt: dt)
                    }
                    if count == 1 {
                        overrides[layer, default: [:]][.contentOffset] = [outputs[index][0][0]]
                    } else {
                        // Put on the tree rather than fed in as a loop, so the offsets never
                        // decide how many copies there are.
                        contentOffsets[layer] = outputs[index].map { $0[0] }
                    }
                }
            case let .interaction(layer, _, origami):
                evaluateInteraction(at: index, layer: layer, enabled: inputs[0], origami: origami)
            case let .scenePick(layer):
                evaluatePick(at: index, layer: layer, targets: inputs.first ?? [])
            case let .sceneRead(layer):
                outputs[index] = sceneRows(index, layer, inputs)
            case let .drag3D(layer):
                evaluateSceneDrag(index, layer, inputs)
            case let .scroll(layer):
                // One row per copy of the layer it scrolls, each from its own row of the inputs.
                let ports = node.ports.inputs
                runScrolls(at: index, layer: layer, count: max(instanceCounts[layer] ?? 0, 1)) { row, state, finger in
                    let single = zip(inputs, ports).map { loop, port in loop.isEmpty ? port.defaultValue : loop[row % loop.count] }
                    if single.count > 9, !single[9].boolValue {
                        state.velocity = 0
                        state.velocityX = 0
                        state.velocityY = 0
                        state.grab = nil
                        state.jumpTarget = nil
                        state.origami?.disable()
                        return (false, [])
                    } else if single.count > 11, single[5].numberValue >= 0, single[6].numberValue >= 0 {
                        return origamiScrollStep(&state, finger: finger, single: single, dt: dt)
                    } else {
                        // Only the first four slots match Scroll View. The rest configure Origami, not physics.
                        return scrollStep(&state, finger: finger, inputs: single.prefix(4), dt: dt)
                    }
                }
            case let .layerSize(layer):
                outputs[index] = sizeRows(of: layer)
            case let .origamiLayerInfo(layer):
                outputs[index] = layerInfoRows(of: layer, firstFrame: frameCount == 1)
            case let .videoTime(layer):
                outputs[index] = videoRows(of: layer, asking: frameCount)
            case let .navigate(layer):
                // Inputs: go, style, response, origamiTiming, edgeSwipe, material.
                let edgeSwipe = inputs.count > 4 ? (inputs[4].first?.boolValue ?? true) : true
                let style = Navigation.Style.named(inputs[1].first?.textValue ?? "") ?? .push
                let origamiTiming = inputs[3].first?.boolValue == true
                let material = inputs.count > 5 ? (inputs[5].first?.boolValue ?? false) : false
                let imported = material || (origamiTiming && (style == .push || style == .modal || style == .replace))
                if let layer {
                    if inputs[0].contains(where: \.pulseValue) {
                        var previousPages: [LayerID] = []
                        if imported, style == .replace {
                            previousPages = Array(Set(navigation.stack.map(\.page) + navigation.transitioningPages))
                        }
                        navigation.go(to: layer, style: style, response: inputs[2].first?.numberValue ?? Navigation.defaultResponse,
                                      origamiTiming: origamiTiming, edgeSwipe: edgeSwipe, material: material,
                                      source: node.id)
                        if imported, navigation.stepTriggered(dt: dt) { stillActive = true }
                        if imported {
                            refreshNavigateOutputs(for: layer, before: index)
                            for page in previousPages where page != layer {
                                refreshNavigateOutputs(for: page, before: index)
                            }
                        }
                        stillActive = true
                    }
                    navigation.setEdgeSwipe(edgeSwipe, for: layer, from: node.id)
                }
                outputs[index] = navigateOutput(layer: layer, imported: imported)
            case .navigateBack:
                // Inputs: go, response. Outputs: can go back, arrived.
                if inputs[0].contains(where: \.pulseValue) {
                    let leaving = navigation.current
                    let imported = leaving.map(navigation.isOrigamiTimed) ?? false
                    navigation.back(response: inputs[1].first?.numberValue ?? Navigation.defaultResponse)
                    if navigation.stepTriggered(dt: dt) { stillActive = true }
                    if imported, let leaving = leaving { refreshNavigateOutputs(for: leaving, before: index) }
                    stillActive = true
                }
                var wentBack = false
                if case .wentBack = navigation.event { wentBack = true }
                outputs[index] = [[.bool(navigation.canGoBack), .pulse(wentBack)]]
            case let .textInput(layer):
                evaluateTextInput(at: index, layer: layer, inputs: inputs, keyboard: &focusedKeyboard)
            case let .swipe(layer):
                // Outputs: left, right, up, down.
                outputs[index] = rows(at: index, for: layer).enumerated().map { row, _ in
                    let swipe = arena.reading(owner: index, hit: ResolvedLayer.Hit(layer: layer, instance: row))?.swipe
                    return (0..<4).map { .pulse(swipe?.rawValue == $0) }
                }
            case let .pinch(layer):
                // Outputs: scale, rotation, pinching, velocity, center, began, ended. What
                // it measured stays after the fingers lift, and until another pinch begins.
                var rows = rows(at: index, for: layer)
                for row in rows.indices {
                    let reading = arena.reading(owner: index, hit: ResolvedLayer.Hit(layer: layer, instance: row))
                    if let reading, reading.isActive || reading.ended {
                        rows[row][0] = .number(reading.scale)
                        rows[row][1] = .number(reading.rotation)
                        rows[row][3] = .number(reading.scaleVelocity)
                        rows[row][4] = .point(reading.position)
                    }
                    rows[row][2] = .bool(reading?.isActive == true)
                    rows[row][5] = .pulse(reading?.began == true)
                    rows[row][6] = .pulse(reading?.ended == true)
                }
                outputs[index] = rows
            case let .rotation(layer):
                // Outputs: rotation, velocity, rotating, center, began, ended.
                var rows = rows(at: index, for: layer)
                for row in rows.indices {
                    let reading = arena.reading(owner: index, hit: ResolvedLayer.Hit(layer: layer, instance: row))
                    if let reading, reading.isActive || reading.ended {
                        rows[row][0] = .number(reading.rotation)
                        rows[row][1] = .number(reading.rotationVelocity)
                        rows[row][3] = .point(reading.position)
                    }
                    rows[row][2] = .bool(reading?.isActive == true)
                    rows[row][4] = .pulse(reading?.began == true)
                    rows[row][5] = .pulse(reading?.ended == true)
                }
                outputs[index] = rows
            case let .pan(layer):
                // Outputs: translation, velocity, position, panning, began, ended.
                var rows = rows(at: index, for: layer)
                for row in rows.indices {
                    let reading = arena.reading(owner: index, hit: ResolvedLayer.Hit(layer: layer, instance: row))
                    if let reading, reading.isActive || reading.ended {
                        rows[row][0] = .point(reading.translation)
                        rows[row][1] = .point(reading.velocity)
                        rows[row][2] = .point(reading.position)
                    }
                    rows[row][3] = .bool(reading?.isActive == true)
                    rows[row][4] = .pulse(reading?.began == true)
                    rows[row][5] = .pulse(reading?.ended == true)
                }
                outputs[index] = rows
            case let .tap(layer):
                // Outputs: tapped, position.
                var rows = rows(at: index, for: layer)
                for row in rows.indices {
                    let reading = arena.reading(owner: index, hit: ResolvedLayer.Hit(layer: layer, instance: row))
                    rows[row][0] = .pulse(reading?.recognized == true)
                    if let reading, reading.recognized { rows[row][1] = .point(reading.position) }
                }
                outputs[index] = rows
            case let .longPress(layer):
                // Outputs: pressing, began, ended, position.
                var rows = rows(at: index, for: layer)
                for row in rows.indices {
                    let reading = arena.reading(owner: index, hit: ResolvedLayer.Hit(layer: layer, instance: row))
                    rows[row][0] = .bool(reading?.isActive == true)
                    rows[row][1] = .pulse(reading?.began == true)
                    rows[row][2] = .pulse(reading?.ended == true)
                    if let reading, reading.isActive || reading.ended { rows[row][3] = .point(reading.position) }
                }
                outputs[index] = rows
            case let .hover(layer):
                // Outputs: hovering, position.
                var rows = rows(at: index, for: layer)
                for row in rows.indices {
                    let mine = hovered == ResolvedLayer.Hit(layer: layer, instance: row)
                    rows[row][0] = .bool(mine)
                    if mine, let hoverPoint { rows[row][1] = .point(hoverPoint) }
                }
                outputs[index] = rows
            case let .origamiHover(layer):
                let enabled = inputs[0]
                let copies = max(instanceCounts[layer] ?? 0, 1)
                let count = max(copies, enabled.count)
                if outputs[index].count != count {
                    outputs[index] = Array(repeating: [.bool(false), .point(.zero)], count: count)
                }
                for row in 0..<count {
                    let position = origamiHoverPosition(layer, copies: copies, row: row, enabled: enabled)
                    outputs[index][row][0] = .bool(position != nil)
                    outputs[index][row][1] = .point(position ?? .zero)
                }
            case .origamiMouse:
                // Outputs: left, right, middle, position, scroll velocity. One button at a
                // time, as Origami reads only the first press its viewer sends.
                let button = mouseButtons.first
                let point = arena.fingersDown.first?.current ?? mousePoint ?? hoverPoint
                outputs[index] = [[
                    .bool(button == .left), .bool(button == .right), .bool(button == .middle),
                    .point(point.map { $0 - origamiPointerOrigin } ?? .zero), .point(scrollDelta),
                ]]
                // The frame after a scroll reads zero again.
                if scrollDelta != .zero { stillActive = true }
            case .origamiSingleTouch:
                let touch = arena.fingersDown.first
                outputs[index][0][0] = .bool(touch != nil)
                outputs[index][0][1] = .point(touch.map { $0.current - origamiPointerOrigin } ?? .zero)
            case .origamiTwoFinger:
                outputs[index] = [[
                    .bool(twoFinger.active),
                    .number(twoFinger.currentScale.clampedFinite),
                    .number(twoFinger.currentRotation.clampedFinite),
                    .number(twoFinger.currentX.clampedFinite),
                    .number(twoFinger.currentY.clampedFinite),
                ]]
            case let .device(definition, keys):
                if hardwareRequests.count < 16, let request = HardwareRequest.make(kind: node.kind, inputs: inputs) {
                    hardwareRequests[node.id] = request
                }
                let hardware = HardwareRequest.isHardware(kind: node.kind)
                // Requests for effects run like any patch: when an input changes.
                if lastInputs[index] != inputs {
                    evaluate(definition, at: index, inputs: inputs, dt: dt)
                }
                var row = outputs[index].first ?? node.ports.outputs.map(\.defaultValue)
                for (slot, key) in keys.enumerated() where slot < row.count {
                    let port = node.ports.outputs[slot]
                    let resolvedKey = hardware ? HardwareRequest.key(node.id, key) : key
                    if hardware && (hardwareRequests[node.id] == nil || hardwareRequests[node.id] != previousHardwareRequests[node.id]) {
                        row[slot] = port.defaultValue
                    } else if port.type == .pulse {
                        row[slot] = .pulse(deviceEvents.contains(resolvedKey))
                    } else if let value = device[resolvedKey]?.coerced(to: port.type) {
                        row[slot] = value
                    } else if resolvedKey == "keyboard.type" {
                        row[slot] = keyboardStatus?.type ?? port.defaultValue
                    } else if resolvedKey == "keyboard.appearance" {
                        row[slot] = keyboardStatus?.appearance ?? port.defaultValue
                    } else {
                        row[slot] = port.defaultValue
                    }
                }
                outputs[index] = [row]
            case .photoLibrary:
                if inputs[0].contains(where: \.pulseValue), photoRequests[node.id] == nil {
                    let request = UUID()
                    photoRequests[node.id] = request
                    photoOptions[request] = PhotoOptions(multiple: inputs[3].first?.boolValue ?? false,
                        previewImages: inputs[4].first?.arrayValue.compactMap { value in
                            if case let .text(name) = value { return name }
                            return nil
                        } ?? [])
                    if inputs[1].first?.textValue == "iOS Sheet", let previewPhotoSheet {
                        previewPhotoSheet(request, inputs[2].first?.boolValue ?? false)
                    } else if let pickPhoto {
                        pickPhoto(request)
                    } else {
                        finishPickingPhotos(request, names: [])
                    }
                }
                if let names = pickedPhotos.removeValue(forKey: node.id), let first = names.first {
                    outputs[index][0] = [.text(first), .pulse(true), .array(names.map(Value.text))]
                }
            case .network:
                let single = zip(inputs, node.ports.inputs).map { $0.first ?? $1.defaultValue }
                if evaluateNetwork(at: index, inputs: single) { stillActive = true }
            case .webSocket:
                if evaluateWebSocket(inputs, node.ports.inputs, rows: &outputs[index], states: &states[index]) { stillActive = true }
            case let .ai(task):
                // Lifted over loops like any patch: one request, state and row of outputs per
                // index, so each card of a repeated list asks for its own. The longest loop
                // sets the count and shorter ones repeat; an empty one reads as the port's
                // default rather than emptying the patch, as before loops were lifted here.
                let count = max(1, inputs.map(\.count).max() ?? 1)
                var rows = outputs[index]
                var rowStates = states[index]
                // Rows that came or went change what readers see, as a changed value does.
                if rows.count != count { stillActive = true }
                func stop(_ state: AIState) {
                    for id in state.waitingOn {
                        guard let task = openAIRequests.removeValue(forKey: id) else { continue }
                        aiUpdates[id] = nil
                        aiHandler?(AIRequest(id: id, task: task, phase: .cancel, model: ""))
                    }
                }
                // A row that left the loop stops what it asked for. Rows go by place, as for
                // every patch: one taken from the middle of a list shifts those after it, and
                // the last row is the one that goes.
                if rowStates.count > count {
                    for gone in rowStates[count...] { if let gone = gone as? AIState { stop(gone) } }
                }
                // An input that just became an empty loop (the list emptied) is the last row
                // leaving too: what it asked for stops and it starts over. One that stays empty
                // reads as its default, and the patch still sends.
                let emptied = count == 1 && inputs.contains(where: \.isEmpty)
                if emptied, var first = rowStates.first as? AIState, !first.emptied {
                    stop(first)
                    first = AIState()
                    first.emptied = true
                    rowStates[0] = first
                    if !rows.isEmpty { rows[0] = node.ports.outputs.map(\.defaultValue) }
                    stillActive = true
                } else if !emptied, var first = rowStates.first as? AIState, first.emptied {
                    first.emptied = false
                    rowStates[0] = first
                }
                // One press sends at most `AIRequest.mostSentAtOnce` requests to a cloud model:
                // a loop of three hundred must not spend the person's credit three hundred
                // times on one tap. Apple's models cost nothing and are not counted.
                var sentToCloud = 0
                let defaults = node.ports.outputs.map(\.defaultValue)
                rows.removeLast(max(rows.count - count, 0))
                rowStates.removeLast(max(rowStates.count - count, 0))
                while rows.count < count { rows.append(defaults) }
                while rowStates.count < count { rowStates.append(nil) }
                for item in 0..<count {
                    // A pulse that is itself a loop (a repeated button's tap) is one row's
                    // own: rows past its end are not pressed, rather than repeating another
                    // row's press and sending a request nobody asked for. One pulse still
                    // reaches every row.
                    let single = zip(inputs, node.ports.inputs).map { values, port in
                        if values.isEmpty { return port.defaultValue }
                        if port.type == .pulse, values.count > 1, item >= values.count { return .pulse(false) }
                        return values[item % values.count]
                    }
                    // A patch whose input is empty from the start has had no list emptied.
                    var state = rowStates[item] as? AIState ?? AIState(emptied: emptied)
                    var row = rows[item]
                    let before = row
                    let waitedOn = state.waitingOn
                    evaluateAI(task, state: &state, inputs: single, row: &row, updates: { id in
                        self.aiUpdates.removeValue(forKey: id) ?? []
                    }, send: { request in
                        if request.phase == .cancel {
                            self.openAIRequests[request.id] = nil
                            self.aiUpdates[request.id] = nil
                        } else {
                            self.openAIRequests[request.id] = request.task
                        }
                        // A recording is counted when it starts: each one let go is sent to
                        // the cloud to be heard, and one never started sends nothing.
                        if request.phase == .send || request.phase == .startRecording, request.provider.needsKey {
                            sentToCloud += 1
                            if sentToCloud > AIRequest.mostSentAtOnce {
                                self.aiUpdates[request.id, default: []].append(.failed(AIRequest.tooManyAtOnce))
                                return
                            }
                        }
                        if let handler = self.aiHandler {
                            handler(request)
                        } else if request.phase == .send || request.phase == .startRecording {
                            self.aiUpdates[request.id, default: []].append(.failed("This player cannot use AI."))
                        }
                    })
                    // A request the patch no longer waits on is forgotten: what comes for it is ignored.
                    for id in waitedOn.subtracting(state.waitingOn) {
                        openAIRequests[id] = nil
                        aiUpdates[id] = nil
                    }
                    rows[item] = row
                    rowStates[item] = state
                    // An answer queued for this row, or one that changed what it shows, is
                    // seen on the next frame.
                    if row != before || state.waitingOn.contains(where: { aiUpdates[$0] != nil }) { stillActive = true }
                }
                outputs[index] = rows
                states[index] = rowStates
            case let .receive(broadcaster):
                // Port order of Broadcast is name, value. A broadcast loop arrives as a loop.
                if let broadcaster, let sent = lastInputs[broadcaster], sent.count > 1 {
                    outputs[index] = sent[1].map { [$0] }
                }
            case .keyboard:
                let key = (inputs.first?.first?.textValue ?? "").lowercased()
                outputs[index][0][0] = .bool(keysDown.contains(key))
                outputs[index][0][1] = .pulse(keysPressed.contains(key))
            case let .patch(definition):
                if node.kind == "origamiConvertPosition" {
                    outputs[index] = spatialConversionRows(inputs, firstFrame: frameCount == 1)
                    // The first frame has no laid-out tree, so the next frame is asked for.
                    wantsFrame[index] = frameCount == 1
                    break
                }
                if node.kind == "origamiImageInfo" {
                    outputs[index] = StandardPatches.origamiImageInfoRows(inputs, host: pictureMetadata)
                    break
                }
                // A pulse that arrives two frames running is two pulses, though the inputs
                // look the same as last frame: two taps a frame apart count twice.
                let pulsed = inputs.contains { $0.contains(where: \.pulseValue) }
                if wantsFrame[index] || pulsed || lastInputs[index] != inputs || scriptReplies[node.id] != nil {
                    evaluate(definition, at: index, inputs: inputs, dt: dt)
                }
                if node.kind == PatchKind.button, pressedControls.remove(node.id) != nil {
                    for row in outputs[index].indices where !outputs[index][row].isEmpty { outputs[index][row][0] = .pulse(true) }
                }
                if let layer = node.repeatsLayer {
                    let count = outputs[index].count
                    let known = repeats[layer]
                    repeats[layer] = (known == 0 || count == 0) ? 0 : max(known ?? 1, count)
                }
            case .unknown:
                break
            }

            lastInputs[index] = inputs
            if wantsFrame[index] { stillActive = true }
            if outputs[index].contains(where: { row in node.pulseOutputs.contains { row[$0].pulseValue } }) {
                stillActive = true
            }
        }

        if arena.needsFrames { stillActive = true }
        if usesTwoFinger, twoFinger.active { stillActive = true }
        if !keysPressed.isEmpty { stillActive = true }
        if !deviceEvents.isEmpty { stillActive = true }

        // A text field shows what was typed in it, unless a cable drives its text. This is
        // put on the resolved tree, not fed in as a loop, so it never decides how many
        // times a repeated field appears.
        for (layer, ports) in drivenByInstance { driven[layer, default: [:]].merge(ports) { _, outer in outer } }
        // Place screens before applying cables so a cable on a screen still wins.
        if navigation.hasPages, !showsEveryScreen {
            if navigation.endTick(dt: dt) { stillActive = true }
            let device = resolved.size
            for page in navigation.pages {
                let placement = navigation.placement(of: page, in: device)
                if !placement.visible {
                    overrides[page, default: [:]][.visible] = [.bool(false)]
                    continue
                }
                if placement.offset != .zero { overrides[page, default: [:]][.position] = [.point(placement.offset)] }
                if placement.opacity != 1 { overrides[page, default: [:]][.opacity] = [.number(placement.opacity)] }
            }
        }
        for (layer, ports) in driven { apply(ports, to: layer, in: &overrides) }
        var tree = ResolvedLayer(expanded.screen, loops: overrides, repeats: repeats)
        if navigation.hasPages, !showsEveryScreen {
            // Presentation order can differ from the layer list after a second push.
            let drawn = navigation.drawnStack
            for entry in drawn.dropFirst() { tree.bringPageToFront(entry.page) }
            if let front = navigation.front { tree.bringPageToFront(front) }
            // A sheet and any screens pushed over it cover the tab bar too.
            var covering = navigation.pages.filter(navigation.coversEverything)
            if let sheet = drawn.firstIndex(where: { $0.style == .modal }) {
                for entry in drawn[sheet...].dropFirst() where entry.style != .modal {
                    covering.append(entry.page)
                }
            }
            if !covering.isEmpty { tree.liftToTop(covering) }
            // An imported ios.Screen draws its own Push backdrop and edge shadow, which
            // follow its spring's Progress and which way it is going.
            for index in tree.children.indices where tree.children[index].isPage {
                guard let push = navigation.importedPush(of: tree.children[index].id) else { continue }
                tree.children[index].importedPush = ImportedPush(progress: push.progress, presenting: push.presenting)
            }
        }
        if !fieldText.isEmpty { tree.setTyped(fieldText) }
        if !contentOffsets.isEmpty { tree.setContentOffsets(contentOffsets) }
        if hasShaders {
            var inputs: [LayerID: [String: [Value]]] = [:]
            var code: [LayerID: [Value]] = [:]
            for (layer, ports) in driven {
                for (id, loop) in ports {
                    if let name = ShaderUse.inputName(port: id) { inputs[layer, default: [:]][name] = loop }
                    if id == ShaderUse.codePort { code[layer] = loop }
                }
            }
            // A shader that reads the time is drawn every frame.
            if tree.setShaderInputs(inputs, code: code, time: time) { stillActive = true }
        }
        if hasCustomViews {
            var inputs: [LayerID: [String: [Value]]] = [:]
            for (layer, ports) in driven {
                for (id, loop) in ports {
                    if let name = CustomViewUse.inputName(port: id) { inputs[layer, default: [:]][name] = loop }
                }
            }
            tree.setCustomInputs(inputs)
        }
        if hasScenes {
            let inputs = driven.mapValues { ports in ports.filter { SceneUse.key(port: $0.key) != nil } }
            tree.setSceneInputs(inputs.filter { !$0.value.isEmpty })
        }
        let previousHoverView = stillActive ? nil : sceneHovered.flatMap { resolved.sceneView($0) }
        resolved = tree.laidOut()
        // Morph blends the two screens view by view, from where layout put each.
        if let move = navigation.move, move.style == .morph, navigation.hasPages, !showsEveryScreen {
            resolved.morph(over: move.over, under: move.under, shown: move.shown)
        }
        // A view an extension draws is drawn once its size is known. One that draws
        // every frame keeps the prototype running.
        if hasCustomViews, painter.paint(&resolved, registry: registry, time: time) { stillActive = true }
        // A playing video moves on; a paused one costs nothing.
        if hasVideos, advanceVideos(dt: dt) { stillActive = true }
        if let focus, !resolved.markEditing(focus) {
            // The field went away.
            self.focus = nil
        }
        // Keyboard Info can precede any field in the graph. Publish the final responder’s
        // settings together for the next frame, including a dismissal or a removed field.
        if focusedKeyboard?.field != focus { focusedKeyboard = nil }
        if keyboardStatus != focusedKeyboard {
            keyboardStatus = focusedKeyboard
            stillActive = true
        }
        // The tree is final for this frame: scroll views are found in it again when asked.
        shownScrollViews = nil
        // Only attached readers need another tick. A missing layer still has one idle row.
        if !instanceReaders.isEmpty {
            let counts = resolved.instanceCounts()
            if !stillActive {
                stillActive = instanceReaders.contains { max(counts[$0] ?? 0, 1) != max(instanceCounts[$0] ?? 0, 1) }
            }
            instanceCounts = counts
        }
        if !sceneFrames.isEmpty { sceneFrames.removeAll(keepingCapacity: true) }
        // Like frame outputs, scene queries read the last displayed pose. A
        // camera or object cable may have changed it on this final tick.
        if !stillActive, let hoverPoint, !sceneHoverLayers.isEmpty || !origamiHoverReaders.isEmpty {
            let hits = resolved.hits(at: hoverPoint)
            if !sceneHoverLayers.isEmpty {
                let next = hits.first { sceneHoverLayers.contains($0.layer) }
                if next != sceneHovered {
                    stillActive = true
                } else if let next, let before = previousHoverView, let after = resolved.sceneView(next) {
                    // Reuse the next tick's shared pick instead of tracing the mesh twice.
                    stillActive = before.local != after.local || before.layer.size != after.layer.size
                        || before.layer.scene != after.layer.scene
                }
            }
            // A single layout change can move a view under a stationary pointer.
            // Wake only for a change an enabled row will actually report.
            if !stillActive, !origamiHoverReaders.isEmpty {
                origamiHoverHits.removeAll(keepingCapacity: true)
                origamiHoverHits.formUnion(hits)
                for (index, layer) in origamiHoverReaders {
                    guard let enabled = lastInputs[index]?.first else { continue }
                    let copies = max(instanceCounts[layer] ?? 0, 1)
                    stillActive = outputs[index].indices.contains { row in
                        let position = origamiHoverPosition(layer, copies: copies, row: row, enabled: enabled)
                        return outputs[index][row][0] != .bool(position != nil) || outputs[index][row][1] != .point(position ?? .zero)
                    }
                    if stillActive { break }
                }
            }
        }
        for (index, node) in nodes.enumerated() where !stillActive {
            if case let .sceneRead(layer) = node.role, let inputs = lastInputs[index],
               sceneRows(index, layer, inputs) != outputs[index] { stillActive = true }
        }
        for (index, node) in nodes.enumerated() where !stillActive && node.kind == "origamiConvertPosition" {
            if let inputs = lastInputs[index], spatialConversionRows(inputs) != outputs[index] { stillActive = true }
        }
        // Video Time patches report where each video was at the end of this frame.
        for (index, node) in nodes.enumerated() where !stillActive {
            if case let .videoTime(layer) = node.role, videoRows(of: layer, asking: frameCount + 1) != outputs[index] { stillActive = true }
        }
        // View Size patches and views' frame outputs report this frame's layout on the next
        // one. Only a frame that changed asks for that frame, so a still prototype idles.
        if !framedLayers.isEmpty {
            laidOut = frames(in: resolved)
            for (index, node) in nodes.enumerated() where !stillActive {
                switch node.role {
                case let .layerSize(layer):
                    if sizeRows(of: layer) != outputs[index] { stillActive = true }
                case let .origamiLayerInfo(layer):
                    if frameCount == 1 || layerInfoRows(of: layer, firstFrame: false) != outputs[index] {
                        stillActive = true
                    }
                case let .view(layer, _, _):
                    if let slot = node.frameSlot, frameRows(at: index, slot: slot, of: layer) != outputs[index] { stillActive = true }
                default:
                    break
                }
            }
        }
        // A request answered at once, as when there is nobody to make it, is handed over
        // on the next frame.
        if responses.keys.contains(where: { scriptRequests[$0] != nil }) { stillActive = true }
        // A field a Clear emptied gives its empty Text on the next frame.
        if !fieldsCleared.isEmpty { stillActive = true }
        needsFrame = stillActive
        return stillActive
    }

    /// Turns what arrived on a view patch's inputs into property loops. A property input is
    /// taken as it is. The four numbers are put together with the other half of the
    /// position or size, which is the cabled `position`/`size` if there is one and the
    /// stored value otherwise: the longest loop sets how many, shorter ones repeat, and an
    /// empty one leaves none.
    private func apply(_ ports: [String: [Value]], to layer: LayerID, in overrides: inout [LayerID: [LayerProperty: [Value]]]) {
        var result = overrides[layer] ?? [:]
        for (id, loop) in ports {
            if let input = ViewInput(id: id), input.part == nil { result[input.property] = loop }
        }
        for (first, second) in [(ViewInput.Part.x, ViewInput.Part.y), (.width, .height)] {
            let parts = [first, second].compactMap { part in ports[part.rawValue].map { (ViewInput(part), $0) } }
            guard !parts.isEmpty else { continue }
            let property = first.property
            let stored = layersByID[layer]?.value(property) ?? property.defaultValue(for: .view)
            let whole = result[property] ?? [stored]
            let counts = parts.map(\.1.count) + [whole.count]
            guard !counts.contains(0) else {
                result[property] = []
                continue
            }
            result[property] = (0..<(counts.max() ?? 1)).map { index in
                parts.reduce(whole[index % whole.count]) { value, part in
                    part.0.setting(part.1[index % part.1.count], in: value)
                }
            }
        }
        overrides[layer] = result
    }

    /// The frames of the layers something reads, in one walk of the laid-out tree.
    private func frames(in tree: ResolvedLayer) -> [LayerID: [LaidOutFrame]] {
        guard !framedLayers.isEmpty else { return [:] }
        var found: [LayerID: [(copy: Int, frame: LaidOutFrame)]] = [:]
        // Not a number would never equal last frame's and keep the prototype awake.
        func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
        func walk(_ node: ResolvedLayer, inLayout: Bool) {
            if framedLayers.contains(node.id) {
                let position = node.position
                let size = node.size
                let layerPosition = inLayout ? node.origin : position
                let layerAnchor = inLayout ? Point2.zero : node.anchor
                found[node.id, default: []].append((node.instance, LaidOutFrame(
                    x: finite(position.x), y: finite(position.y), width: finite(size.width), height: finite(size.height),
                    layerX: finite(layerPosition.x), layerY: finite(layerPosition.y),
                    anchorX: finite(layerAnchor.x), anchorY: finite(layerAnchor.y),
                    scale: finite(node.scale), enabled: true
                )))
            }
            guard !node.children.isEmpty else { return }
            let arranges = node.arrangesChildren
            for child in node.children {
                walk(child, inLayout: arranges && child.takesPartInLayout)
            }
        }
        walk(tree, inLayout: false)
        // Row k is copy k: a copy left out (`visible` off) gives a row of zeros, so the
        // rows after it stay with their own copies.
        return found.mapValues { copies in
            let indices = copies.map(\.copy)
            guard Set(indices).count == indices.count, let last = indices.max(), last < 10_000 else { return copies.map(\.frame) }
            var rows = [LaidOutFrame](repeating: LaidOutFrame(), count: last + 1)
            for copy in copies { rows[copy.copy] = copy.frame }
            return rows
        }
    }

    /// A layer's frames in the last layout: one per repetition, and one of zeros when it
    /// is not there.
    private func laidOutFrames(of layer: LayerID) -> [LaidOutFrame] {
        let frames = laidOut[layer] ?? []
        return frames.isEmpty ? [LaidOutFrame()] : frames
    }

    /// Output rows of a Layer Size patch: one per repetition of the layer.
    private func sizeRows(of layer: LayerID) -> [[Value]] {
        laidOutFrames(of: layer).map { frame in
            [.size(Size2(width: frame.width, height: frame.height)), .number(frame.width), .number(frame.height)]
        }
    }

    /// Output rows of an imported Origami Layer Info patch: one per repetition of the
    /// layer. Layers are a frame behind, so the first frame reports the defaults, as does
    /// a copy that was not in the last layout.
    private func layerInfoRows(of layer: LayerID, firstFrame: Bool) -> [[Value]] {
        let frames = laidOutFrames(of: layer)
        if firstFrame {
            return frames.map { _ in
                [.bool(false), .point(.zero), .size(.zero), OrigamiLayerScale.fallback, .point(.zero)]
            }
        }
        return frames.map { frame in
            [.bool(frame.enabled),
             .point(Point2(x: frame.layerX, y: frame.layerY)),
             .size(Size2(width: frame.width, height: frame.height)),
             frame.enabled ? OrigamiLayerScale.drawn(frame.scale) : OrigamiLayerScale.fallback,
             .point(Point2(x: frame.anchorX, y: frame.anchorY))]
        }
    }

    /// Output rows of a view's patch with its frame outputs filled in: one per repetition
    /// of the view, each keeping the other outputs (a scroll view's offset) of its own row.
    private func frameRows(at index: Int, slot: Int, of layer: LayerID) -> [[Value]] {
        let rows = outputs[index]
        let ports = nodes[index].ports.outputs
        guard slot + 3 < (rows.first?.count ?? ports.count) else { return rows }
        return laidOutFrames(of: layer).enumerated().map { copy, frame in
            var row = copy < rows.count ? rows[copy] : ports.map(\.defaultValue)
            row[slot] = .number(frame.x)
            row[slot + 1] = .number(frame.y)
            row[slot + 2] = .number(frame.width)
            row[slot + 3] = .number(frame.height)
            return row
        }
    }

    /// Moves every video's playhead on by `dt` and puts it on the resolved tree: a change
    /// to `time` jumps there, a playing video advances at its rate, and at an end it starts
    /// over or stops. Returns whether any is moving or just reached an end.
    /// The fastest a video plays, either way.
    public static let maxVideoRate = 16.0

    private func advanceVideos(dt: Double) -> Bool {
        func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
        var moving = false
        resolved.eachVideo { node in
            let hit = ResolvedLayer.Hit(layer: node.id, instance: node.instance)
            let source = node.value(.video).textValue
            let asked = finite(node.value(.time).numberValue)
            // As fast as a player goes (`VideoPlayer.maxRate`), so the playhead here keeps
            // with the picture, and a far rate does not overflow the time.
            let rate = Runtime.videoRate(node.value(.playbackRate).numberValue)
            let playing = node.value(.playing).boolValue && !source.isEmpty
                && !ResolvedLayer.isCameraFrame(source) && !unplayableVideos.contains(source)
            let scrubbing: Bool
            switch videoDrivers[node.id] {
            case let .clock(index, pulse):
                // Imported synchronous Origami video: its Video Clock already moved the time
                // this frame, as Origami's engine does, and its Playing says whether it plays.
                // Its Ended pulse (this frame's, cleared at its next turn) is when it reached an end.
                let isPlaying = playing && rate != 0
                let rows = outputs[index]
                let ended = !rows.isEmpty && rows[node.instance % rows.count][pulse].pulseValue
                var state = videos[hit] ?? VideoState(time: asked, asked: asked)
                state.time = asked
                state.asked = asked
                state.wasPlaying = isPlaying
                if ended { state.endedFrame = frameCount }
                videos[hit] = state
                node.playhead = Playhead(time: asked, isPlaying: isPlaying)
                if isPlaying || ended { moving = true }
                return
            case let .scrub(index, active):
                let rows = outputs[index]
                scrubbing = !rows.isEmpty && rows[node.instance % rows.count][active].boolValue
            case nil:
                scrubbing = false
            }
            let duration = videoDurations[source]
            var state = videos[hit] ?? VideoState(time: asked, asked: asked)
            // A scrub can seek back to the same target after the player has moved on.
            if scrubbing || asked != state.asked {
                state.time = asked
                state.asked = asked
                state.stopped = false
            } else if playing, !state.wasPlaying, state.stopped {
                // Played again after it stopped at an end: from the other end, as a player does.
                state.time = rate < 0 ? (duration ?? 0) : 0
                state.stopped = false
            }
            if playing, state.stopped, let duration {
                // Stopped at an end, and now looping or headed the other way: it plays on.
                let away = rate > 0 ? state.time < duration : rate < 0 ? state.time > 0 : false
                if node.value(.loops).boolValue || away { state.stopped = false }
            }
            let advancing = playing && !scrubbing && !state.stopped && rate != 0
            if advancing { state.time += dt * rate }
            // A time that is not a number cannot be wrapped round the duration.
            if !state.time.isFinite { state.time = state.time.clampedFinite }
            var ended = false
            if let duration {
                let loops = node.value(.loops).boolValue
                if state.time >= duration {
                    if advancing, rate > 0, loops {
                        state.time = state.time.truncatingRemainder(dividingBy: duration)
                        ended = true
                    } else {
                        if advancing, rate > 0 {
                            ended = true
                            state.stopped = true
                        }
                        state.time = duration
                    }
                } else if state.time < 0 {
                    if advancing, rate < 0, loops {
                        state.time = duration + state.time.truncatingRemainder(dividingBy: duration)
                        ended = true
                    } else {
                        if advancing, rate < 0 {
                            ended = true
                            state.stopped = true
                        }
                        state.time = 0
                    }
                }
            } else {
                state.time = max(state.time, 0)
            }
            if ended { state.endedFrame = frameCount }
            state.wasPlaying = playing && !scrubbing
            let isPlaying = state.wasPlaying && !state.stopped && rate != 0
            videos[hit] = state
            node.playhead = Playhead(time: state.time, isPlaying: isPlaying)
            if isPlaying || ended { moving = true }
        }
        return moving
    }

    /// Output rows of a Video Time patch, one per repetition of the video, for the patch's
    /// turn in frame `frame`: where the playhead was when the frame before it ended.
    private func videoRows(of layer: LayerID, asking frame: Int) -> [[Value]] {
        var rows: [[Value]] = []
        func walk(_ node: ResolvedLayer) {
            if node.id == layer {
                let source = node.value(.video).textValue
                let duration = node.kind.hasPlayhead ? videoDurations[source] ?? 0 : 0
                let size: Size2
                if !node.kind.hasPlayhead {
                    size = .zero
                } else if node.origamiTransform, ResolvedLayer.isCameraFrame(source) {
                    size = origamiStreamSize(source, playing: node.value(.playing).boolValue)
                } else {
                    size = videoSizes[source] ?? .zero
                }
                let time = node.playhead?.time ?? 0
                let ended = videos[ResolvedLayer.Hit(layer: layer, instance: node.instance)]?.endedFrame == frame - 1
                rows.append([
                    .number(time), .number(duration), .number(duration > 0 ? min(max(time / duration, 0), 1) : 0),
                    .bool(node.playhead?.isPlaying ?? false), .pulse(ended), .size(size),
                ])
            }
            node.children.forEach(walk)
        }
        walk(resolved)
        if rows.isEmpty { rows = [[.number(0), .number(0), .number(0), .bool(false), .pulse(false), .size(.zero)]] }
        return rows
    }

    /// The Natural Size an imported Origami Video File layer showing a camera stream reports,
    /// as Origami's renderer does (`-[DRVideoLayer updateForStream:streamController:freeze:scale:]`
    /// in Apps/Diamond/Renderer/Renderer/CoreAnimation/DRVideoLayer.mm, read back through
    /// `_extractLayerOutputs` in xplat/diamond/Engine/Engine/builtins/video_patches.cpp): the
    /// pixel size of the stream's latest frame while the layer plays (its Play input is
    /// `VideoSettings.playing`), and 1920 × 1080 while it is paused, for a placeholder stream
    /// and before a frame arrives.
    private func origamiStreamSize(_ source: String, playing: Bool) -> Size2 {
        guard playing, !OrigamiCameraStream.isPlaceholder(source) else { return OrigamiCameraStream.defaultSize }
        var frame = source
        // A live feed names a new frame each time one arrives; the layer draws the latest.
        if source.hasPrefix("capture:stream:"), let latest = device["camera.stream"]?.textValue, !latest.isEmpty {
            frame = latest
        }
        return pictureMetadata?(frame)?.size ?? OrigamiCameraStream.defaultSize
    }

    /// Per input port, every value arriving on it this frame: one for a literal or a plain
    /// cable, one per index for a loop.
    private func gatherInputs(for node: CompiledNode) -> [[Value]] {
        var values: [[Value]] = []
        values.reserveCapacity(node.sources.count)
        for (slot, source) in node.sources.enumerated() {
            let port = node.ports.inputs[slot]
            switch source {
            case .literal:
                values.append(node.literals[slot] ?? [])
            case let .cable(sourceNode, output):
                values.append(outputs[sourceNode].map { $0[output].coerced(to: port.type) ?? port.defaultValue })
            }
        }
        return values
    }

    private func spatialConversionRows(_ inputs: [[Value]], firstFrame: Bool = false) -> [[Value]] {
        OrigamiSpatialConversion.rows(inputs, in: resolved, firstFrame: firstFrame)
    }

    private func evaluate(_ definition: PatchDefinition, at index: Int, inputs: [[Value]], dt: Double) {
        let valueType = nodes[index].valueType

        if let evaluateLoop = definition.evaluateLoop {
            var context = LoopContext(
                inputs: inputs, outputs: outputs[index], state: states[index].first ?? nil,
                dt: dt, time: time, valueType: valueType
            )
            // A patch that sees its whole loop makes its requests once, as row 0.
            let node = nodes[index].id
            context.replies = (scriptReplies.removeValue(forKey: node) ?? []).map(\.reply)
            evaluateLoop(&context)
            for asked in context.requests { send(asked, for: definition, node: node, row: 0) }
            let defaults = nodes[index].ports.outputs.map(\.defaultValue)
            outputs[index] = context.outputs.map { Self.fitted($0, to: defaults) }
            states[index] = [context.state]
            wantsFrame[index] = context.wantsNextFrame
            return
        }

        // Loop lifting: the patch runs once per index with that index's inputs, outputs, and
        // state. The longest loop sets the count; shorter ones repeat; an empty one empties it.
        let count = inputs.contains(where: \.isEmpty) ? 0 : (inputs.map(\.count).max() ?? 1)
        var rows = outputs[index]
        var rowStates = states[index]
        let defaults = nodes[index].ports.outputs.map(\.defaultValue)
        rows.removeLast(max(rows.count - count, 0))
        rowStates.removeLast(max(rowStates.count - count, 0))
        while rows.count < count { rows.append(defaults) }
        while rowStates.count < count { rowStates.append(nil) }

        // An item that left a loop takes its script with it, and what that was waiting for.
        let node = nodes[index].id
        let arrived = scriptReplies.removeValue(forKey: node) ?? []
        if scriptRequests.contains(where: { $0.value.node == node && $0.value.row >= count }) {
            forgetScriptRequests { $0.node == node && $0.row >= count }
        }

        var wants = false
        for row in 0..<count {
            var context = EvalContext(
                inputs: inputs.map { $0[row % $0.count] },
                outputs: rows[row],
                state: rowStates[row],
                dt: dt,
                time: time,
                valueType: valueType
            )
            context.script = nodes[index].script
            context.replies = arrived.filter { $0.row == row }.map(\.reply)
            definition.evaluate(&context)
            effects.append(contentsOf: context.effects)
            for asked in context.requests { send(asked, for: definition, node: node, row: row) }
            // A patch hands back one value per output it was compiled with, whatever it did
            // (a script can declare other outputs on another run): every reader indexes them.
            rows[row] = Self.fitted(context.outputs, to: defaults)
            rowStates[row] = context.state
            wants = wants || context.wantsNextFrame
        }
        outputs[index] = rows
        states[index] = rowStates
        wantsFrame[index] = wants
    }

    /// A video's playback rate as both the playhead here and the player follow it: a rate
    /// that is not a number stands still, and any other is held to ±`maxVideoRate`.
    public static func videoRate(_ asked: Double) -> Double {
        asked.isFinite ? asked.clampedFinite(-maxVideoRate...maxVideoRate) : 0
    }

    /// `row` with exactly as many values as `defaults`: the missing ones are the defaults.
    static func fitted(_ row: [Value], to defaults: [Value]) -> [Value] {
        guard row.count != defaults.count else { return row }
        return defaults.indices.map { $0 < row.count ? row[$0] : defaults[$0] }
    }

    /// Hands a patch's request to the host, remembering whose it is for the answer.
    private func send(_ asked: ScriptRequest, for definition: PatchDefinition, node: NodeID, row: Int) {
        var request = NetworkRequest(
            url: asked.url, method: asked.method, body: asked.body, headers: asked.headers,
            origin: definition.origin?.id, timeout: asked.timeout
        )
        // Only a built-in patch names a service; a script's request never does.
        if definition.origin == nil { request.service = asked.service }
        openRequests.insert(request.id)
        scriptRequests[request.id] = (node, row, asked.token)
        if let requestHandler {
            requestHandler(request)
        } else {
            responses[request.id] = NetworkResponse(status: 0, error: "This player cannot make network requests.")
        }
    }

    /// The output rows of a patch attached to a layer: one per repetition of the layer, and
    /// one (idle) row when a loop has removed it.
    private func rows(at index: Int, for layer: LayerID) -> [[Value]] {
        let count = max(instanceCounts[layer] ?? 0, 1)
        var rows = outputs[index]
        let defaults = nodes[index].ports.outputs.map(\.defaultValue)
        rows.removeLast(max(rows.count - count, 0))
        while rows.count < count { rows.append(defaults) }
        return rows
    }

    private func evaluateTextInput(at index: Int, layer: LayerID, inputs: [[Value]], keyboard: inout KeyboardStatus?) {
        // Imported fields append keyboard type and theme to the inputs and height to the outputs.
        var rows = rows(at: index, for: layer)
        func value(_ port: Int, _ row: Int) -> Value? {
            guard port < inputs.count, !inputs[port].isEmpty else { return nil }
            return inputs[port][row % inputs[port].count]
        }
        func pulsed(_ port: Int, _ row: Int) -> Bool { value(port, row)?.pulseValue == true }
        for row in rows.indices {
            let hit = ResolvedLayer.Hit(layer: layer, instance: row)
            if pulsed(0, row) { focus = hit }
            if pulsed(1, row), focus == hit { focus = nil }
            // Emptied by a Clear last frame: the empty Text arrives now, with its Changed.
            var changed = fieldChanged.contains(hit) || fieldsClearedBefore.contains(hit)
            let shown = text(of: hit)
            if pulsed(2, row), !shown.isEmpty {
                // The field empties now, but Text gives what was there for this one frame
                // more: a Clear that comes from the field's own Return (through a cycle, which
                // may be ordered either way) must not empty the words the same Return sends.
                // Changed comes on the next frame, with the empty Text.
                fieldText[hit] = ""
                fieldsCleared.insert(hit)
                changed = fieldChanged.contains(hit)
            }
            rows[row][0] = .text(shown)
            rows[row][1] = .bool(focus == hit)
            rows[row][2] = .pulse(changed)
            rows[row][3] = .pulse(fieldSubmitted.contains(hit))
            if rows[row].count > 4 {
                rows[row][4] = device["keyboard.height"]?.coerced(to: .number) ?? .number(0)
                if focus == hit {
                    keyboard = KeyboardStatus(field: hit, type: value(3, row) ?? .number(0),
                                              appearance: value(4, row) ?? .number(0))
                }
            }
        }
        outputs[index] = rows
    }

    private func sceneRows(_ index: Int, _ layer: LayerID, _ inputs: [[Value]]) -> [[Value]] {
        guard !inputs.contains(where: \.isEmpty) else { return [] }
        let count = max(instanceCounts[layer] ?? 0, 1)
        let defaults = nodes[index].ports.outputs.map(\.defaultValue)
        return (0..<max(count, inputs.map(\.count).max() ?? 1)).map { row in
            let key = ResolvedLayer.Hit(layer: layer, instance: row % count)
            if sceneFrames[key] == nil, let view = resolved.sceneView(key) {
                sceneFrames[key] = SpatialPatches.Frame(view.layer)
            }
            let arguments = inputs.map { $0[row % $0.count] }
            return sceneFrames[key]?.query(nodes[index].kind, arguments, heightField: sceneHeightField) ?? defaults
        }
    }

    private struct Grab: Sendable {
        let target: String
        var stored: SIMD3<Double>
        var point: SIMD3<Double>
        var drag: SceneDrag?
        var tracking = false
        var pendingModels: Set<String> = []
    }

    private func evaluateSceneDrag(_ index: Int, _ layer: LayerID, _ inputs: [[Value]]) {
        var rows = rows(at: index, for: layer)
        var memory: [(any Sendable)?] = []
        for i in rows.indices {
            let key = ResolvedLayer.Hit(layer: layer, instance: i)
            let name = inputs[0].isEmpty ? "" : inputs[0][i % inputs[0].count].textValue
            var grab = states[index].indices.contains(i) ? states[index][i] as? Grab : nil
            defer { memory.append(grab) }
            guard let view = resolved.sceneView(key), let scene = view.layer.scene,
                  let item = scene.object(name) ?? scene.object(named: name) else {
                grab = nil
                rows[i] = nodes[index].ports.outputs.map(\.defaultValue)
                continue
            }
            let base = layersByID[layer]?.scene?.object(item.id) ?? item
            let stored = SIMD3(base.number("x"), base.number("y"), base.number("z"))
            if grab?.target != item.id {
                grab = Grab(target: item.id, stored: stored, point: stored)
            }
            guard var state = grab else { continue }
            // Follow Inspector edits without resetting the drag result on untouched axes.
            if state.drag == nil {
                for axis in 0..<3 where stored[axis] != state.stored[axis] {
                    state.point[axis] = stored[axis]
                }
            }
            state.stored = stored
            let reading = arena.reading(owner: index, hit: key)
            // The arena keeps ticking while pressed. Retry a miss only when geometry
            // for this target arrives, always at the original press point.
            let arrived = state.pendingModels.contains { name in
                guard let model = sceneModels[name] else { return false }
                return model !== SceneSpace.Model.empty
            }
            if let reading, !state.tracking || (reading.isActive && arrived) {
                state.pendingModels.removeAll()
                let start = reading.position - reading.translation
                let p = CGPoint(x: start.x, y: start.y).applying(view.local)
                let children = item.shape == .group ? scene.descendants(of: item.id) : []
                if let hit = SceneSpace(scene.applyingMaterials()).pick(Point2(x: p.x, y: p.y), size: view.layer.size, models: sceneModels),
                   hit.id == item.id || children.contains(hit.id) {
                    let axis = inputs[1].isEmpty ? "Free" : inputs[1][i % inputs[1].count].textValue
                    state.drag = SceneDrag(scene: scene, object: item, mode: .move, size: view.layer.size,
                                           axis: ["X", "Y", "Z"].firstIndex(of: axis))
                } else if item.shape == .model || item.shape == .group {
                    for part in scene.objects where part.shape == .model && (part.id == item.id || children.contains(part.id)) {
                        if let file = part.modelName, sceneModels[file] === SceneSpace.Model.empty {
                            state.pendingModels.insert(file)
                        }
                    }
                }
            }
            if let reading, let drag = state.drag {
                let delta = CGSize(width: reading.translation.x, height: reading.translation.y).applying(view.local)
                let values = drag.changes(delta)
                for (axis, name) in ["x", "y", "z"].enumerated() {
                    if let value = values[name], value.isFinite { state.point[axis] = value }
                }
            }
            state.tracking = reading?.isActive == true
            let active = state.drag != nil && state.tracking
            let released = state.drag != nil && !state.tracking && reading != nil
            if !state.tracking {
                state.drag = nil
                state.pendingModels.removeAll()
            }
            rows[i] = SpatialPatches.values(state.point) + [.bool(active), .pulse(released)]
            grab = state
        }
        states[index] = memory
        outputs[index] = rows
    }

    /// Read the last displayed scene, including the camera and transforms driven
    /// by its cables. A filter is applied after occlusion, never through a wall.
    private func evaluatePick(at index: Int, layer: LayerID, targets: [Value]) {
        var rows = rows(at: index, for: layer)
        for i in rows.indices {
            rows[i][0] = .pulse(false)
            rows[i][1] = .bool(false)
            let key = ResolvedLayer.Hit(layer: layer, instance: i)
            rows[i][11] = .bool(false)
            let reading = arena.reading(owner: index, hit: key)
            guard let point = reading?.position ?? (sceneHovered == key ? hoverPoint : nil) else { continue }
            rows[i] = nodes[index].ports.outputs.map(\.defaultValue)
            // All target filters on a view share one triangle query for a pointer.
            if picks[key]?.point != point {
                picks[key] = PickSample(point: point, result: resolved.scenePick(key, at: point, models: sceneModels))
            }
            guard let (scene, hit) = picks[key]?.result,
                  let object = scene.object(hit.id) else { continue }
            let target = targets.isEmpty ? "" : targets[i % targets.count].textValue
            if !target.isEmpty {
                guard let root = scene.object(target) ?? scene.object(named: target),
                      root.id == hit.id || scene.descendants(of: root.id).contains(hit.id) else { continue }
            }
            rows[i] = [.pulse(reading?.tapped == true), .bool(reading?.isActive == true), .text(object.name), .text(hit.id),
                       .number(Double(hit.position.x)), .number(Double(hit.position.y)),
                       .number(Double(hit.position.z)), .number(Double(hit.distance)),
                       SpatialPatches.pack(.init(hit.position)), SpatialPatches.pack(.init(hit.local)),
                       SpatialPatches.pack(.init(hit.normal)), .bool(reading == nil)]
        }
        outputs[index] = rows
    }

    private func evaluateInteraction(at index: Int, layer: LayerID, enabled: [Value], origami: Bool) {
        // Outputs: down, tap, drag, position, velocity, double tap, long press; imported
        // Origami Interactions also have force. One row per repetition of the layer.
        // A layer that an empty loop has removed still reports one (idle) touch state.
        // Otherwise its own empty outputs, wired back into its properties, would keep it
        // removed for good.
        let count = max(instanceCounts[layer] ?? 0, 1)
        var rows = outputs[index]
        let defaults = nodes[index].ports.outputs.map(\.defaultValue)
        let forceSlot = origami ? nodes[index].ports.outputs.firstIndex { $0.id == "force" } : nil
        rows.removeLast(max(rows.count - count, 0))
        while rows.count < count { rows.append(defaults) }
        for row in 0..<count {
            guard !enabled.isEmpty, enabled[row % enabled.count].boolValue else {
                rows[row] = defaults
                continue
            }
            let reading = arena.reading(owner: index, hit: ResolvedLayer.Hit(layer: layer, instance: row))
            rows[row][1] = .pulse(reading?.tapped == true)
            rows[row][5] = .pulse(reading?.doubleTapped == true)
            rows[row][6] = .pulse(reading?.longPressed == true)
            if let forceSlot { rows[row][forceSlot] = .number(0) }
            // With no finger on it, it keeps what the last one left.
            guard let reading else {
                rows[row][0] = .bool(false)
                if origami { rows[row][3] = .point(.zero) }
                continue
            }
            if origami {
                // Origami measures in the layer's space when a touch arrives. Moving the
                // layer under a stationary finger doesn't change the sampled position.
                if !reading.isActive {
                    rows[row][3] = .point(.zero)
                } else if reading.receivedTouchPosition || !rows[row][0].boolValue {
                    rows[row][3] = .point(origamiPosition(reading.position, layer: layer, instance: row))
                }
                if let forceSlot { rows[row][forceSlot] = .number(reading.isActive ? 1 : 0) }
            } else {
                rows[row][3] = .point(reading.position)
            }
            rows[row][0] = .bool(reading.isActive)
            rows[row][2] = .point(reading.translation)
            rows[row][4] = .point(reading.velocity)
        }
        outputs[index] = rows
    }

    /// A touch point in the coordinates Origami's Interaction reports: from the centre of
    /// the layer's bounds, through the layers' transforms in the last displayed tree.
    private func origamiPosition(_ point: Point2, layer: LayerID, instance: Int) -> Point2 {
        let hit = ResolvedLayer.Hit(layer: layer, instance: instance)
        return OrigamiTouchLocation.location(of: point, at: hit, in: resolved)
    }

    private struct NetworkState {
        var pending: UUID?
        var started = false
    }

    /// Returns whether the outputs changed in a way later frames need to see.
    private func evaluateNetwork(at index: Int, inputs: [Value]) -> Bool {
        // Inputs: url, method, body, send, auto, headers, query.
        // Outputs: loading, response, text, done, failed, hasError, error, status, image.
        var state = states[index].first as? NetworkState ?? NetworkState()
        var row = outputs[index].first ?? nodes[index].ports.outputs.map(\.defaultValue)
        var changed = false

        let wantsSend = inputs[3].pulseValue || (!state.started && inputs[4].boolValue)
        state.started = true
        if wantsSend, !inputs[0].textValue.isEmpty {
            func text(_ slot: Int) -> String { inputs.count > slot ? inputs[slot].textValue : "" }
            let request = NetworkRequest.forPatch(
                url: text(0), method: text(1), body: text(2), headers: text(5), query: text(6)
            )
            if let superseded = state.pending {
                openRequests.remove(superseded)
                responses[superseded] = nil
            }
            openRequests.insert(request.id)
            state.pending = request.id
            row[0] = .bool(true)
            row[5] = .bool(false)
            row[6] = .text("")
            if let requestHandler {
                requestHandler(request)
            } else {
                responses[request.id] = NetworkResponse(status: 0, error: "This player cannot make network requests.")
            }
            changed = true
        }

        if let pending = state.pending, let response = responses.removeValue(forKey: pending) {
            state.pending = nil
            openRequests.remove(pending)
            row[0] = .bool(false)
            row[7] = .number(Double(response.status))
            // Bytes that are not UTF-8 still read as text, with what cannot be read marked.
            let text = String(decoding: response.body, as: UTF8.self)
            let failure = response.error ?? ((200..<300).contains(response.status) ? nil : "The server answered \(response.status).")
            if let failure {
                if row.count > 8 { row[8] = .text("") }
                row[4] = .pulse(true)
                row[5] = .bool(true)
                row[6] = .text(failure)
            } else if response.headers["content-type"]?.lowercased().hasPrefix("image/") == true {
                // A picture: the host keeps it under this name, and an Image view shows it.
                if row.count > 8 { row[8] = .text(NetworkRequest.pictureName(for: pending)) }
                row[1] = .object([:])
                row[2] = .text("")
                row[3] = .pulse(true)
            } else {
                if row.count > 8 { row[8] = .text("") }
                row[1] = Value.parseJSON(response.body) ?? .text(text)
                row[2] = .text(text)
                row[3] = .pulse(true)
            }
            changed = true
        }
        outputs[index] = [row]
        states[index] = [state]
        return changed
    }

    /// What a scroll view's patch hands `scrollStep` after its axis and bounds, in order.
    private static let scrollViewSettings: [LayerProperty] = [
        .pageSize, .scrollDeceleration, .scrollRubberBand, .scrollPageProjection,
        .scrollPagePadding, .scrollSnapResponse, .scrollSnapDamping,
        .scrollBoundaryResponse, .scrollBoundaryDamping,
        .scrollJumpOffset, .scrollJumpAnimated, .scrollJump,
    ]

    /// Runs the scrolling of each of `count` copies of a scroll view for one frame: each
    /// copy keeps its own state and output row, and follows only the finger the arena gave
    /// that copy. Rows of copies that are gone are let go, so a copy that comes back
    /// starts at rest. `step` moves one copy and gives whether it is still moving and the
    /// first outputs of its row.
    private func runScrolls(
        at index: Int, layer: LayerID, count: Int,
        _ step: (_ row: Int, _ state: inout ScrollState, _ finger: GestureArena.Reading?) -> (moving: Bool, values: [Value])
    ) {
        let owner = scrollOwners[layer] ?? index
        // The standalone Scroll's two axis offsets would overwrite a view's frame X/Y.
        let scrollSlots = nodes[index].frameSlot ?? nodes[index].ports.outputs.count
        var rowStates = states[index]
        var rows = outputs[index]
        rowStates.removeLast(max(rowStates.count - count, 0))
        rows.removeLast(max(rows.count - count, 0))
        var moving = false
        for row in 0..<count {
            var state = row < rowStates.count ? rowStates[row] as? ScrollState ?? ScrollState() : ScrollState()
            let finger = arena.reading(owner: owner, hit: ResolvedLayer.Hit(layer: layer, instance: row))
            let result = step(row, &state, finger)
            if result.moving { moving = true }
            if row < rowStates.count { rowStates[row] = state } else { rowStates.append(state) }
            if row >= rows.count { rows.append(nodes[index].ports.outputs.map(\.defaultValue)) }
            for (slot, value) in result.values.prefix(scrollSlots).enumerated() { rows[row][slot] = value }
        }
        states[index] = rowStates
        outputs[index] = rows
        wantsFrame[index] = moving
    }

    /// A copy of a scroll view that is not in the layout: it stays where it was, at rest.
    private func holdScroll(_ state: inout ScrollState) -> (moving: Bool, values: [Value]) {
        state.velocity = 0
        state.velocityX = 0
        state.velocityY = 0
        state.grab = nil
        state.jumpTarget = nil
        return (false, [.number(state.offset), .number(0), .bool(false)])
    }

    /// Keep X Offset with Progress so a later navigation pulse refreshes both in the same frame.
    private func navigateOutput(layer: LayerID?, imported: Bool) -> [[Value]] {
        guard let layer else { return [[.number(0), .pulse(false), .bool(false), .number(0)]] }
        let progress: Double
        let presented: Bool
        if imported {
            progress = navigation.importedPresence(of: layer)
            presented = navigation.presented(of: layer)
        } else {
            progress = navigation.presence(of: layer)
            presented = navigation.current == layer && navigation.move == nil
        }
        // ios.Screen's X Offset multiplies the width by Progress first, then by −0.3.
        let xOffset = imported ? -Navigation.parallax * (resolved.size.width * progress)
            : -Navigation.parallax * resolved.size.width * progress
        return [[
            .number(progress),
            .pulse(navigation.event == .arrived(layer)),
            .bool(presented),
            .number(xOffset),
        ]]
    }

    /// Rewrites a screen's Navigate outputs that already ran this frame when a later
    /// patch changed the navigation state. Only screens affected by the change are
    /// touched, and only on the frame of the change.
    private func refreshNavigateOutputs(for layer: LayerID, before index: Int) {
        guard let indices = navigateNodes[layer] else { return }
        for nodeIndex in indices where nodeIndex < index {
            guard let inputs = lastInputs[nodeIndex] else { continue }
            let style = Navigation.Style.named(inputs[1].first?.textValue ?? "") ?? .push
            let material = inputs.count > 5 ? (inputs[5].first?.boolValue ?? false) : false
            let imported = material || (inputs[3].first?.boolValue == true
                && (style == .push || style == .modal || style == .replace))
            outputs[nodeIndex] = navigateOutput(layer: layer, imported: imported)
        }
    }

    /// Scroll physics for one copy of a scroll view: follow the finger (rubber-banding past
    /// the ends), then coast with friction on release and spring back if the content was
    /// left past an end. Returns whether it is still moving and its first outputs.
    private func scrollStep(
        _ state: inout ScrollState, finger: GestureArena.Reading?, inputs: ArraySlice<Value>, dt: Double
    ) -> (moving: Bool, values: [Value]) {
        // The first four inputs also belong to the retired Scroll patch.
        func number(_ index: Int, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            guard inputs.indices.contains(index) else { return fallback }
            let value = inputs[index].numberValue
            return value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        let rawPage = number(3, 0, 0...1e9)
        let padding = number(7, 0, 0...1e9)
        let page = rawPage > 0 ? rawPage + padding : 0
        let deceleration = number(4, 0.998, 0...0.9999)
        let rubberBand = number(5, 0.55, 0...10)
        let projection = number(6, 0.18, 0...10)
        let snapResponse = number(8, 0.4, 0.02...10)
        let snapDamping = number(9, 1, 0.05...5)
        let boundaryResponse = number(10, 0.45, 0.02...10)
        let boundaryDamping = number(11, 1, 0.05...5)
        if state.pageLength != page {
            state.pageTarget = nil
            state.pageLength = page
        }
        let horizontal = inputs[0].textValue == "Horizontal"
        let boundA = inputs[1].numberValue.isFinite ? inputs[1].numberValue : 0
        let boundB = inputs[2].numberValue.isFinite ? inputs[2].numberValue : 0
        let low = min(boundA, boundB)
        let high = max(boundA, boundB)
        state.low = low
        state.high = high
        if !state.offset.isFinite { state.offset = min(max(0, low), high) }
        if !state.velocity.isFinite { state.velocity = 0 }

        func rubber(_ distance: Double) -> Double {
            guard rubberBand > 0 else { return 0 }
            return (1 - 1 / (distance / 500 * rubberBand + 1)) * 500
        }
        func banded(_ value: Double) -> Double {
            if value > high { return high + rubber(value - high) }
            if value < low { return low - rubber(low - value) }
            return value
        }

        // The finger that scrolls it, once the arena has given it the touch: how far it
        // has gone since then.
        var moving = false
        if let finger, finger.isActive {
            let travel = finger.translation
            let rawDistance = horizontal ? travel.x : travel.y
            let distance = rawDistance.isFinite ? rawDistance : 0
            // The travel is counted from where the scrolling began, so the content starts
            // from where it was.
            // A new finger stops the previous fling; only its own movement can start another.
            if finger.began { state.velocity = 0 }
            let grab = state.grab ?? state.offset
            state.grab = grab
            state.pageTarget = nil
            state.jumpTarget = nil
            state.holdOutside = false
            state.raw = (grab + distance).clampedFinite
            let next = banded(state.raw)
            if dt.isFinite, dt > 0 {
                let blended = state.velocity * 0.5 + (next - state.offset) / dt * 0.5
                state.velocity = blended.isFinite ? blended : 0
            }
            state.offset = next.isFinite ? next : state.offset
            moving = true
        } else {
            state.grab = nil
            // On transfer the next recognizer owns the fling. Undo any rubber band
            // from the frame that crossed the boundary.
            if finger?.handedOff == true {
                state.velocity = 0
                state.offset = min(max(state.offset, low), high)
            }
            if inputs.count > 14, inputs[14].pulseValue {
                let requested = number(12, 0, -1e9...1e9)
                let unbounded = inputs.count > 15 && inputs[15].boolValue
                let target = unbounded ? requested : min(max(requested, low), high)
                state.pageTarget = target
                state.holdOutside = unbounded && !inputs[13].boolValue
                if inputs[13].boolValue {
                    state.jumpTarget = target
                } else {
                    state.jumpTarget = nil
                    state.offset = target
                    state.velocity = 0
                }
            }
            if let jumpTarget = state.jumpTarget {
                let target = inputs.count > 15 && inputs[15].boolValue ? jumpTarget : min(max(jumpTarget, low), high)
                let next = Spring.step(position: state.offset, velocity: state.velocity, target: target,
                                       response: snapResponse, dampingRatio: snapDamping, dt: dt)
                state.offset = next.position
                state.velocity = next.velocity
                if abs(state.offset - target) < 0.05, abs(state.velocity) < 1 {
                    state.offset = target
                    state.velocity = 0
                    state.jumpTarget = nil
                } else {
                    moving = true
                }
            } else if state.holdOutside {
                state.velocity = 0
            } else if page > 0, !(inputs.count > 14 && inputs[14].pulseValue) {
                // Paging: pick the page the flick was heading for, once, and spring to it.
                let computed = ((state.offset + state.velocity * projection) / page).rounded() * page
                let candidate = computed.isFinite ? min(max(computed, low), high) : min(max(state.offset, low), high)
                let target = state.pageTarget.flatMap { $0.isFinite ? min(max($0, low), high) : nil } ?? candidate
                state.pageTarget = target
                let next = Spring.step(
                    position: state.offset, velocity: state.velocity, target: target,
                    response: snapResponse, dampingRatio: snapDamping, dt: dt
                )
                state.offset = next.position
                state.velocity = next.velocity
                if abs(state.offset - target) < 0.05, abs(state.velocity) < 1 {
                    state.offset = target
                    state.velocity = 0
                } else {
                    moving = true
                }
            } else if state.offset < low - 0.01 || state.offset > high + 0.01 {
                let target = min(max(state.offset, low), high)
                let next = Spring.step(
                    position: state.offset, velocity: state.velocity, target: target,
                    response: boundaryResponse, dampingRatio: boundaryDamping, dt: dt
                )
                state.offset = next.position
                state.velocity = next.velocity
                if abs(state.offset - target) < 0.05, abs(state.velocity) < 1 {
                    state.offset = target
                    state.velocity = 0
                } else {
                    moving = true
                }
            } else if abs(state.velocity) > 4 {
                let step = dt.isFinite ? max(dt, 0) : 0
                let nextVelocity = state.velocity * pow(deceleration, step * 1000)
                let nextOffset = state.offset + nextVelocity * step
                if nextVelocity.isFinite, nextOffset.isFinite {
                    state.velocity = nextVelocity
                    state.offset = nextOffset
                    moving = true
                } else {
                    state.velocity = 0
                }
            } else {
                state.velocity = 0
            }
        }

        state.origami = nil
        state.velocityX = horizontal ? state.velocity : 0
        state.velocityY = horizontal ? 0 : state.velocity
        // Only the first outputs are the scroll's: a scroll view's patch has its frame
        // outputs after them.
        return (moving, [
            .number(state.offset),
            .number(state.velocity),
            .bool(finger?.isActive == true),
            horizontal ? .number(state.offset) : .number(0),
            horizontal ? .number(0) : .number(state.offset),
        ])
    }

    /// A Scroll imported from Origami, for one copy of the layer it scrolls:
    /// `OrigamiScroll` moves the content the finger the gesture arena gave that copy, from
    /// the viewport and content sizes the importer cabled in and the settings Origami's
    /// Scroll Settings patch makes. It reports the legacy Offset on the axis the importer
    /// chose, and both axes on Offset X and Offset Y.
    private func origamiScrollStep(
        _ state: inout ScrollState, finger: GestureArena.Reading?, single: [Value], dt: Double
    ) -> (moving: Bool, values: [Value]) {
        func style(_ value: Value) -> OrigamiScroll.Style {
            OrigamiScroll.Style(rawValue: min(max(Int(value.numberValue.clampedFinite.rounded()), 0), 2)) ?? .off
        }
        func pair(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2(x.clampedFinite, y.clampedFinite) }
        let options: [String: Value]
        if case let .object(value) = single[4] { options = value } else { options = [:] }
        func size(_ key: String) -> SIMD2<Double> {
            let value = options[key]?.sizeValue ?? .zero
            return pair(value.width, value.height)
        }
        func number(_ key: String, _ fallback: Double = 0) -> Double { options[key]?.numberValue.clampedFinite ?? fallback }

        var settings = OrigamiScroll.Settings()
        settings.directionalLock = options["DirectionalLockEnabled"]?.boolValue ?? true
        settings.fastDeceleration = options["DecelerationRate"]?.numberValue == 1
        settings.animatedJumpX = number("JumpStyleX", 1) != 1
        settings.animatedJumpY = number("JumpStyleY", 1) != 1
        settings.jumpX = options["JumpX"]?.boolValue ?? false
        settings.jumpY = options["JumpY"]?.boolValue ?? false
        settings.jumpPosition = pair(number("JumpPositionX"), number("JumpPositionY"))
        settings.pageSize = size("PageSize")
        settings.pagePadding = size("PagePadding")
        settings.contentSize = size("ContentSize")
        var anchor = options["ContentAnchor"]?.pointValue ?? .zero
        var edgePadding = size("ContentPadding")
        // Per-layer geometry is kept on the Scroll itself when its Settings are shared or
        // come through another patch; the settings object remains the authored fallback.
        let localPadding = single.count > 12 ? single[12].sizeValue : .zero
        let localAnchor = single.count > 13 ? single[13].pointValue : .zero
        let local = single.count > 14 && single[14].boolValue
        if local || localPadding != .zero {
            edgePadding = pair(localPadding.width, localPadding.height)
        }
        if local || localAnchor != .zero {
            anchor = localAnchor
        }

        let xStyle = style(single[5])
        let yStyle = style(single[6])
        let horizontal = single[6].numberValue <= 0 && single[5].numberValue > 0
        let container = pair(single[7].numberValue, single[8].numberValue)
        let layerSize = pair(single[10].numberValue, single[11].numberValue)

        var physics = state.origami ?? OrigamiScroll()

        var touch: SIMD2<Double>?
        if finger?.resetScrollSamples == true { physics.clearTouchLocation() }
        if let finger, finger.isActive {
            let position = pair(finger.position.x, finger.position.y)
            touch = position
            if finger.began || !physics.hadTouch {
                let travel = pair(finger.translation.x, finger.translation.y)
                physics.touchDown(at: position - travel, origin: pair(finger.scrollOrigin.x, finger.scrollOrigin.y),
                                  current: position)
            }
        }

        let output = physics.step(OrigamiScroll.Frame(
            dt: dt, time: time, touch: touch, handedOff: finger?.handedOff == true,
            xStyle: xStyle, yStyle: yStyle,
            settings: settings,
            layerSize: layerSize,
            anchor: pair(anchor.x, anchor.y),
            edgePadding: edgePadding,
            container: container))

        // Pending frames count toward release speed, not displacement or dragging.
        // Clear a finished gesture only after the solver has computed its release.
        if let finger, finger.scrollPending {
            physics.setTouchLocation(pair(finger.position.x, finger.position.y))
        } else if touch == nil {
            physics.clearTouchLocation()
        }

        // Where each axis rests with the anchor taken out, for the arena's questions about
        // it. Both axes are tracked so a two-axis scroll can still move along either one.
        let content = SIMD2(
            settings.contentSize.x > OrigamiScroll.tolerance ? settings.contentSize.x : layerSize.x,
            settings.contentSize.y > OrigamiScroll.tolerance ? settings.contentSize.y : layerSize.y)
        let anchorOffset = SIMD2(
            content.x * anchor.x - container.x * anchor.x,
            content.y * anchor.y - container.y * anchor.y)
        let resting = output.position - anchorOffset
        let axis = horizontal ? 0 : 1
        state.origami = physics
        state.offset = resting[axis]
        state.velocity = output.velocity[axis]
        state.low = min(0, container[axis] - content[axis])
        state.high = 0
        state.offsetX = xStyle == .off ? 0 : resting.x
        state.offsetY = yStyle == .off ? 0 : resting.y
        state.velocityX = xStyle == .off ? 0 : output.velocity.x
        state.velocityY = yStyle == .off ? 0 : output.velocity.y
        state.lowX = xStyle == .off ? 0 : min(0, container.x - content.x)
        state.highX = 0
        state.lowY = yStyle == .off ? 0 : min(0, container.y - content.y)
        state.highY = 0
        return (output.needsFrame || touch != nil, [
            .number(output.position[axis]), .number(output.velocity[axis]), .bool(touch != nil),
            .number(Double(output.page.x)), .number(Double(output.page.y)),
            .number(output.position.x), .number(output.position.y),
        ])
    }

    // MARK: Inspection

    private func inspected(_ ref: PortRef) -> PortRef {
        let mapped = inspectionMap.map { PortRef(node: $0(ref.node), port: ref.port) } ?? ref
        return expanded.aliases[mapped] ?? mapped
    }

    /// The resolved layer the editor means by `id`.
    public func resolvedLayer(_ id: LayerID) -> ResolvedLayer? {
        resolved.find(inspectionMap?(id) ?? id)
    }

    /// The current value of an output port, for showing live values in the Patch Editor.
    public func outputValue(_ ref: PortRef) -> Value? {
        let ref = inspected(ref)
        guard let index = indexByID[ref.node],
              let output = nodes[index].ports.outputs.firstIndex(where: { $0.id == ref.port })
        else { return nil }
        return outputs[index].first?[output]
    }

    /// Every value on an output port: more than one when the patch is running in a loop.
    public func outputValues(_ ref: PortRef) -> [Value] {
        let ref = inspected(ref)
        guard let index = indexByID[ref.node],
              let output = nodes[index].ports.outputs.firstIndex(where: { $0.id == ref.port })
        else { return [] }
        return outputs[index].map { $0[output] }
    }

    /// Every value that arrived on an input port on the last tick.
    public func inputValues(_ ref: PortRef) -> [Value] {
        let ref = inspected(ref)
        guard let index = indexByID[ref.node],
              let input = nodes[index].ports.inputs.firstIndex(where: { $0.id == ref.port }),
              let values = lastInputs[index], input < values.count
        else { return [] }
        return values[input]
    }

    /// The value an input port received on the last tick.
    public func inputValue(_ ref: PortRef) -> Value? {
        let ref = inspected(ref)
        guard let index = indexByID[ref.node],
              let input = nodes[index].ports.inputs.firstIndex(where: { $0.id == ref.port }),
              let values = lastInputs[index], input < values.count
        else { return nil }
        return values[input].first
    }

    /// Runs `seconds` of prototype time in fixed steps. For tests and previews.
    public func advance(seconds: Double, step: Double = 1.0 / 60.0) {
        var remaining = seconds
        while remaining > 1e-9 {
            tick(dt: min(step, remaining))
            remaining -= step
        }
    }

    /// Runs in fixed steps until nothing wants another frame, as a host pauses its clock, for
    /// `seconds` at most. True when it came to rest. For tests that wait for motion to end:
    /// unlike `advance` it does not run on through time in which nothing moves, so it is not
    /// for waiting out a delay that counts time (two taps one second apart).
    @discardableResult
    public func settle(within seconds: Double, step: Double = 1.0 / 60.0) -> Bool {
        var remaining = seconds
        while remaining > 1e-9, needsFrame {
            tick(dt: min(step, remaining))
            remaining -= step
        }
        return !needsFrame
    }
}
