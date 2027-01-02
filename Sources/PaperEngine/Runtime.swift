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
    /// How hard a finger that is down presses now, as the host's screen measures it, in
    /// UIKit's units: 1 is an ordinary touch, and Origami leaves it unlimited (a 3D Touch
    /// screen reaches about 6.67). Sent after the finger's `touchBegan` and whenever it
    /// changes. A zero reading is distinct from a host sending no reading.
    case touchForce(id: Int, Double)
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
    /// a finger never does. Only the Mouse and Touches patches read it.
    case mouseButtons(MouseButtons, Point2)
    /// A scroll wheel or trackpad scrolled by this much, unscaled (AppKit's scrolling
    /// delta). Mouse reads the last delta. A map under the event (or the current
    /// pointer if no location was supplied) pans by the distance scrolled.
    case scrollWheel(dx: Double, dy: Double, at: Point2? = nil)
    /// How hard the held mouse buttons press, in the units of `touchForce`: Origami's Viewer
    /// gives every held button the one pressure. Sent after the `mouseButtons` that held
    /// them; with none held it changes nothing, and letting go of all of them forgets it.
    /// Only the Touches patch reads it, for its button entries.
    case mouseForce(Double)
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

    /// The services this prototype needs from its player: its patches' as of the last
    /// compile, with imported location and microphone demand resolved each frame.
    public private(set) var capabilities: Set<DeviceCapability> = []
    private var hasNativeLocation = false
    package private(set) var mapHeadingRequested = false
    /// Location patches that only feed Location Overrides' Device Latitude and Longitude,
    /// as imports made before the override read the device itself: they ask for nothing of
    /// their own, so presets alone never start location services.
    private var origamiLocationFeeders: Set<Int> = []
    private var hasNativeMicrophone = false
    /// Imported meters with a live cable from a native microphone, not just literal readings.
    private var microphoneReaders: Set<Int> = []
    /// Enabled hardware subscriptions from the most recent frame.
    public private(set) var hardwareRequests: [NodeID: HardwareRequest] = [:]
    private var device: [String: Value] = [:]
    /// Supplied by the player. Sampled once per frame, only when a Device Time patch is enabled.
    package var origamiDeviceTime: (() -> OrigamiDeviceTime)?
    package private(set) var usesOrigamiDeviceInfo = false
    package private(set) var usesInterfaceOrientation = false
    package private(set) var usesOrigamiPhotos = false
    package var origamiPhotoLibrary = OrigamiPhotoLibrary.unavailable {
        didSet {
            photoRevision &+= 1
            needsFrame = true
        }
    }
    private var photoRevision = 0
    package var onPickedPhotos: (([String]) -> Void)?
    package private(set) var origamiMotionSources: Set<OrigamiMotionSource> = []
    package private(set) var browserChrome: OrigamiBrowserChrome?
    /// The orientation an Interface Orientation patch turned the screen to; nil without one.
    private var interfaceOrientationState = OrigamiInterfaceOrientation.State()
    package var interfaceOrientation: OrigamiInterfaceOrientation? { interfaceOrientationState.current }
    /// The screen's size in that orientation. A resizable screen follows its window instead.
    private var orientedScreenSize: Size2 {
        let stored = document.screen.value(.size).sizeValue
        guard !document.resizable, let orientation = interfaceOrientationState.current else { return stored }
        return orientation.screenSize(stored)
    }
    package let base64Resources = OrigamiBase64Resources()
    package let imageDetection = OrigamiImageDetection()
    package let speechSynthesis = OrigamiSpeechSynthesis()
    package private(set) var soundPlayback: [SoundPlayback] = []
    /// The Sound Player rows an Audio Metering patch read this frame
    /// (`setAudioMeteringRequest`): the host measures these players, and only these.
    package private(set) var soundMeteringRequests: Set<OrigamiSoundPlayer> = []
    /// Video File rows requested this frame. The host samples only existing players.
    package private(set) var videoMeteringRequests: Set<ResolvedLayer.Hit> = []
    package var videoMetering: ((ResolvedLayer.Hit) -> AudioMeteringInfo?)?
    private var soundStatus: [OrigamiSoundPlayer: SoundStatus] = [:]

    package func setSoundStatus(_ status: [OrigamiSoundPlayer: SoundStatus]) {
        guard status != soundStatus else { return }
        soundStatus = status
        needsFrame = true
    }

    package private(set) var usesTrackpad = false
    private var pendingDeviceEvents: Set<String> = []
    private var deviceEvents: Set<String> = []
    private var effects: [DeviceEffect] = []
    /// The compiled Origami Camera Stream patches, whose enabled items ask for a camera and a Quality.
    private var origamiCameraStreams: [Int] = []
    /// Camera patches that only feed Camera Streams' Live Stream (and their photos), as an
    /// imported Origami Camera is made: they ask for nothing of their own, so a Camera
    /// that is disabled, or names no camera, never starts the camera.
    private var origamiCameraFeeders: Set<Int> = []
    /// Whether something other than an imported Origami Camera needs the camera (a Camera
    /// patch or view of Tango's own, live tracking), as of the last compile.
    private var hasNativeCamera = false
    /// The Quality the imported Origami Camera patches ask for, as last sent in
    /// `DeviceEffect.cameraQuality`; nil when none does.
    public private(set) var cameraQuality: Int?
    /// The camera the imported Origami Camera patches ask for, as last sent in
    /// `DeviceEffect.cameraFacing`; nil when none does.
    public private(set) var cameraFacing: CameraFacing?
    /// A restart dropped the effects, or the player may hold an older request: send them again.
    private var cameraRequestUnsent = false
    /// The camera the player's session runs, as it last reported `camera.facing`.
    private var runningCamera: CameraFacing?
    /// Replies wait only until the next evaluation. A removed, disabled or superseded
    /// row no longer holds the matching request, even if its index is reused.
    private var cameraImages: [UUID: String] = [:]
    private var cameraVideos: [UUID: String] = [:]

    /// Rebuilt from live row slots every tick. Disappearance without a pending ID
    /// cancels a recording rather than finalizing it.
    package private(set) var cameraRecordingRequests: [UUID: CameraFacing] = [:]
    package private(set) var cameraRecordingPending: Set<UUID> = []
    package var cameraFrameName: String { device["camera.stream"]?.textValue ?? "" }

    package func receiveCameraVideo(_ request: UUID, name: String) {
        guard cameraRecordingPending.contains(request), cameraVideos[request] == nil else { return }
        cameraVideos[request] = name
        needsFrame = true
    }

    package func receiveCameraImage(_ request: UUID, name: String) {
        cameraImages[request] = name
        needsFrame = true
    }

    /// The host's answers to Snapshot requests (`DeviceEffect.snapshot`): whether it kept a
    /// picture as `OrigamiSnapshot.name(for:)`. Like `cameraImages`, they wait only until the
    /// next evaluation: the row still waiting on one takes it, and one that no row waits on
    /// any more (replaced, removed, restarted) is dropped with its picture.
    private var snapshotResults: [UUID: Bool] = [:]
    private var droppedSnapshots: [String] = []

    package func receiveSnapshot(_ request: UUID, succeeded: Bool) {
        snapshotResults[request] = succeeded
        needsFrame = true
    }

    /// The pictures of answers no row took, for the host to let go of.
    package func takeDroppedSnapshots() -> [String] {
        defer { droppedSnapshots.removeAll() }
        return droppedSnapshots
    }

    private func dropSnapshotResults() {
        for (request, succeeded) in snapshotResults where succeeded {
            droppedSnapshots.append(OrigamiSnapshot.name(for: request))
        }
        snapshotResults.removeAll(keepingCapacity: true)
    }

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
            let inputs = gatherInputs(at: index)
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
        onPickedPhotos?(names)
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

    /// A host can draw its opening frame before a player is attached. An event from
    /// that frame must not buzz the device later, when the first live frame arrives.
    package func discardOpeningHaptics() {
        effects.removeAll {
            if case .origamiHaptic = $0 { return true }
            return false
        }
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
    // Repeated component bodies can have identical node and row numbers. Only
    // the request ID in the copy's own state identifies its answer.
    private var imageRequests: [UUID: (node: NodeID, frame: Int)] = [:]
    package var cancelImageRequest: ((UUID) -> Void)?
    package func isImageRequest(_ id: UUID) -> Bool { imageRequests[id] != nil }
    private struct ScriptTarget: Hashable {
        let node: NodeID
        let copy: Int?
    }
    private typealias ScriptOwner = (target: ScriptTarget, row: Int, token: Int)
    private var scriptRequests: [UUID: ScriptOwner] = [:]
    private var scriptReplies: [ScriptTarget: [(row: Int, reply: ScriptReply)]] = [:]
    private var waitingCopies: Set<Int> = []
    private var nextCopyID = 0

    /// Makes the calls AI patches ask for. Without one, they fail.
    public var aiHandler: ((AIRequest) -> Void)?
    /// What the host reported, by request, handed to the patch at its next turn.
    var aiUpdates: [UUID: [AIUpdate]] = [:]
    /// AI requests a patch still waits on. Reports about any other are ignored.
    var openAIRequests: [UUID: AIRequest.Task] = [:]
    var webSockets = WebSocketBook()
    var origamiBluetooth = OrigamiBluetoothBook()
    package let openURLs = OrigamiOpenURL.Session()

    package func completeOpenURL(_ request: OrigamiOpenURL.Request, opened: Bool) {
        if openURLs.complete(request, opened: opened) {
            needsFrame = true
            onWake?()
        }
    }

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
        /// The `video` value it was showing, and the frame it first showed it in: an imported
        /// Origami video's player knows nothing about a file until later frames (`videoRows`).
        var shown: String?
        var shownFrame = 0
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
    package var videoStreamReading: ((ResolvedLayer) -> VideoStream.Reading?)?
    /// A host reads the displayed player's clock. A bare runtime simulates it.
    package var videoPlayerTime: ((ResolvedLayer) -> Double)?
    /// An Origami Video Clock always owns the playhead; Video Scrub owns it only during a seek.
    private enum VideoDriver {
        case clock(node: Int, ended: Int, readsPlayer: Bool)
        case scrub(node: Int, scrubbing: Int)
    }
    private var videoDrivers: [LayerID: VideoDriver] = [:]
    /// How long each video is, by its `video` value, as its player found out.
    private var videoDurations: [String: Double] = [:]
    /// How big each video is, in pixels, by its `video` value, as its player found out.
    private var videoSizes: [String: Size2] = [:]
    /// Whether any view is a video.
    private var hasVideos = false
    /// Whether any view may be an imported iOS Text Field (`origamiFieldCursor`).
    private var hasImportedFields = false
    /// The Text Container width of each imported iOS Text Field in the last layout, which
    /// its component's Layer Info reports on the next frame (`fieldInfoWidth`).
    private var fieldInfoWidths: [ResolvedLayer.Hit: Double] = [:]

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

    /// Generated animations carry their own metadata and never open a media player.
    public func videoDuration(of source: String) -> Double? {
        OrigamiLottie(source)?.duration ?? videoDurations[source]
    }

    /// Tells the runtime how big the video a `video` value names is, once its player has
    /// loaded it. Until then a video is 0 by 0.
    public func setVideoSize(_ size: Size2, for source: String) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        if videoSizes[source] == size { return }
        videoSizes[source] = size
        needsFrame = true
    }

    public func videoSize(of source: String) -> Size2? {
        OrigamiLottie(source)?.size ?? videoSizes[source]
    }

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

    private var screenContents: [LayerID: LayerID] = [:]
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
        /// An imported Origami Interaction whose Layer input is cabled: each row observes the
        /// layer that row of the input names as of the patch's last run (`cabledTargets`), as
        /// Origami observes the layer path its Layer port last held.
        case cabledInteraction(slot: Int, observesDescendants: Bool)
        case scenePick(LayerID)
        case sceneRead(LayerID)
        case drag3D(LayerID)
        case scroll(LayerID)
        /// An imported Origami Scroll whose Content Layer is cabled: each row scrolls the layer
        /// that row of the input names as of the patch's last run (`cabledTargets`), follows
        /// touches there and measures it and its parent from the last layout, as
        /// ScrollPatch.cpp reads the layer path its port holds every frame.
        case cabledScroll(slot: Int)
        case textInput(LayerID, parent: LayerID?)
        case swipe(LayerID)
        case pinch(LayerID)
        case tap(LayerID)
        case longPress(LayerID)
        case pan(LayerID)
        case rotation(LayerID)
        case hover(LayerID)
        case origamiHover(LayerID?)
        /// An imported Origami Gesture (`OrigamiGesture`): each row follows its own touch.
        /// `attached` is the view it is attached to while its Layer input has no cable; nil
        /// reads each row's layer from that input, where an empty name is the whole prototype.
        case origamiGesture(attached: LayerID?, layer: Int, enabled: Int)
        /// Reads the laid-out size of a layer from the previous frame, as view patches read
        /// their frame outputs (`laidOut`).
        case layerSize(LayerID)
        /// Reports an imported Origami layer's state from the last layout, or defaults on
        /// the first frame, as Origami's Layer Info patch does.
        case origamiLayerInfo(LayerID)
        /// An imported Origami Layer Info whose Layer input is cabled: each row reads the
        /// layer that row of the input names, from the last layout.
        case cabledLayerInfo(slot: Int)
        /// Reads where a video's playhead was at the end of the previous frame.
        case videoTime(LayerID)
        case videoMetering(LayerID?)
        /// Video Info reads the editable Layer input, whether literal or cabled.
        case origamiVideoInfo
        /// Shows a screen (`navigation`); nil when what it is attached to is not one.
        case navigate(LayerID?)
        case navigateBack
        /// A paired Dismiss remains scoped even if the Navigate loses its layer.
        case dismiss(LayerID?, source: Int)
        /// Outputs come from the player's hardware; the definition may also ask for effects.
        case device(PatchDefinition, keys: [String])
        case photoLibrary
        case origamiPhoto(OrigamiPhotoKind)
        case network
        case webSocket
        case origamiWebSocket
        case origamiOpenURL
        case origamiBluetooth
        /// An AI patch: the host makes the call (`aiHandler`) and reports back.
        case ai(AIRequest.Task)
        /// Reads the input of the Broadcast patch with the same name (nil when there is none).
        case receive(broadcaster: Int?)
        case keyboard
        case origamiKeyboard
        case origamiDeviceTime
        case origamiDeviceButtons
        case origamiMotion
        case origamiBrowserChrome
        case origamiInterfaceOrientation
        case imageDetection(OrigamiImageDetection.Kind)
        /// Reads Origami's text input status as the last frame left it (`OrigamiTextInputStatus`).
        case textInputInfo
        case origamiMouse
        /// Origami's Touches: every touch on the screen, as one JSON array.
        case origamiTouches
        case origamiSingleTouch
        case origamiTwoFinger
        /// Origami's Virtual Touch: touches for the next frame (`virtualTouches`).
        case origamiVirtualTouch
        /// An authored Edge Swipe: the pointer and screen width it reads come from here (`EdgeSwipe`).
        case edgeSwipe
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
        let origamiArithmetic: OrigamiArithmetic?
        let origamiLogType: OrigamiLogType?
        let jsonVectorSpace: OrigamiColorSpace?
        let importedMicrophone: Bool
        let role: Role
        let ports: NodePorts
        let sources: [Source]
        /// For each input with no cable, its value as the one-row loop every frame gives
        /// the patch; made once, so gathering inputs makes no array for it.
        let literals: [[Value]?]
        let pulseOutputs: [Int]
        let trigger: (node: Int, output: Int)?
        let script: String?
        let origamiScript: OrigamiScript?
        var columnar: Bool {
            if case .imageDetection(.saliency) = role { return true }
            if case .origamiPhoto = role { return true }
            return origamiScript != nil
        }
        var initialOutputs: [[Value]] {
            if columnar { return ports.outputs.map { [$0.defaultValue] } }
            return [ports.outputs.map(\.defaultValue)]
        }
        /// Set on a component's published input fed by a cable: a loop arriving there
        /// repeats this instance layer.
        let repeatsLayer: LayerID?
        /// On a view's patch whose frame outputs are cabled or shown: the index of the
        /// first of them (x, y, width, height follow in order). nil leaves them alone, so
        /// a view nobody reads costs nothing.
        let frameSlot: Int?

        init(
            id: NodeID, kind: String, valueType: PortType, origamiArithmetic: OrigamiArithmetic?, origamiLogType: OrigamiLogType?,
            jsonVectorSpace: OrigamiColorSpace?, importedMicrophone: Bool,
            role: Role, ports: NodePorts, sources: [Source],
            pulseOutputs: [Int], script: String?, origamiScript: OrigamiScript?, repeatsLayer: LayerID?, frameSlot: Int?
        ) {
            self.id = id
            self.kind = kind
            self.valueType = valueType
            self.origamiArithmetic = origamiArithmetic
            self.origamiLogType = origamiLogType
            self.jsonVectorSpace = jsonVectorSpace
            self.importedMicrophone = importedMicrophone
            self.role = role
            self.ports = ports
            self.sources = sources
            literals = sources.map { if case let .literal(value) = $0 { [value] } else { nil } }
            self.pulseOutputs = pulseOutputs
            let triggerSource: Source? = switch kind {
            case "origamiDelayOne", "origamiWait", "restartPrototype": sources.first
            case "origamiArrayAppend", "origamiLog": sources.last
            default: nil
            }
            if case let .cable(node, output) = triggerSource { trigger = (node, output) }
            else { trigger = nil }
            self.script = script
            self.origamiScript = origamiScript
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
        /// Layer Info's scale: the one the view was drawn at, X, Y and Z.
        var scale = SIMD3<Double>(1, 1, 1)
        /// Layer Info's parent in the imported hierarchy, not a layout wrapper.
        var parent: LayerID?
        /// That parent's size, and the padding the layer's own layout takes across and down:
        /// the viewport and edge padding of a Scroll whose Content Layer is cabled.
        var parentWidth = 0.0, parentHeight = 0.0
        var paddingX = 0.0, paddingY = 0.0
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
    /// The imported Clone Layers that run, in tree order.
    private var cloneLayers: [LayerID] = []
    /// How many copies each Clone Layer had on the last frame: as many as the view it
    /// mirrors. One whose view is not there keeps its last count, as Origami's does.
    private var cloneCopies: [LayerID: Int] = [:]

    // Ordinary patches store outputs[node][row][port]. Imported scripts have independent
    // output lengths and use outputs[node][port][row]. Readers go through outputLoop.
    private var outputs: [[[Value]]] = []
    private var states: [[(any Sendable)?]] = []
    /// What arrived on each input last tick: `lastInputs[node][port]` is that port's whole loop.
    private var lastInputs: [[[Value]]?] = []
    private var wantsFrame: [Bool] = []

    // MARK: Copies of imported component bodies

    /// What one patch of a component body held when one copy of the body last ran.
    private struct CopySlot {
        var outputs: [[Value]]
        var states: [(any Sendable)?]
        var lastInputs: [[Value]]?
        var wants: Bool
    }

    /// One copy of a component body: its patches' values, and the copies of the bodies
    /// inside it that ran within this copy.
    private struct CopyFrame {
        let id: Int
        var slots: [NodeID: CopySlot] = [:]
        var bodies: [UUID: [CopyFrame]] = [:]
    }

    /// An imported component whose Component Inputs repeat it (`PatchNode.origamiBodies`):
    /// each input set to repeat, and the slot of its value.
    private struct CopyBody {
        let id: UUID
        let repeating: [(node: Int, slot: Int)]
    }

    private struct CopyContext {
        let body: Int
        let index: Int
        let id: Int
        /// Index in the layout, which concatenates every outer copy's children.
        let instance: Int
    }

    /// Patches of one body that sit next to each other in the order and run once per copy,
    /// copy after copy. Only plain patches do: views, gestures and the like run once a frame
    /// with a row per repetition, and each copy reads its own row of them.
    private final class CopyRun {
        let body: Int
        /// The step just after the run's `enter`, where each copy starts.
        var start = 0
        /// Every patch the run evaluates, in its own body or one inside it.
        let members: [Int]
        /// The body's patches whose values each copy keeps for itself: the members, and the
        /// patches of the body's other runs that the members read.
        let touched: [Int]
        /// The body's patches that run once a frame and that the members read.
        let sliced: [Int]
        /// Bodies inside this one with runs among the members.
        let children: [UUID]
        // While the copies run.
        var count = 0
        var copy = 0
        var frames: [CopyFrame] = []
        var wholes: [[[Value]]] = []
        var outer: CopyContext?
        var firstInstance = 0

        init(body: Int, members: [Int], touched: [Int], sliced: [Int], children: [UUID]) {
            self.body = body
            self.members = members
            self.touched = touched
            self.sliced = sliced
            self.children = children
        }
    }

    private enum CopyStep {
        case node(Int)
        case enter(CopyRun)
        case leave(CopyRun)
    }

    private var copyBodies: [CopyBody] = []
    /// The order patches run in when some run once per copy; nil when none do.
    private var copyProgram: [CopyStep]?
    /// Each Component Input that repeats a body: the body and the slot of its value.
    private var copyBoundaries: [Int: (body: Int, slot: Int)] = [:]
    /// The copies of each body in the copy that is running (or at the top level).
    private var copyFrames: [UUID: [CopyFrame]] = [:]
    /// The body and copy running now.
    private var copyContext: CopyContext?

    /// Imported cables whose readers have already run by the time the source writes.
    private var feedback: [(reader: Int, slot: Int, source: Int, output: Int)] = []
    /// How many times each layer appeared in the last resolved tree. An Interaction on a
    /// repeated layer outputs a loop with one value per repetition.
    private var instanceCounts: [LayerID: Int] = [:]
    private var instanceReaders: Set<LayerID> = []
    /// What each row of a patch whose Layer input is cabled last read or observed: nil for a
    /// name that matches no layer. An Interaction hears touches there until it runs again.
    private var cabledTargets: [NodeID: [LayerID?]] = [:]
    /// Whether any patch picks its layer through a cable, so any layer's copies may be asked for.
    private var hasCabledTargets = false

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
    // A Gesture can follow the same contact as several other patches without owning it.
    package struct GestureObservation: Sendable {
        package let observer: NodeID
        package let row: Int
        package let target: ResolvedLayer.Hit?
        package let contact: Int
        package let following: Bool
    }
    package var gestureObservation: (@Sendable (GestureObservation) -> Void)?
    /// The patch that stands for each scroll view in the arena: the first that scrolls it.
    private var scrollOwners: [LayerID: Int] = [:]
    /// Imported Scrolls whose Content Layer is cabled, by their place in `nodes`. Each stands
    /// in the arena for the copies its rows named when it last ran, unless a scroll above owns them.
    private var cabledScrolls: [Int] = []
    /// The Pan cable identifies the editable view even after copying or reopening it.
    private var mapOwners: [LayerID: Int] = [:]
    /// Pinches whose Rotation turns an imported Map View (they also begin on a turn alone),
    /// and the Map Views that move by their Pan's Translation, by node index.
    private var mapTurners: Set<Int> = []
    private var mapTranslations: Set<Int> = []
    /// Screen-to-view probes wired to a Map View's local coordinate basis.
    private var mapProbes: [Int: LayerID] = [:]
    /// Map Pins patch → the map supplying its bounds and the direct child it positions.
    private var mapPinLayers: [Int: (map: LayerID, pin: LayerID)] = [:]
    /// The rows of each map's repeated Pin view in the last resolved tree, one slice per copy
    /// of the map: a gesture on the pins reads that tree, so a copy takes its own slice.
    private var mapPinScopes: [LayerID: [Range<Int>]] = [:]
    private var mapScroll: [Int: [Int: Point2]] = [:]
    package var usesScrollWheel: Bool { usesMouse || !mapOwners.isEmpty }
    /// The viewport of each layer an imported Origami Scroll is attached to: the view whose
    /// size is cabled into its Viewport Width or Height, when that is another view. The Scroll
    /// hears touches on its content but sits, among the views under a finger, where its
    /// viewport is.
    private var scrollViewports: [LayerID: LayerID] = [:]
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
    // Origami compares UTF-8, not Swift's canonically equivalent strings.
    private var rawKeysDown: [String] = []

    // Hosts deliver characters so imported patches can distinguish Return from keypad Enter.
    private static func keyName(_ key: String) -> String {
        switch key {
        case " ": "space"
        case "\r", "\u{03}": "return"
        case "\u{1B}": "escape"
        case "\u{F700}": "up"
        case "\u{F701}": "down"
        case "\u{F702}": "left"
        case "\u{F703}": "right"
        default: key.lowercased()
        }
    }
    private var needsFrame = true
    private var restartPending = false
    package var onRestart: (() -> Void)?

    // Text fields. A field keeps what was typed in it until the prototype restarts.
    private var focus: ResolvedLayer.Hit?
    private struct KeyboardStatus: Equatable {
        let field: ResolvedLayer.Hit
        let type: Value
        let appearance: Value
        /// Enable Spellcheck (layer port 307), which ios.TextField publishes as Spellcheck Bar.
        let spellcheck: Bool
    }
    private var keyboardStatus: KeyboardStatus?
    /// Origami's text input status as the fields leave it during a frame, and as Text Input
    /// Info reads it: published at the end of the frame, so the patch trails a field's own
    /// Editing by a frame, as Origami's event manager makes it.
    private var textInputStatus: OrigamiTextInputStatus?
    private var publishedTextInputStatus: OrigamiTextInputStatus?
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
    /// The finger held on an imported iOS Text Field's clear button, as its Clear layer's
    /// Interaction takes it: the button shows pressed until that finger lifts or is cancelled.
    private var clearPress: (id: Int, hit: ResolvedLayer.Hit)?
    /// Fields whose clear button was tapped this frame. The tap begins editing at once; the
    /// component's Set Text, behind a Delay 1, empties the field on the next frame.
    private var fieldsToClear: Set<ResolvedLayer.Hit> = []
    /// The Animated Cursor of an imported iOS Text Field being typed in, on the prototype's clock.
    private var fieldCaret = OrigamiFieldCaret()

    /// Whether any patch listens for a pointer that is not touching.
    public var usesHover: Bool { !hoverLayers.isEmpty || !sceneHoverLayers.isEmpty || usesOrigamiHover || usesMouse }

    public private(set) var usesMouse = false

    /// Whether a text field has focus, so typing belongs to it.
    public var isEditingText: Bool { focus != nil }

    /// The spellcheck setting when the current field gained focus.
    public var keyboardSpellcheck: Bool { keyboardStatus?.spellcheck ?? false }

    private var hoverPoint: Point2?
    /// The mouse buttons held (`InputEvent.mouseButtons`), and where the pointer is while
    /// one is: nil with none held.
    private var mouseButtons: MouseButtons = []
    private var mousePoint: Point2?
    /// How hard the held buttons press (`InputEvent.mouseForce`): nil until the host says,
    /// and again once every button is up.
    private var mouseForce: Double?
    /// Every touch the host reports down, whatever takes it, for Origami's Touches patch.
    private var screenTouches = OrigamiScreenTouches()
    /// The layers each of those touches came down on, for imported Gestures.
    private var origamiGestureTouches = OrigamiGestureTouches()
    /// The imported Gestures, by index.
    private var origamiGestureReaders: [Int] = []
    /// The imported Interactions an imported Drag follows its finger with (their Down
    /// cabled into an Origami Drag Position), by index: Origami builds Drag on Gesture,
    /// which takes a held finger back when turned on again.
    private var origamiDragTouches: Set<Int> = []
    private var gestureFrame: [OrigamiGesture.Touch] = []
    private var gestureMouse: OrigamiGesture.Touch?
    /// The touches Virtual Touch patches make, which land as fingers do a frame later.
    private var virtualTouches = OrigamiVirtualTouches()
    /// The last scroll of this frame; zero in a frame without one.
    private var scrollDelta = Point2.zero
    /// Where the screen's center is, the origin of Origami pointer positions.
    private var origamiPointerOrigin: Point2 {
        Point2(x: resolved.size.width / 2, y: resolved.size.height / 2)
    }
    private var hovered: ResolvedLayer.Hit?
    // Origami observes each hit independently, without competing with native Hover.
    private var usesOrigamiHover = false
    private var origamiHoverHits: Set<ResolvedLayer.Hit> = []
    private var origamiHoverObserved: Set<ResolvedLayer.Hit> = []

    private func origamiHoverPosition(_ attached: LayerID?, targets: [LayerID?]?, row: Int, enabled: [Value]) -> Point2? {
        guard let hoverPoint, !enabled.isEmpty, enabled[row % enabled.count].boolValue,
              let layer = attached ?? targets?[row] else { return nil }
        let copies = max(instanceCounts[layer] ?? 0, 1)
        let hit = ResolvedLayer.Hit(layer: layer, instance: row % copies)
        origamiHoverObserved.insert(hit)
        guard origamiHoverHits.contains(hit) else { return nil }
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
        openURLs.cancel()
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
        PatchKind.layerProperty, "broadcast", "receive", "origamiImageInfo",
    ]

    /// The patches of the screen's graph whose stored values are all that differs between
    /// the two documents; nil when anything else differs too.
    private static func literalChanges(from old: Document, to new: Document) -> [PatchNode]? {
        guard old.graph.nodes.count == new.graph.nodes.count, old.graph.connections == new.graph.connections,
              old.graph.origamiFeedback == new.graph.origamiFeedback else { return nil }
        var changed: [PatchNode] = []
        for (a, b) in zip(old.graph.nodes, new.graph.nodes) where a != b {
            guard a.id == b.id, a.kind == b.kind, !shapedByValues.contains(a.kind),
                  a.kind != PatchKind.picker || a.inputs["options"] == b.inputs["options"] else { return nil }
            // Adding or removing an override changes a static attachment into a live
            // reader or back. Editing the override itself still takes the fast path.
            if a.readsAttachedLayer || a.kind == "scroll" || (a.layerID != nil && (a.kind == "origamiHover" || a.kind == "origamiGesture")),
               (a.inputs[OrigamiLayerTarget.port] == nil) != (b.inputs[OrigamiLayerTarget.port] == nil) { return nil }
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
                id: old.id, kind: old.kind, valueType: old.valueType, origamiArithmetic: old.origamiArithmetic,
                origamiLogType: old.origamiLogType, jsonVectorSpace: old.jsonVectorSpace,
                importedMicrophone: old.importedMicrophone,
                role: old.role, ports: old.ports, sources: sources,
                pulseOutputs: old.pulseOutputs, script: old.script, origamiScript: old.origamiScript,
                repeatsLayer: old.repeatsLayer, frameSlot: old.frameSlot
            )
            // Evaluated once more, as every patch is after an edit.
            lastInputs[place.compiled] = nil
        }
        return true
    }

    /// Replaces the patch definitions, as when an extension is installed, updated or
    /// switched off. A patch keeps its state unless its own script changed.
    public func update(registry: PatchRegistry) {
        openURLs.cancel()
        self.registry = registry
        compile(keepingState: true)
        needsFrame = true
    }

    /// Starts the prototype over: clears all state and time.
    public func restart() {
        openURLs.cancel()
        restartPending = false
        onRestart?()
        base64Resources.reset()
        pressedControls.removeAll(keepingCapacity: true)
        time = 0
        frameCount = 0
        arena.reset()
        twoFinger = OrigamiTwoFingerState()
        keysDown = []
        keysPressed = []
        rawKeysDown = []
        focus = nil
        fieldText = [:]
        fieldChanged = []
        fieldSubmitted = []
        fieldsCleared = []
        fieldsClearedBefore = []
        focusCandidate = nil
        clearPress = nil
        fieldsToClear = []
        fieldCaret = OrigamiFieldCaret()
        fieldInfoWidths = [:]
        hovered = nil
        mouseButtons = []
        mousePoint = nil
        mouseForce = nil
        screenTouches = OrigamiScreenTouches()
        origamiGestureTouches = OrigamiGestureTouches()
        gestureFrame.removeAll(keepingCapacity: true)
        gestureMouse = nil
        // Nothing the graph touched before the restart reaches the prototype after it.
        virtualTouches = OrigamiVirtualTouches()
        scrollDelta = .zero
        pendingEvents = []
        for id in imageRequests.keys { cancelImageRequest?(id) }
        imageRequests = [:]
        openRequests = []
        responses = [:]
        scriptRequests = [:]
        scriptReplies = [:]
        // Each is cancelled as the task it is, so the host stops the right thing.
        for (id, task) in openAIRequests { aiHandler?(AIRequest(id: id, task: task, phase: .cancel, model: "")) }
        openAIRequests = [:]
        aiUpdates = [:]
        closeWebSockets()
        origamiBluetooth.restart()
        if cameraFacing != nil || effects.contains(where: {
            switch $0 { case .cameraQuality, .cameraFacing: true; default: false }
        }) {
            cameraRequestUnsent = true
        }
        effects = []
        pendingDeviceEvents = []
        cameraImages = [:]
        cameraVideos = [:]
        cameraRecordingRequests = [:]
        cameraRecordingPending = []
        dropSnapshotResults()
        hardwareRequests = [:]
        soundPlayback = []
        soundMeteringRequests = []
        videoMeteringRequests = []
        soundStatus = [:]
        speechSynthesis.reset()
        origamiMotionSources.removeAll(keepingCapacity: true)
        mapHeadingRequested = false
        if !hasNativeLocation { capabilities.remove(.location) }
        if !hasNativeMicrophone { capabilities.remove(.microphone) }
        browserChrome = nil
        // The screen starts again in Start In, the device's reading applied over it.
        interfaceOrientationState = .init()
        keyboardStatus = nil
        textInputStatus = nil
        publishedTextInputStatus = nil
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
        imageDetection.reset()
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
        var imageSources: [LayerID: PortRef] = [:]
        for connection in graph.connections {
            incoming[connection.to.node, default: []].append(connection)
            if connection.to.port == "image", let view = byID[connection.to.node], view.kind == PatchKind.view,
               let layer = view.layerID, imageSources[layer] == nil {
                imageSources[layer] = connection.from
            }
            if ViewOutput.ids.contains(connection.from.port) { framesRead.insert(connection.from.node) }
        }
        // Origami's Text Input is one patch. Its Text cable stays on the editable view,
        // but the attached field must also read it, even on a feedback edge (Material's
        // Sample and Hold reads the field back). Share the source only in the compiled graph.
        var fieldViews: [NodeID: NodeID] = [:]
        for node in graph.nodes where node.origamiTextInput == true {
            guard let layer = node.layerID, let view = graph.viewNode(layer: layer) else { continue }
            fieldViews[node.id] = view.id
            if let text = incoming[view.id]?.first(where: { $0.to.port == "text" }) {
                incoming[node.id, default: []].append(.init(from: text.from, to: .init(node: node.id, port: "text")))
            }
        }
        // Share the Image cable at compile time too. A second saved cable
        // would keep measuring the old source after a rewire or disconnect.
        if !imageSources.isEmpty {
            for node in graph.nodes where node.kind == "origamiImageInfo" {
                // An Image URL's Shown Image drives the view: the patch never measures itself.
                guard let layer = node.layerID, let image = imageSources[layer], image.node != node.id, node.inputs["image"] == nil,
                      incoming[node.id]?.contains(where: { $0.to.port == "image" }) != true else { continue }
                incoming[node.id, default: []].append(.init(from: image, to: .init(node: node.id, port: "image")))
            }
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
            // A loop on another view property (e.g. Position) repeats the field too.
            if let view = fieldViews[id] { follow(view) }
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
        // An imported body that runs once per copy (`planCopies`) has each of its patches come
        // after its Component Inputs, and after what they read: those decide how many copies
        // run, before the first patch of the body does.
        var boundaries: [UUID: [NodeID]] = [:]
        for node in graph.nodes where node.kind == PatchKind.componentInput {
            guard let body = node.origamiBodies?.last else { continue }
            // A nested legacy layer can repeat inside a copy. Its internal driver
            // must not feed the joined rows back into the parent's copy count.
            if let input = incoming[node.id]?.first(where: { $0.to.port == "value" }),
               byID[input.from.node]?.origamiBodies?.contains(body) == true { continue }
            boundaries[body, default: []].append(node.id)
        }
        var dismissOwners: [NodeID: NodeID] = [:]
        for node in graph.nodes {
            if let back = dismissal(of: node.id) { dismissOwners[back] = node.id }
        }
        func visit(_ id: NodeID) {
            guard byID[id] != nil, !visited.contains(id), !visiting.contains(id) else { return }
            visiting.insert(id)
            if !boundaries.isEmpty, let bodies = byID[id]?.origamiBodies {
                for body in bodies {
                    let inputs = boundaries[body] ?? []
                    for input in inputs where input != id { dependencies(of: input, visit) }
                    for input in inputs where input != id { visit(input) }
                }
            }
            dependencies(of: id, visit)
            // A paired Dismiss can be listed before its Navigate. It needs this
            // frame's Transition too, unless that cable itself reads the Dismiss.
            if let owner = dismissOwners[id], let inputs = incoming[owner],
               inputs.contains(where: { $0.to.port == "style" }) {
                for input in inputs where input.to.port == "style" || input.to.port == "go" {
                    let source = input.from.node
                    if !visited.contains(source), !reads(source, from: id) { visit(source) }
                }
            }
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
        cloneLayers = expanded.screen.containsClone ? expanded.screen.flattened.filter(\.isClone).map(\.id) : []
        cloneCopies = keepingState ? cloneCopies.filter { layersByID[$0.key]?.isClone == true } : [:]
        let shaders = layersByID.values.compactMap(\.shader)
        hasShaders = !shaders.isEmpty
        hasCustomViews = layersByID.values.contains { $0.custom != nil }
        hasScenes = layersByID.values.contains { $0.scene != nil }
        usesTwoFinger = order.contains { byID[$0]?.kind == "origamiTwoFinger" }
        hasVideos = layersByID.values.contains { $0.kind.hasPlayhead }
        hasImportedFields = layersByID.values.contains { $0.kind == .textField && $0.origamiTransform == true }
        if !keepingState { navigation = Navigation() }
        let pages = expanded.screen.pages
        screenContents.removeAll(keepingCapacity: true)
        for page in pages {
            screenContents[page.id] = page.children.first { $0.screenContent == true }?.id
        }
        navigation.settle(pages: pages.map(\.id))
        if !keepingState { navigation.start(at: startPage, screens: pages, navigates: graph.nodes) }
        indexByID = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let portsByID = Dictionary(uniqueKeysWithValues: order.map { id in
            let node = byID[id]!
            let used = node.scene == nil ? nil : Set((incoming[id] ?? []).map(\.to.port))
            return (id, registry.ports(for: node, sceneInputs: used))
        })

        usesOrigamiDeviceInfo = false
        usesOrigamiPhotos = false
        usesTrackpad = false
        usesInterfaceOrientation = false
        nodes = order.map { id in
            let node = byID[id]!
            var ports = portsByID[id]!
            var role: Role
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
            } else if node.kind == "origamiVideoInfo" {
                role = .origamiVideoInfo
            } else if node.kind == PatchKind.videoTime, let layer = node.layerID {
                role = .videoTime(layer)
            } else if node.kind == OrigamiVideoMetering.kind {
                role = .videoMetering(node.layerID.flatMap { layersByID[$0]?.kind == .video ? $0 : nil })
            } else if node.kind == PatchKind.navigate {
                role = .navigate(node.layerID)
            } else if node.kind == PatchKind.navigateBack {
                if let owner = dismissOwners[id], let source = indexByID[owner] {
                    role = .dismiss(byID[owner]?.layerID, source: source)
                } else {
                    role = .navigateBack
                }
            } else if node.kind == "textInput", let layer = node.layerID {
                role = .textInput(layer, parent: node.origamiTextInput == true ? expanded.screen.parent(of: layer)?.id : nil)
                if node.origamiTextInput == true, incoming[id]?.contains(where: { $0.to.port == "text" }) == true {
                    ports.inputs.append(Port(id: "text", name: "Text", type: .text))
                }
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
            } else if node.kind == "origamiHover" {
                role = .origamiHover(node.inputs[OrigamiLayerTarget.port] == nil ? node.layerID : nil)
            } else if node.kind == StandardPatches.origamiGesture.kind,
                      let layer = ports.inputs.firstIndex(where: { $0.id == OrigamiLayerTarget.port }),
                      let enabled = ports.inputs.firstIndex(where: { $0.id == "enabled" }) {
                let attached = node.inputs[OrigamiLayerTarget.port] == nil ? node.layerID : nil
                role = .origamiGesture(attached: attached, layer: layer, enabled: enabled)
            } else if node.kind == "photoLibrary" {
                role = .photoLibrary
            } else if let kind = OrigamiPhotoKind(rawValue: node.kind) {
                usesOrigamiPhotos = true
                role = .origamiPhoto(kind)
            } else if node.kind == "networkRequest" {
                role = .network
            } else if node.kind == StandardPatches.webSocket.kind {
                role = .webSocket
            } else if node.kind == OrigamiOpenURL.kind {
                role = .origamiOpenURL
            } else if OrigamiWebSocket.kinds.contains(node.kind) {
                role = .origamiWebSocket
            } else if OrigamiBluetooth.kinds.contains(node.kind) {
                role = .origamiBluetooth
            } else if let task = StandardPatches.aiTasks[node.kind] {
                role = .ai(task)
            } else if let detector = OrigamiImageDetection.Kind(rawValue: node.kind) {
                role = .imageDetection(detector)
            } else if node.kind == "origamiMotion" {
                role = .origamiMotion
            } else if node.kind == "origamiBrowserChrome" {
                role = .origamiBrowserChrome
            } else if node.kind == OrigamiInterfaceOrientation.kind {
                usesInterfaceOrientation = true
                role = .origamiInterfaceOrientation
            } else if node.kind == OrigamiDeviceButtons.kind {
                role = .origamiDeviceButtons
            } else if let definition = registry.definition(node.kind), let keys = definition.deviceOutputs {
                if node.kind == "origamiDeviceInfo" { usesOrigamiDeviceInfo = true }
                if node.kind == "origamiTrackpad" { usesTrackpad = true }
                role = .device(definition, keys: keys)
            } else if node.kind == "receive" {
                role = .receive(broadcaster: broadcaster(for: node, in: graph).flatMap { indexByID[$0] })
            } else if node.kind == "keyboard" {
                role = .keyboard
            } else if node.kind == "origamiDeviceTime" {
                role = .origamiDeviceTime
            } else if node.kind == StandardPatches.origamiTextInputInfo.kind {
                role = .textInputInfo
            } else if node.kind == "origamiKeyboard" {
                role = .origamiKeyboard
            } else if node.kind == "origamiMouse" {
                role = .origamiMouse
            } else if node.kind == StandardPatches.origamiTouches.kind {
                role = .origamiTouches
            } else if node.kind == "origamiSingleTouch" {
                role = .origamiSingleTouch
            } else if node.kind == "origamiTwoFinger" {
                role = .origamiTwoFinger
            } else if node.kind == StandardPatches.origamiVirtualTouch.kind {
                role = .origamiVirtualTouch
            } else if node.kind == StandardPatches.edgeSwipe.kind {
                role = .edgeSwipe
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
                if node.kind == "origamiImageInfo", port.id == "image", node.inputs["image"] == nil,
                   let layer = node.layerID, let view = layersByID[layer] {
                    return .literal(view.value(.image))
                }
                return .literal(registry.literal(for: port, of: node))
            }

            // Both a cable and an edited Layer override the original attachment.
            if node.readsAttachedLayer || node.kind == "scroll",
               let slot = ports.inputs.firstIndex(where: { $0.id == OrigamiLayerTarget.port }) {
                let live: Bool
                switch sources[slot] {
                case .cable: live = true
                case .literal: live = node.inputs[OrigamiLayerTarget.port] != nil
                }
                if live {
                    switch node.kind {
                    case "scroll": role = .cabledScroll(slot: slot)
                    case PatchKind.interaction:
                        role = .cabledInteraction(slot: slot, observesDescendants: node.observesDescendantTouches == true)
                    default: role = .cabledLayerInfo(slot: slot)
                    }
                }
            }
            if case .origamiHover = role, case .cable = sources[1] {
                role = .origamiHover(nil)
            }
            // A cable also overrides a Gesture's attached layer.
            if case let .origamiGesture(_?, layer, enabled) = role, case .cable = sources[layer] {
                role = .origamiGesture(attached: nil, layer: layer, enabled: enabled)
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
                origamiArithmetic: node.origamiArithmetic,
                origamiLogType: node.origamiLogType,
                jsonVectorSpace: node.origamiJSONVectorSpace.map { $0 == .displayP3 ? .displayP3 : .sRGB },
                importedMicrophone: node.kind == "origamiMicrophone" && node.origamiOrigin != nil,
                role: role,
                ports: ports,
                sources: sources,
                pulseOutputs: ports.outputs.indices.filter { ports.outputs[$0].type == .pulse },
                // A patch from an extension runs the script its definition has.
                script: node.script ?? registry.definition(node.kind)?.script,
                origamiScript: node.kind == PatchKind.javascript ? node.origamiScript : nil,
                repeatsLayer: repeatsLayer,
                frameSlot: frameSlot
            )
        }
        // Without the patch the screen keeps the document's size.
        if !usesInterfaceOrientation { interfaceOrientationState = .init() }
        feedback.removeAll(keepingCapacity: true)
        if graph.origamiFeedback == true || !expanded.feedbackOverrides.isEmpty {
            for (reader, node) in nodes.enumerated() {
                for (slot, source) in node.sources.enumerated() {
                    guard case let .cable(writer, output) = source, writer >= reader else { continue }
                    let input = PortRef(node: node.id, port: node.ports.inputs[slot].id)
                    if (graph.origamiFeedback == true) != expanded.feedbackOverrides.contains(input) {
                        feedback.append((reader, slot, writer, output))
                    }
                }
            }
        }
        instanceReaders = Set(nodes.compactMap { node -> LayerID? in
            switch node.role {
            case let .interaction(id, _, _), let .scenePick(id), let .sceneRead(id), let .drag3D(id),
                 let .textInput(id, _), let .swipe(id), let .tap(id), let .longPress(id),
                 let .pan(id), let .pinch(id), let .rotation(id), let .hover(id), let .origamiHover(id?),
                 // Each copy of a repeated scroll view scrolls by itself.
                 let .view(id, _, true), let .scroll(id): id
            case let .videoMetering(layer): layer
            case let .origamiGesture(attached?, _, _): attached
            default: nil
            }
        })
        var cabledNodes: Set<NodeID> = []
        var cabledReader = false
        var readsVideoInfo = false
        for node in nodes {
            switch node.role {
            case .cabledInteraction, .origamiGesture(nil, _, _), .origamiHover(nil): cabledNodes.insert(node.id)
            case .origamiVideoInfo:
                // A literal edit can also pick a different repeated layer without recompiling.
                readsVideoInfo = true
                if case .cable = node.sources[0] { cabledNodes.insert(node.id) }
            case .cabledLayerInfo, .cabledScroll:
                cabledNodes.insert(node.id)
                cabledReader = true
            default: break
            }
        }
        hasCabledTargets = !cabledNodes.isEmpty || readsVideoInfo
        // An edit keeps what a cabled Interaction observes until it runs again, as it keeps a
        // finger it is following.
        cabledTargets = keepingState ? cabledTargets.filter { cabledNodes.contains($0.key) } : [:]
        instanceCounts = instanceReaders.isEmpty && !hasCabledTargets ? [:] : resolved.instanceCounts()
        videoDrivers = [:]
        for node in nodes {
            guard case let .view(layer, _, _) = node.role,
                  let slot = node.ports.inputs.firstIndex(where: { $0.id == LayerProperty.time.rawValue }),
                  case let .cable(node: source, output: output) = node.sources[slot],
                  nodes[source].ports.outputs[output].id == "time" else { continue }
            let ports = nodes[source].ports.outputs
            if nodes[source].kind == "origamiVideoClock", let ended = ports.firstIndex(where: { $0.id == "ended" }) {
                let clock = nodes[source]
                let readsPlayer = clock.ports.inputs.indices.contains { slot in
                    guard clock.ports.inputs[slot].id == "playerTime", case .cable = clock.sources[slot] else { return false }
                    return true
                }
                videoDrivers[layer] = .clock(node: source, ended: ended, readsPlayer: readsPlayer)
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
        // A cabled Layer Info or Scroll may name any layer, or the root, from one frame to the next.
        if cabledReader {
            framedLayers.formUnion(layersByID.keys)
            framedLayers.insert(resolved.id)
        }
        laidOut = frames(in: resolved)
        scrollOwners = [:]
        mapOwners.removeAll(keepingCapacity: true)
        mapTurners.removeAll(keepingCapacity: true)
        mapTranslations.removeAll(keepingCapacity: true)
        mapProbes.removeAll(keepingCapacity: true)
        mapPinLayers.removeAll(keepingCapacity: true)
        // Follow the editable cables rather than names or saved IDs. A consumer of
        // the same patch outside the map still sees an ordinary flat loop.
        for cable in graph.connections where cable.from.port == "pinX" || cable.from.port == "pinY" {
            guard let pins = indexByID[cable.from.node], nodes[pins].kind == OrigamiMapPins.kind,
                  let child = byID[cable.to.node], child.kind == PatchKind.view, let pin = child.layerID,
                  let bounds = incoming[cable.from.node]?.first(where: { $0.to.port == "width" || $0.to.port == "height" }),
                  let map = byID[bounds.from.node]?.layerID, layersByID[map]?.children.contains(where: { $0.id == pin }) == true
            else { continue }
            mapPinLayers[pins] = (map, pin)
        }
        scrollViewports = [:]
        shownScrollViews = nil
        cabledScrolls = []
        navigateNodes = [:]
        navigation.liveTransitions.removeAll(keepingCapacity: true)
        frameSources.removeAll(keepingCapacity: true)
        for (index, node) in nodes.enumerated() {
            if let slot = node.frameSlot, case let .view(layer, _, _) = node.role {
                frameSources.append((index, slot, layer))
            }
            if node.kind == OrigamiMapView.kind,
               let slot = node.ports.inputs.firstIndex(where: { $0.id == "panning" }),
               case let .cable(source, _) = node.sources[slot], case let .pan(layer) = nodes[source].role {
                mapOwners[layer] = index
                for (slot, port) in node.ports.inputs.enumerated() {
                    guard case let .cable(source, output) = node.sources[slot] else { continue }
                    let from = nodes[source].ports.outputs.indices.contains(output) ? nodes[source].ports.outputs[output].id : ""
                    switch port.id {
                    case "origin", "unitX", "unitY":
                        if nodes[source].kind == "origamiConvertPosition" { mapProbes[source] = layer }
                    case "pinchRotation":
                        if case .pinch = nodes[source].role, from == "rotation" { mapTurners.insert(source) }
                    case "panTranslation":
                        if case .pan = nodes[source].role, from == "translation" { mapTranslations.insert(index) }
                    default: break
                    }
                }
            }
            switch node.role {
            case let .view(layer, _, true):
                if scrollOwners[layer] == nil { scrollOwners[layer] = index }
            case let .scroll(layer):
                guard scrollOwners[layer] == nil else { break }
                scrollOwners[layer] = index
                for (slot, port) in node.ports.inputs.enumerated() where port.id == "viewportWidth" || port.id == "viewportHeight" {
                    guard case let .cable(node: source, output: _) = node.sources[slot],
                          case let .view(viewport, _, _) = nodes[source].role, viewport != layer else { continue }
                    scrollViewports[layer] = viewport
                    break
                }
            case .cabledScroll:
                cabledScrolls.append(index)
            case let .navigate(layer):
                if let layer {
                    navigateNodes[layer, default: []].append(index)
                    if case .cable = node.sources[1] { navigation.liveTransitions[node.id] = layer }
                }
            default: break
            }
        }

        origamiLocationFeeders.removeAll(keepingCapacity: true)
        if nodes.contains(where: { $0.kind == "location" }), nodes.contains(where: { $0.kind == OrigamiLocation.kind }) {
            var otherReaders: Set<Int> = []
            for node in nodes {
                for (slot, source) in node.sources.enumerated() {
                    guard case let .cable(feeder, _) = source, nodes[feeder].kind == "location" else { continue }
                    let port = node.ports.inputs.indices.contains(slot) ? node.ports.inputs[slot].id : ""
                    if node.kind == OrigamiLocation.kind, port == "latitude" || port == "longitude" {
                        origamiLocationFeeders.insert(feeder)
                    } else {
                        otherReaders.insert(feeder)
                    }
                }
            }
            origamiLocationFeeders.subtract(otherReaders)
        }
        origamiCameraStreams = nodes.indices.filter { nodes[$0].kind == "origamiCameraStream" }
        origamiCameraFeeders.removeAll(keepingCapacity: true)
        if !origamiCameraStreams.isEmpty {
            var otherReaders: Set<Int> = []
            for node in nodes {
                for (slot, source) in node.sources.enumerated() {
                    guard case let .cable(feeder, output) = source, nodes[feeder].kind == "camera" else { continue }
                    let outputs = nodes[feeder].ports.outputs
                    let port = outputs.indices.contains(output) ? outputs[output].id : ""
                    let input = node.ports.inputs.indices.contains(slot) ? node.ports.inputs[slot].id : ""
                    if node.kind == "origamiCameraStream", port == "stream", input == "frame" {
                        origamiCameraFeeders.insert(feeder)
                    } else if port != "photo" {
                        // A photo already taken needs no camera; anything else read from it does.
                        otherReaders.insert(feeder)
                    }
                }
            }
            origamiCameraFeeders.subtract(otherReaders)
        }
        capabilities = Set(nodes.indices.compactMap {
            origamiLocationFeeders.contains($0) || origamiCameraFeeders.contains($0)
                ? nil : registry.definition(nodes[$0].kind)?.capability
        })
        hasNativeLocation = capabilities.contains(.location)
        mapHeadingRequested = false
        microphoneReaders.removeAll(keepingCapacity: true)
        if capabilities.contains(.microphone), nodes.contains(where: { $0.kind == "origamiMicrophone" }) {
            // Only a microphone used exclusively for imported metering can be gated.
            // A standalone patch, or even one other cable (including Enable), needs it always.
            var feeders: Set<Int> = []
            var independent = false
            for (index, node) in nodes.enumerated() {
                for (slot, source) in node.sources.enumerated() {
                    guard case let .cable(feeder, _) = source, nodes[feeder].kind == "microphone" else { continue }
                    if node.kind == "origamiMicrophone", (1...3).contains(slot) {
                        feeders.insert(feeder)
                        microphoneReaders.insert(index)
                    } else {
                        independent = true
                    }
                }
            }
            if !independent, !nodes.indices.contains(where: { nodes[$0].kind == "microphone" && !feeders.contains($0) }) {
                capabilities.remove(.microphone)
            }
        }
        hasNativeMicrophone = capabilities.contains(.microphone)
        if layersByID.values.contains(where: { $0.kind == .camera })
            || capabilities.contains(.faceTracking) || capabilities.contains(.handTracking) {
            capabilities.insert(.camera)
        }
        hasNativeCamera = capabilities.contains(.camera)
        // The camera an imported Camera asked for keeps running through the recompile; the
        // next frame's request decides whether it still does.
        if cameraFacing != nil { capabilities.insert(.camera) }

        outputs = nodes.map(\.initialOutputs)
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
        if !keepingState || !usesTrackpad { device["trackpad.touches"] = nil }
        usesOrigamiHover = false
        origamiGestureReaders.removeAll(keepingCapacity: true)
        origamiDragTouches.removeAll(keepingCapacity: true)
        hoverLayers.removeAll(keepingCapacity: true)
        usesMouse = false
        for (index, node) in nodes.enumerated() {
            switch node.role {
            case .origamiMouse: usesMouse = true
            case .origamiGesture: origamiGestureReaders.append(index)
            case let .hover(layer): hoverLayers.insert(layer)
            case .origamiHover: usesOrigamiHover = true
            default: break
            }
            if node.kind == "origamiDragPosition", let slot = node.ports.inputs.firstIndex(where: { $0.id == "down" }),
               case let .cable(writer, output) = node.sources[slot],
               nodes[writer].ports.outputs.indices.contains(output), nodes[writer].ports.outputs[output].id == "down" {
                switch nodes[writer].role {
                case .interaction(_, _, true), .cabledInteraction: origamiDragTouches.insert(writer)
                default: break
                }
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
                      before.origamiScript == node.origamiScript, before.ports.outputs == node.ports.outputs
                else { continue }
                outputs[index] = previousOutputs[old]
                states[index] = previousStates[old]
                wantsFrame[index] = previousWants[old]
                kept.insert(node.id)
                // Last inputs are deliberately not carried over: every patch evaluates once
                // after an edit, so changed literals and cables take effect.
            }
        }
        planCopies(byID, boundaries: boundaries, keepingState: keepingState, kept: kept)
        // A script that starts over is not waiting for what its old self asked.
        forgetScriptRequests { !kept.contains($0.target.node) }
        for (id, owner) in imageRequests where !kept.contains(owner.node) { forgetImageRequest(id) }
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
                } else if let sounds = state as? OrigamiSoundKitState {
                    // A Sound Kit that was deleted or started over is silent, as Origami's is.
                    effects.append(contentsOf: sounds.stopping(node.id))
                }
            }
        }
        // What was played and typed in views that are gone is forgotten with them.
        videos = videos.filter { layersByID[$0.key.layer] != nil }
        fieldText = fieldText.filter { layersByID[$0.key.layer] != nil }
        fieldsToClear = fieldsToClear.filter { layersByID[$0.layer] != nil }
        if let press = clearPress, layersByID[press.hit.layer] == nil { clearPress = nil }
    }

    /// Requests sent for Network Request patches and scripts that are still waited on: for tests.
    var openRequestCount: Int { openRequests.count }
    /// Answers that arrived and wait for their patch: for tests.
    var waitingResponseCount: Int { responses.count }

    /// Stops waiting for the scripts' requests that `gone` picks out; a late answer to one
    /// is then ignored.
    private func forgetScriptRequests(where gone: (ScriptOwner) -> Bool) {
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

    /// The Mac Viewer alone uses this for a native click or keystroke. Replays
    /// and mirrored touches go through `send`, without a review opportunity.
    package func sendFromViewer(_ event: InputEvent) {
        openURLs.markInput(at: pendingEvents.count)
        send(event)
    }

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
        typealias Listener = (owner: Int, kind: GestureArena.Kind)
        var gestures: [LayerID: [Listener]] = [:]
    }

    /// Scripts and Object Detection can write different numbers of values per port. Keep those
    /// loops as columns; expose the same view over ordinary rows without transposing them.
    private struct OutputLoop: RandomAccessCollection {
        let data: [[Value]]
        let port: Int
        let columnar: Bool
        var startIndex: Int { 0 }
        var endIndex: Int { columnar ? data[port].count : data.count }
        subscript(index: Int) -> Value { columnar ? data[port][index] : data[index][port] }
    }

    private func outputLoop(_ node: Int, _ port: Int) -> OutputLoop {
        OutputLoop(data: outputs[node], port: port, columnar: nodes[node].columnar)
    }

    /// What an input of a patch holds now: its stored value, or what its cable last brought.
    private func setting(_ index: Int, _ slot: Int, instance: Int = 0) -> Value? {
        guard slot < nodes[index].sources.count else { return nil }
        switch nodes[index].sources[slot] {
        case let .literal(value): return value
        case let .cable(from, output):
            let values = outputLoop(from, output)
            return values.isEmpty ? nil : values[instance % values.count]
        }
    }

    // Scroll eligibility and direction belong to the copy under the finger, not the first loop row.
    // An imported Origami Scroll also names its viewport, where it stands among the views under the finger.
    private func scrollTarget(_ hit: ResolvedLayer.Hit) -> (owner: Int, horizontal: Bool, threshold: Double?, viewport: LayerID?)? {
        let owner: Int
        let viewport: LayerID?
        if let known = scrollOwners[hit.layer] {
            owner = known
            viewport = scrollViewports[hit.layer]
        } else if let cabled = cabledScrolls.first(where: { namedLastRun($0, hit) }) {
            // A cabled Content Layer scrolls inside its parent as the last layout had it.
            owner = cabled
            let frames = laidOut[hit.layer] ?? []
            viewport = frames.indices.contains(hit.instance) ? frames[hit.instance].parent : nil
        } else {
            return nil
        }
        if case .view = nodes[owner].role {
            return (owner, shownScrollView(hit.layer, instance: hit.instance)?.value(.axis).textValue == "Horizontal", nil, nil)
        }
        func input(_ slot: Int) -> Value? { setting(owner, slot, instance: hit.instance) }
        guard input(9)?.boolValue != false else { return nil }
        let x = input(5)?.numberValue ?? -1, y = input(6)?.numberValue ?? -1
        if x < 0 || y < 0 { return (owner, input(0)?.textValue == "Horizontal", nil, nil) }
        guard x > 0 || y > 0 else { return nil }
        let locked: Bool
        if case let .object(options)? = input(4) {
            locked = options["DirectionalLockEnabled"]?.boolValue ?? true
        } else {
            locked = true
        }
        return (owner, y <= 0 && x > 0, locked ? 8 : 0, viewport)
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
                if origami { listen(layer, .origamiTouch) }
                else if setting(index, 0)?.boolValue != false { listen(layer, .touch) }
            case .cabledInteraction:
                // Each layer its rows named when it last ran; `observes` keeps each copy to its row.
                var heard: Set<LayerID> = []
                for case let layer? in cabledTargets[node.id] ?? [] where heard.insert(layer).inserted {
                    listen(layer, .origamiTouch)
                }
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

    /// The layers an imported Interaction, Layer Info or Scroll whose Layer input is cabled
    /// observed, read or scrolled when it last ran, one per row, nil for a name that matched
    /// no layer (and, for a Scroll, the root). Nil for a patch whose Layer is not cabled, or
    /// that has not run.
    public func cabledLayers(of node: NodeID) -> [LayerID?]? { cabledTargets[node] }

    package func scriptOrigin(_ node: NodeID) -> (component: ComponentID, patch: NodeID)? {
        expanded.scriptOrigins[node]
    }

    /// Whether an imported Interaction watches this copy of a layer: always when it is attached
    /// to the layer, and when its Layer is cabled only if that copy's row named the layer
    /// when it last ran.
    private func observes(_ owner: Int, _ hit: ResolvedLayer.Hit) -> Bool {
        guard case .cabledInteraction = nodes[owner].role else { return true }
        return namedLastRun(owner, hit)
    }

    /// Whether the row of a patch whose Layer input is cabled for this copy named the copy's
    /// layer when the patch last ran.
    private func namedLastRun(_ owner: Int, _ hit: ResolvedLayer.Hit) -> Bool {
        let targets = cabledTargets[nodes[owner].id] ?? []
        return targets.indices.contains(hit.instance) && targets[hit.instance] == hit.layer
    }

    /// Whether a copy of a scroll view is coasting, bouncing or settling on a page.
    private func isScrolling(_ hit: ResolvedLayer.Hit) -> Bool {
        let layer = hit.layer
        return nodes.indices.contains { index in
            switch nodes[index].role {
            case .view(layer, _, true), .scroll(layer): break
            case .cabledScroll where namedLastRun(index, hit): break
            default: return false
            }
            // A finger at rest on it leaves no speed; a flick, a bounce or a page settling does.
            guard states[index].indices.contains(hit.instance),
                  let state = states[index][hit.instance] as? ScrollState else { return false }
            if let physics = state.origami { return physics.isMoving }
            return max(abs(state.velocity), abs(state.velocityX), abs(state.velocityY)) > Runtime.caughtScrollSpeed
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
        options.beginsOnTurn = mapTurners.contains(index)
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
        // What imported Gestures observe makes those views interactive, as any listener does.
        let gestureLayers: Set<ResolvedLayer.Hit> = origamiGestureReaders.isEmpty ? [] : origamiGestureObserved()
        // A disabled copy must neither capture a press nor hide a listener behind it.
        func listeners(_ hit: ResolvedLayer.Hit) -> LazyFilterSequence<[TouchTargets.Listener]> {
            (targets.gestures[hit.layer] ?? []).lazy.filter { gesture in
                gesture.kind != .origamiTouch || (self.setting(gesture.owner, 0, instance: hit.instance)?.boolValue == true
                    && self.observes(gesture.owner, hit))
            }
        }
        // Native screens block touches even when empty. Origami takes the first
        // interactive branch instead: skip an imported screen only if nothing at
        // this point listens, keeping raw touches and gestures on the same screen.
        while let page = hits.firstIndex(where: { layersByID[$0.layer]?.isPage == true }) {
            let pageLayer = hits[page].layer
            let content = screenContents[pageLayer] ?? pageLayer
            let screenListens = !showsEveryScreen && hits[...page].contains { $0.layer == content }
                && navigation.touchBegan(id, onScreen: pageLayer)
            if !screenListens, layersByID[pageLayer]?.origamiTransform == true,
               !hits[...page].contains(where: { hit in
                   !listeners(hit).isEmpty || isTextField(hit) || scrollTarget(hit) != nil || gestureLayers.contains(hit)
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
        if !origamiGestureReaders.isEmpty, !OrigamiVirtualTouches.owns(id) {
            let (front, ancestors) = gestureHits(hits, targets: targets, observed: gestureLayers)
            origamiGestureTouches.begin(id, layer: front, ancestors: ancestors) {
                origamiPosition(point, layer: $0.layer, instance: $0.instance)
            }
        }
        // The first finger down, or the same finger come down again without lifting. A
        // virtual touch is only a touch: it neither focuses a field (which would ask the host
        // for a keyboard) nor keeps a finger from doing so.
        let virtual = OrigamiVirtualTouches.owns(id)
        if !virtual, arena.fingersDown.allSatisfy({ $0.id == id || OrigamiVirtualTouches.owns($0.id) }) {
            focusCandidate = (id, hits.first.flatMap { isTextField($0) ? $0 : nil }, point)
        }
        // The Clear layer's Interaction takes the first finger to come down on it.
        if !virtual, clearPress == nil, let field = hits.first, isTextField(field), resolved.isOnClearButton(point, of: field) {
            clearPress = (id, field)
        }
        // A Gesture's view is the target too, so scroll views beside it, not around it, keep out.
        let target = hits.first { !listeners($0).isEmpty || gestureLayers.contains($0) }
        // Handoff on a gesture of that view, or of a view it is in, lets the scroll views
        // inside it under the finger take part too: the innermost moves first and hands the
        // touch out at its end (a list in a sheet hands it to the sheet's Pan).
        let handsOff = target.map { target in
            hits.contains { hit in
                (hit == target || layersByID[hit.layer]?.contains(target.layer) == true)
                    && listeners(hit).contains { gestureCoordination($0.owner, instance: hit.instance).handoff }
            }
        } ?? false
        // A view a Gesture observes is in front of what is behind it, as in Origami, where the
        // touch lands on the topmost interactive view and the views it is in.
        let touched = hits.first { hit in
            listeners(hit).contains { gesture in
                if case .swipe = gesture.kind { true } else { gesture.kind.isRawTouch }
            } || gestureLayers.contains(hit)
        }
        var candidates: [GestureArena.Candidate] = []
        var seen: Set<LayerID> = []
        var caught = false
        func holds(_ hit: ResolvedLayer.Hit) -> Bool? {
            target.map {
                hit == $0 || (hit.layer != $0.layer && layersByID[hit.layer]?.contains($0.layer) == true)
                    || (handsOff && hit.layer != $0.layer && layersByID[$0.layer]?.contains(hit.layer) == true)
            }
        }
        for hit in hits {
            let holdsTarget = holds(hit)
            for gesture in listeners(hit) {
                if gesture.kind.isRawTouch {
                    if hit != touched {
                        let descendants = switch nodes[gesture.owner].role {
                        case .interaction(_, true, _), .cabledInteraction(_, true): true
                        default: false
                        }
                        guard descendants, let touched,
                              hit.layer != touched.layer, layersByID[hit.layer]?.contains(touched.layer) == true,
                              instanceCounts[hit.layer] == 1 || hit.instance == touched.instance else { continue }
                    }
                } else if holdsTarget != true { continue }
                candidates.append(gestureCandidate(gesture.owner, hit, gesture.kind))
            }
            // An imported Scroll takes the touch on its content, but a view that listens on
            // its viewport, or around it, keeps it as it keeps a scroll view it is in.
            if let scroll = scrollTarget(hit),
               holds(scroll.viewport.flatMap({ viewport in hits.first(where: { $0.layer == viewport }) }) ?? hit) != false,
               seen.insert(hit.layer).inserted {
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
        if !origamiDragTouches.isEmpty { parkTurnedOffDrags(id, hits: hits, targets: targets, observed: gestureLayers) }
    }

    /// A turned-off imported Drag is no touch target: the finger goes to what is behind it.
    /// Its Gesture still takes a held finger once turned on when the layers the finger came
    /// down on (the topmost interactive one and the interactive ones it is in) include its
    /// own, or any finger with no layer, Origami's empty path (`GesturePatch.cpp`,
    /// `Touch::doesHit`). Each such copy is told of the finger.
    private func parkTurnedOffDrags(_ id: Int, hits: ArraySlice<ResolvedLayer.Hit>, targets: TouchTargets,
                                    observed: Set<ResolvedLayer.Hit>) {
        var path: (ResolvedLayer.Hit?, [ResolvedLayer.Hit])?
        var dormant: [GestureArena.Candidate] = []
        for hit in hits {
            for listener in targets.gestures[hit.layer] ?? [] where listener.kind == .origamiTouch
                && origamiDragTouches.contains(listener.owner)
                && setting(listener.owner, 0, instance: hit.instance)?.boolValue != true && observes(listener.owner, hit) {
                if hit.layer != resolved.id {
                    let layers = path ?? gestureHits(hits, targets: targets, observed: observed)
                    path = layers
                    guard hit == layers.0 || layers.1.contains(hit) else { continue }
                }
                dormant.append(gestureCandidate(listener.owner, hit, .origamiTouch))
            }
        }
        if !dormant.isEmpty { arena.park(id: id, candidates: dormant) }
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
        if let press = clearPress, press.id == id {
            clearPress = nil
            // The Interaction's Tap: a finger nothing took that stayed within its slop.
            if let ended, !ended.wasTaken, ended.travelled <= GestureMetrics.origamiTapSlop {
                focus = press.hit
                fieldsToClear.insert(press.hit)
            }
        }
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
                  point.x <= Navigation.edgeWidth,
                  arena.fingersDown.allSatisfy({ OrigamiVirtualTouches.owns($0.id) }) else { return false }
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

    /// Like a touch, a wheel belongs to the first interactive branch, not a
    /// sibling behind it. A nested scroll view takes precedence over its map.
    package func wheelMap(at point: Point2) -> ResolvedLayer.Hit? {
        guard !mapOwners.isEmpty else { return nil }
        var hits = resolved.hits(at: point, options: .touch)[...]
        if let page = hits.firstIndex(where: { layersByID[$0.layer]?.isPage == true && layersByID[$0.layer]?.origamiTransform != true }) {
            hits = hits[...page]
        }
        guard hits.contains(where: { mapOwners[$0.layer] != nil }) else { return nil }
        let observed = origamiGestureReaders.isEmpty ? [] : origamiGestureObserved()
        let (front, ancestors) = gestureHits(hits, targets: touchTargets(), observed: observed)
        guard let front, scrollTarget(front) == nil else { return nil }
        if mapOwners[front.layer] != nil { return front }
        for hit in ancestors {
            if scrollTarget(hit) != nil { return nil }
            if mapOwners[hit.layer] != nil { return hit }
        }
        return nil
    }

    private func processEvents(dt: Double) {
        arena.beginFrame()
        keysPressed = []
        fieldChanged = []
        fieldSubmitted = []
        // A clear button tapped on the frame before empties its field now.
        for hit in fieldsToClear where !text(of: hit).isEmpty {
            fieldText[hit] = ""
            fieldChanged.insert(hit)
        }
        fieldsToClear = []
        scrollDelta = .zero
        mapScroll.removeAll(keepingCapacity: true)
        screenTouches.beginFrame()
        origamiGestureTouches.retain(screenTouches.down)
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
            // Before the edge swipe and the arena: nothing takes a touch from Touches. A lift
            // put off to the next frame below comes again then, and changes nothing twice.
            screenTouches.apply(event)
            if !origamiGestureReaders.isEmpty { sampleOrigamiGesture(event) }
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
                navigation.touchEnded(id)
            case let .touchCancelled(id):
                if begunThisTick.contains(id) { break events }
                arena.settle(canScroll: canScroll)
                arena.cancel(id: id)
                navigation.touchEnded(id)
                if focusCandidate?.id == id { focusCandidate = nil }
                if clearPress?.id == id { clearPress = nil }
            case let .touchForce(id, force):
                arena.press(id: id, force: OrigamiScreenTouches.force(force))
            case .touchDown, .touchMoved, .touchUp:
                break
            case let .keyDown(key):
                if !rawKeysDown.contains(where: { $0.utf8.elementsEqual(key.utf8) }) { rawKeysDown.append(key) }
                let name = Self.keyName(key)
                if keysDown.insert(name).inserted { keysPressed.insert(name) }
            case let .keyUp(key):
                rawKeysDown.removeAll { $0.utf8.elementsEqual(key.utf8) }
                let name = Self.keyName(key)
                if !rawKeysDown.contains(where: { Self.keyName($0) == name }) { keysDown.remove(name) }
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
                // A press from nothing held is a new one, whose pressure is still to come.
                if buttons.isEmpty || mouseButtons.isEmpty { mouseForce = nil }
                mouseButtons = buttons
                mousePoint = buttons.isEmpty ? nil : finite(point)
            case let .mouseForce(force):
                if !mouseButtons.isEmpty { mouseForce = OrigamiScreenTouches.force(force) }
            case let .scrollWheel(dx, dy, location):
                // Mouse reports only the last event, but a map must travel the full distance.
                scrollDelta = Point2(x: dx.clampedFinite, y: dy.clampedFinite)
                if scrollDelta != .zero, let point = location ?? mousePoint ?? hoverPoint,
                   let hit = wheelMap(at: point), let owner = mapOwners[hit.layer] {
                    let prior = mapScroll[owner]?[hit.instance] ?? .zero
                    mapScroll[owner, default: [:]][hit.instance] = finite(prior + scrollDelta)
                }
            }
            index += 1
        }
        openURLs.consumed(index)
        pendingEvents.removeFirst(index)

        // The touches Virtual Touch patches made last frame land now, after the host's, as
        // fingers: hit tested and offered to the arena like them, but never to the edge
        // swipe, Touches' record of the host's fingers, or a recording of the host's input.
        for change in virtualTouches.step() {
            switch change {
            case let .began(id, point):
                arena.settle(canScroll: canScroll)
                touchBegan(id, at: point)
            case let .moved(id, point):
                arena.move(id: id, to: point)
            case let .pressed(id, force):
                arena.press(id: id, force: force)
            case let .ended(id, point):
                arena.settle(canScroll: canScroll)
                touchEnded(id, at: point)
                navigation.touchEnded(id)
            }
        }

        if !origamiGestureReaders.isEmpty { prepareGestureFrame() }

        // What is under a still pointer can change as layers move, so this is asked every frame.
        if !picks.isEmpty { picks.removeAll(keepingCapacity: true) }
        if !origamiHoverHits.isEmpty { origamiHoverHits.removeAll(keepingCapacity: true) }
        if !origamiHoverObserved.isEmpty { origamiHoverObserved.removeAll(keepingCapacity: true) }
        if let hoverPoint, usesHover {
            let hits = resolved.hits(at: hoverPoint, options: .touch)
            if usesOrigamiHover { origamiHoverHits.formUnion(hits) }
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
        if restartPending { restart() }
        interactionRecording?(nil, dt)
        time += dt
        frameCount += 1
        let previousFocus = focus
        processEvents(dt: dt)
        var focusChanged = focus != previousFocus
        if !sceneFrames.isEmpty { sceneFrames.removeAll(keepingCapacity: true) }
        deviceEvents = pendingDeviceEvents
        pendingDeviceEvents = []
        let previousHardwareRequests = hardwareRequests
        hardwareRequests.removeAll(keepingCapacity: true)
        imageDetection.beginFrame()
        speechSynthesis.beginFrame()
        soundPlayback.removeAll(keepingCapacity: true)
        soundMeteringRequests.removeAll(keepingCapacity: true)
        videoMeteringRequests.removeAll(keepingCapacity: true)
        origamiMotionSources.removeAll(keepingCapacity: true)
        var locationRequested = hasNativeLocation
        mapHeadingRequested = false
        var microphoneRequested = hasNativeMicrophone
        // The player switched or let go of its camera: each Camera Stream item looks again
        // at whether the frames are of the camera it names.
        var reportedCamera: CameraFacing?
        if case let .number(facing)? = device["camera.facing"] { reportedCamera = OrigamiCameraStream.facing(facing) }
        cameraRecordingRequests.removeAll(keepingCapacity: true)
        cameraRecordingPending.removeAll(keepingCapacity: true)
        let cameraChanged = reportedCamera != runningCamera || !cameraImages.isEmpty || !cameraVideos.isEmpty
        runningCamera = reportedCamera
        browserChrome = nil
        // Keep only requests whose component copies still run this frame.
        waitingCopies.removeAll(keepingCapacity: true)
        if !scriptRequests.isEmpty {
            for owner in scriptRequests.values {
                if let copy = owner.target.copy { waitingCopies.insert(copy) }
            }
            for (id, response) in responses {
                guard let owner = scriptRequests.removeValue(forKey: id) else { continue }
                responses[id] = nil
                openRequests.remove(id)
                scriptReplies[owner.target, default: []].append((owner.row, ScriptReply(token: owner.token, response: response, id: id)))
            }
        }

        fieldsClearedBefore = fieldsCleared
        fieldsCleared = []

        var overrides: [LayerID: [LayerProperty: [Value]]] = [:]
        // What cables bring to view patches this frame, by layer and port id.
        var driven: [LayerID: [String: [Value]]] = [:]
        var drivenByInstance: [LayerID: [String: [Value]]] = [:]
        var repeats: [LayerID: Int] = [:]
        var scopedRows: [LayerID: [Range<Int>]] = [:]
        // Where each copy of a repeated scroll view has scrolled to, by layer and instance.
        var contentOffsets: [LayerID: [Value]] = [:]
        var stillActive = !pendingEvents.isEmpty
        var focusedKeyboard: KeyboardStatus?
        var interfaceOrientationClaimed = false
        let previousOrientation = interfaceOrientation
        lazy var deviceTime = self.origamiDeviceTime?()
        // Imported screens step their edge swipes and springs before the patches read
        // Progress, so this frame's values are already this frame's. The edge swipes read
        // the pointer as Origami's Mouse does: the first finger, else the mouse.
        if navigation.hasPages, !showsEveryScreen {
            let finger = arena.fingersDown.first?.current
            let point = finger ?? mousePoint ?? hoverPoint
            navigation.samplePointer(down: finger != nil || mouseButtons.first == .left,
                                     x: point.map { $0.x - origamiPointerOrigin.x } ?? 0, width: resolved.size.width)
            if navigation.beginTick(dt: dt) { stillActive = true }
        }

        // A frame reader can precede the view, or be the view itself.
        for (index, slot, layer) in frameSources {
            outputs[index] = frameRows(at: index, slot: slot, of: layer)
        }

        // Patches in imported bodies that run once per copy go through their copies in turn
        // (`planCopies`); every other patch runs once, in order.
        let program = copyProgram
        // Joined component inputs lose the boundaries of loops passed inside
        // each copy. Check those conversions against the new layout separately.
        var conversionCopies: [Int: [(copy: Int, inputs: [[Value]], rows: [[Value]])]] = [:]
        var conversionPaths = OrigamiSpatialConversion.Lookup()
        copyContext = nil
        var step = 0
        evaluation: while true {
            let index: Int
            if let program {
                guard step < program.count else { break evaluation }
                switch program[step] {
                case let .node(node):
                    index = node
                    step += 1
                case let .enter(run):
                    enterCopies(run)
                    step += 1
                    continue evaluation
                case let .leave(run):
                    if nextCopy(run) {
                        step = run.start
                    } else {
                        finishCopies(run, repeats: &repeats)
                        step += 1
                    }
                    continue evaluation
                }
            } else {
                guard step < nodes.count else { break evaluation }
                index = step
                step += 1
            }
            let node = nodes[index]

            // Gathered before this patch's pulses are cleared, so a patch cabled to itself
            // (a field's Submitted into its own Clear) reads its pulse from the last frame,
            // as any back edge does. Cleared after, it never saw it.
            let inputs = gatherInputs(at: index)

            // A pulse lasts one frame: it is cleared here, at the emitting patch's own turn,
            // so patches later in the order saw it this frame and back-edge readers see it
            // exactly once on the next.
            if node.columnar {
                for output in node.pulseOutputs {
                    for row in outputs[index][output].indices { outputs[index][output][row] = .pulse(false) }
                }
            } else if !node.pulseOutputs.isEmpty {
                for row in outputs[index].indices {
                    for output in node.pulseOutputs { outputs[index][row][output] = .pulse(false) }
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
                if let driver = videoDrivers[layer] {
                    let clock: Int
                    switch driver {
                    case let .clock(index, _, _), let .scrub(index, _): clock = index
                    }
                    if outputs[clock].count > 1 {
                        trimVideoFeedback(layer: layer, view: index, clock: clock, inputs: inputs, driven: &driven)
                    }
                }
                if scrolls {
                    // Each copy of a repeated scroll view scrolls by itself, with what its
                    // own row of each input brings.
                    let count = max(instanceCounts[layer] ?? 0, 1)
                    let properties = Runtime.scrollViewSettings
                    let slots = properties.map { property in node.ports.inputs.firstIndex { $0.id == property.rawValue } }
                    runScrolls(at: index, count: count, layer: { _ in layer }) { row, state, finger in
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
                evaluateInteraction(at: index, count: max(instanceCounts[layer] ?? 0, 1), enabled: inputs[0],
                                    origami: origami) { _ in layer }
            case let .cabledInteraction(slot, _):
                let targets = rowTargets(inputs[slot]) { max(self.instanceCounts[$0] ?? 0, 1) }
                // A copy whose row now names another layer lets go of the finger it followed.
                for (row, before) in (cabledTargets[node.id] ?? []).enumerated() {
                    guard let before, row >= targets.count || targets[row] != before else { continue }
                    arena.disableInteraction(owner: index, hit: .init(layer: before, instance: row))
                }
                cabledTargets[node.id] = targets
                evaluateInteraction(at: index, count: targets.count, enabled: inputs[0], origami: true) { targets[$0] }
            case let .scenePick(layer):
                evaluatePick(at: index, layer: layer, targets: inputs.first ?? [])
            case let .sceneRead(layer):
                outputs[index] = sceneRows(index, layer, inputs)
            case let .drag3D(layer):
                evaluateSceneDrag(index, layer, inputs)
            case let .scroll(layer):
                // One row per copy of the layer it scrolls, each from its own row of the inputs.
                let ports = node.ports.inputs
                runScrolls(at: index, count: max(instanceCounts[layer] ?? 0, 1), layer: { _ in layer }) { row, state, finger in
                    let single = zip(inputs, ports).map { loop, port in loop.isEmpty ? port.defaultValue : loop[row % loop.count] }
                    if single.count > 9, !single[9].boolValue {
                        stopScrolling(&state)
                        return (false, [])
                    } else if single.count > 11, single[5].numberValue >= 0, single[6].numberValue >= 0 {
                        return origamiScrollStep(&state, finger: finger, single: single, dt: dt)
                    } else {
                        // Only the first four slots match Scroll View. The rest configure Origami, not physics.
                        return scrollStep(&state, finger: finger, inputs: single.prefix(4), dt: dt)
                    }
                }
            case let .cabledScroll(slot):
                // Each row scrolls the layer its row of Content Layer names this frame
                // (ScrollPatch.cpp, `layerPatchIndexPathFromLoop`); an empty path, the root
                // here, or a name that matches no layer scrolls nothing.
                let root = resolved.id
                let targets = rowTargets(inputs[slot]) { max(self.instanceCounts[$0] ?? 0, 1) }.map { $0 == root ? nil : $0 }
                let before = cabledTargets[node.id] ?? []
                // A row that now names another layer, or none, lets go of the finger it followed.
                for (row, previous) in before.enumerated() {
                    guard let previous, row >= targets.count || targets[row] != previous else { continue }
                    arena.disableInteraction(owner: index, hit: .init(layer: previous, instance: row))
                }
                cabledTargets[node.id] = targets
                let ports = node.ports.inputs
                runScrolls(at: index, count: targets.count, layer: { targets[$0] }) { row, state, finger in
                    // ...and stops moving: the new layer starts at rest where the row was, with
                    // the page it was on, as a Scroll switched off and on again does.
                    if row < before.count, before[row] != targets[row] { stopScrolling(&state) }
                    var single = zip(inputs, ports).map { loop, port in loop.isEmpty ? port.defaultValue : loop[row % loop.count] }
                    if !single[9].boolValue {
                        stopScrolling(&state)
                        return (false, [])
                    }
                    // A layer that is not there, or was not in the last layout, keeps the
                    // outputs where they were, as Origami's Scroll skips it.
                    guard let target = targets[row], let frames = laidOut[target],
                          frames.indices.contains(row), frames[row].enabled else {
                        stopScrolling(&state)
                        return (false, [])
                    }
                    let frame = frames[row]
                    // The geometry is that layer's, measured every frame: its size, its anchor,
                    // the padding of its own layout and its parent's size (ScrollPatch.cpp
                    // reads `layerInfo.size`, `relativeTo`, Yoga's padding and the parent's
                    // size). A parent with no width or height, or none, leaves it at rest.
                    single[7] = .number(frame.parentWidth)
                    single[8] = .number(frame.parentHeight)
                    single[10] = .number(frame.width)
                    single[11] = .number(frame.height)
                    single[12] = .size(Size2(width: frame.paddingX, height: frame.paddingY))
                    single[13] = .point(Point2(x: frame.anchorX, y: frame.anchorY))
                    single[14] = .bool(true)
                    return origamiScrollStep(&state, finger: finger, single: single, dt: dt)
                }
            case let .layerSize(layer):
                outputs[index] = sizeRows(of: layer)
            case let .origamiLayerInfo(layer):
                outputs[index] = layerInfoRows(of: layer, firstFrame: frameCount == 1)
            case let .cabledLayerInfo(slot):
                let targets = rowTargets(inputs[slot]) { self.laidOutFrames(of: $0).count }
                cabledTargets[node.id] = targets
                outputs[index] = layerInfoRows(of: targets, firstFrame: frameCount == 1)
            case let .videoTime(layer):
                outputs[index] = videoRows(of: layer, asking: frameCount)
            case let .videoMetering(layer):
                // A component body runs once per copy. Outside it the reader sees
                // the whole loop, just like the attached Video Time patch.
                guard let layer else {
                    outputs[index] = [[.text("")]]
                    states[index] = []
                    break
                }
                let first = ResolvedLayer.Hit(layer: layer, instance: copyContext?.instance ?? 0)
                let count = copyContext == nil ? max(instanceCounts[layer] ?? 0, 1) : 1
                if outputs[index].count != count || (states[index].first ?? nil) as? ResolvedLayer.Hit != first {
                    outputs[index] = (0..<count).map { [OrigamiVideoMetering.reference(layer, instance: first.instance + $0)] }
                    states[index] = [first]
                }
            case .origamiVideoInfo:
                let targets = rowTargets(inputs[0]) { max(self.instanceCounts[$0] ?? 0, 1) }
                if case .cable = node.sources[0] { cabledTargets[node.id] = targets }
                outputs[index] = videoInfoRows(targets: targets, asking: frameCount)
            case let .navigate(layer):
                // Inputs: go, style, response, origamiTiming, edgeSwipe, material, startsPresented.
                let edgeSwipe = inputs.count > 4 ? (inputs[4].first?.boolValue ?? true) : true
                let style = Navigation.Style.named(inputs[1].first?.textValue ?? "") ?? .push
                let origamiTiming = inputs[3].first?.boolValue == true
                let material = inputs.count > 5 ? (inputs[5].first?.boolValue ?? false) : false
                let imported = material || (origamiTiming && (style == .push || style == .modal || style == .replace))
                if let layer {
                    // Starts Presented is read when the prototype starts, before Go, as
                    // ios.Screen's Switch takes its Start State flip before Present. An
                    // imported material.Screen's Start State picks between its two switches
                    // (material.Screen.diamond, State State): until either is pulsed it is
                    // the screen's presence, and a change shows or hides it at once.
                    let starts = inputs.count > 6 ? (inputs[6].first?.boolValue ?? false) : false
                    let changed = navigation.noteStartState(layer, starts)
                    // A prototype previewed from a later screen starts there alone, as
                    // `Navigation.start(at:screens:navigates:)` does.
                    let opening = startPage == nil || startPage == navigation.pages.first
                    if frameCount == 1 ? (starts && opening) : (material && changed && !navigation.hasNavigated(layer)) {
                        if starts {
                            navigation.presentAtRest(layer, style: style, origamiTiming: origamiTiming, edgeSwipe: edgeSwipe,
                                                     material: material, source: node.id)
                        } else {
                            navigation.dismissAtRest(layer)
                        }
                        if imported { refreshNavigateOutputs(for: layer, before: index) }
                        stillActive = true
                    }
                    navigation.setEdgeSwipe(edgeSwipe, for: layer, from: node.id)
                    let live = navigation.liveTransitions[node.id] == layer
                    if live { navigation.selectTransition(style, for: layer, from: node.id) }
                    let present = inputs[0].contains(where: \.pulseValue)
                    if present {
                        navigation.go(to: layer, style: style, response: inputs[2].first?.numberValue ?? Navigation.defaultResponse,
                                      origamiTiming: origamiTiming, edgeSwipe: edgeSwipe, material: material,
                                      source: node.id)
                        stillActive = true
                    }
                    if live || (present && imported) {
                        if navigation.stepScreen(layer, from: node.id, dt: dt) { stillActive = true }
                        if present { refreshNavigateOutputs(for: layer, before: index) }
                    }
                }
                outputs[index] = navigateOutput(layer: layer, imported: imported)
            case .navigateBack, .dismiss:
                // Inputs: go, response. Outputs: can go back, arrived.
                let dismiss = inputs[0].contains(where: \.pulseValue)
                let response = inputs[1].first?.numberValue ?? Navigation.defaultResponse
                var wentBack = false
                if case let .dismiss(owner, source) = node.role {
                    let navigate = nodes[source].id
                    if let owner {
                        // Dismiss reads the selector on the pulse frame and while
                        // leaving, so its Arrived pulse sees the selected track.
                        // A new Present reverses the exit before either track steps.
                        let live = navigation.liveTransitions[navigate] == owner
                        if dismiss || (live && !navigation.presented(of: owner) && setting(source, 0)?.pulseValue != true) {
                            if live {
                                let style = Navigation.Style.named(setting(source, 1)?.textValue ?? "") ?? .push
                                navigation.selectTransition(style, for: owner, from: navigate)
                            }
                            if dismiss { navigation.dismissImported(owner, from: navigate, response: response) }
                            if navigation.stepScreen(owner, from: navigate, dt: dt) { stillActive = true }
                            if dismiss { refreshNavigateOutputs(for: owner, before: index) }
                        }
                        wentBack = navigation.dismissed.contains(navigate)
                    }
                } else {
                    if dismiss {
                        let imported = navigation.current.flatMap { navigation.isOrigamiTimed($0) ? $0 : nil }
                        navigation.back(response: response)
                        if let imported {
                            if navigation.stepScreen(imported, from: nil, dt: dt) { stillActive = true }
                            refreshNavigateOutputs(for: imported, before: index)
                        }
                    }
                    if case .wentBack = navigation.event { wentBack = true }
                }
                if dismiss { stillActive = true }
                outputs[index] = [[.bool(navigation.canGoBack), .pulse(wentBack)]]
            case let .textInput(layer, parent):
                var count: Int?
                if inputs.count > 5 {
                    // Like the view's other inputs, a loop on Set Text can repeat the field.
                    func lifted(_ count: Int, _ loop: [Value]) -> Int {
                        count == 0 || loop.isEmpty ? 0 : max(count, loop.count)
                    }
                    let controls = inputs.reduce(1, lifted)
                    if controls != 1 { repeats[layer] = controls }
                    let inherited = parent.map { id in
                        let copies = repeats[id] ?? 1
                        return driven[id]?.values.reduce(copies, lifted) ?? instanceCounts[id] ?? copies
                    } ?? 1
                    let own = driven[layer]?.values.reduce(controls, lifted) ?? controls
                    count = inherited > 1 ? inherited : own
                }
                evaluateTextInput(at: index, layer: layer, inputs: inputs, count: count,
                                  secureText: driven[layer]?[LayerProperty.secureText.rawValue],
                                  focusChanged: &focusChanged, keyboard: &focusedKeyboard)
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
                let targets: [LayerID?]?
                let count: Int
                if let layer {
                    targets = nil
                    count = max(instanceCounts[layer] ?? 0, 1, enabled.count)
                } else {
                    let rows = rowTargets(inputs[1]) { max(self.instanceCounts[$0] ?? 0, 1) }
                    cabledTargets[node.id] = rows
                    targets = rows
                    count = rows.count
                }
                if outputs[index].count != count {
                    outputs[index] = Array(repeating: [.bool(false), .point(.zero)], count: count)
                }
                for row in 0..<count {
                    let position = origamiHoverPosition(layer, targets: targets, row: row, enabled: enabled)
                    outputs[index][row][0] = .bool(position != nil)
                    outputs[index][row][1] = .point(position ?? .zero)
                }
            case let .origamiGesture(attached, layer, enabled):
                if evaluateOrigamiGesture(at: index, attached: attached, layers: inputs[layer], enabled: inputs[enabled], dt: dt) {
                    stillActive = true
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
            case .origamiTouches:
                outputs[index] = [[virtualTouches.listed(after: screenTouches.value(
                    origin: origamiPointerOrigin, buttons: mouseButtons, mousePoint: mousePoint, mouseForce: mouseForce))]]
                // A touch that lifted in the frame it came down is cleared in the next.
                if screenTouches.holdsLifted { stillActive = true }
            case .origamiSingleTouch:
                let touch = arena.fingersDown.first
                outputs[index][0][0] = .bool(touch != nil)
                outputs[index][0][1] = .point(touch.map { $0.current - origamiPointerOrigin } ?? .zero)
            case .origamiVirtualTouch:
                virtualTouches.add(node: node.id, copy: copyContext?.id, downs: inputs[0],
                                   positions: inputs[1], forces: inputs[2])
            case .edgeSwipe:
                // The pointer as imported screens' edge swipes read it: the first finger, else
                // the left button, from the screen's centre. It takes no touch.
                let finger = arena.fingersDown.first?.current
                let point = finger ?? mousePoint ?? hoverPoint
                if EdgeSwipe.evaluate(inputs, down: finger != nil || mouseButtons.first == .left,
                                      x: point.map { $0.x - origamiPointerOrigin.x } ?? 0,
                                      width: resolved.size.width, clock: time,
                                      rows: &outputs[index], states: &states[index]) { stillActive = true }
            case .origamiTwoFinger:
                outputs[index] = [[
                    .bool(twoFinger.active),
                    .number(twoFinger.currentScale.clampedFinite),
                    .number(twoFinger.currentRotation.clampedFinite),
                    .number(twoFinger.currentX.clampedFinite),
                    .number(twoFinger.currentY.clampedFinite),
                ]]
            case .device where node.kind == "origamiDeviceInfo":
                let profile = OrigamiDeviceProfile.byName[inputs[0].first?.textValue ?? ""] ?? .unknown
                profile.read(into: &outputs[index][0], size: orientedScreenSize,
                             rotation: inputs[1].first?.textValue, device: device)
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
                    } else if resolvedKey == "device.identifier" {
                        row[slot] = .text(StandardPatches.previewIdentifier(for: document))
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
            case .origamiOpenURL:
                if openURLs.evaluate(inputs, rows: &outputs[index], states: &states[index]) { stillActive = true }
            case .origamiWebSocket:
                if evaluateOrigamiWebSocket(node.kind, inputs, node.ports, rows: &outputs[index], states: &states[index]) {
                    stillActive = true
                }
            case .origamiBluetooth:
                if evaluateOrigamiBluetooth(node.kind, inputs, node.ports, rows: &outputs[index], states: &states[index]) {
                    stillActive = true
                }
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
            case .origamiDeviceButtons:
                outputs[index][0][0] = OrigamiDeviceButtons.back(events: deviceEvents, keysPressed: keysPressed)
            case .origamiMotion:
                OrigamiMotionSource.read(inputs, device: device, requested: &origamiMotionSources, rows: &outputs[index])
                if !origamiMotionSources.isEmpty { stillActive = true }
            case .origamiBrowserChrome:
                browserChrome = OrigamiBrowserChrome(inputs)
            case .origamiInterfaceOrientation:
                // RendererPatchInfo keeps the first patch in a frame whose Start In is valid.
                if !interfaceOrientationClaimed, let settings = OrigamiInterfaceOrientation.Settings(inputs) {
                    interfaceOrientationClaimed = true
                    let reading = device["device.orientation"].flatMap { OrigamiInterfaceOrientation(deviceDegrees: $0.numberValue) }
                    interfaceOrientationState.step(settings, device: reading)
                }
            case let .origamiPhoto(kind):
                if states[index].first as? Int != photoRevision || lastInputs[index] != inputs {
                    outputs[index] = origamiPhotoLibrary.columns(kind, inputs: inputs)
                    states[index] = [photoRevision]
                }
            case let .imageDetection(kind):
                outputs[index] = imageDetection.evaluate(kind, node: mediaID(at: index), inputs: inputs, in: resolved)
                if imageDetection.isEnabled { stillActive = true }
            case .origamiDeviceTime:
                let enabled = inputs[0].contains(where: \.boolValue)
                let reading = enabled ? deviceTime : nil
                outputs[index][0][0] = .number(reading?.seconds ?? 0)
                outputs[index][0][1] = .number(reading?.milliseconds ?? 0)
                wantsFrame[index] = enabled
            case .textInputInfo:
                outputs[index] = [OrigamiTextInputStatus.outputs(publishedTextInputStatus)]
            case .origamiKeyboard:
                let keys = inputs[0]
                if outputs[index].count != keys.count {
                    outputs[index] = Array(repeating: [.bool(false)], count: keys.count)
                }
                for (row, value) in keys.enumerated() {
                    let key = value.textValue
                    let down = !key.isEmpty && rawKeysDown.contains { $0.utf8.elementsEqual(key.utf8) }
                    outputs[index][row][0] = .bool(down)
                    if down { stillActive = true }
                }
            case let .patch(definition):
                if node.kind == StandardPatches.origamiSpeechSynthesis.kind {
                    outputs[index] = speechSynthesis.rows(node: mediaID(at: index), inputs: inputs)
                    break
                }
                if node.kind == OrigamiSoundPlayback.kind {
                    let frame = OrigamiSoundPlayback.evaluate(inputs, node: mediaID(at: index), status: soundStatus)
                    outputs[index] = frame.rows
                    soundPlayback += frame.playback
                    wantsFrame[index] = frame.wantsNextFrame
                    break
                }
                if node.kind == OrigamiSoundPlayback.rawDataKind {
                    // Raw Data is queued only on a frame it changed, or the patch had no rows
                    // (`isDirtyAtLoopIndex(AudioRawData, 0)`: a dirty port or a new loop index).
                    // The last Raw Data is kept beside the copy's player id (`mediaID`), so an
                    // edit to another input does not queue the same bytes again.
                    let player = mediaID(at: index)
                    while states[index].count < 2 { states[index].append(nil) }
                    let fresh = outputs[index].isEmpty || states[index][1] as? [Value] != inputs.first
                    states[index][1] = inputs.first
                    let frame = OrigamiSoundPlayback.evaluateStream(inputs, node: player, fresh: fresh)
                    outputs[index] = frame.rows
                    soundPlayback += frame.playback
                    wantsFrame[index] = frame.wantsNextFrame
                    break
                }
                if node.kind == OrigamiAudioMetering.kind {
                    // Read the last measurements and renew requests while the meter tracks a player.
                    let frame = OrigamiAudioMetering.evaluate(
                        inputs, previous: outputs[index], dropped: (states[index].first ?? nil) as? [Int] ?? [],
                        videoMetering: videoMetering
                    ) { soundStatus[$0]?.metering }
                    outputs[index] = frame.rows
                    states[index] = [frame.dropped]
                    soundMeteringRequests.formUnion(frame.requests)
                    videoMeteringRequests.formUnion(frame.videoRequests)
                    wantsFrame[index] = frame.wantsNextFrame
                    break
                }
                if node.kind == OrigamiLocation.kind {
                    // Every frame, as Origami evaluates it: a new reading wakes the runtime
                    // (`setDevice`), and a row that picks the device asks for it this frame.
                    func wired(_ slot: Int) -> Bool {
                        guard node.sources.indices.contains(slot), case let .cable(source, _) = node.sources[slot] else { return false }
                        return !origamiLocationFeeders.contains(source)
                    }
                    let frame = OrigamiLocation.evaluate(inputs, wired: (wired(1), wired(2)), device: device)
                    outputs[index] = frame.rows
                    if frame.needsDevice { locationRequested = true }
                    break
                }
                if node.kind == "origamiConvertPosition" {
                    outputs[index] = spatialConversionRows(inputs, at: index, paths: &conversionPaths,
                                                           firstFrame: frameCount == 1, copy: copyContext?.instance)
                    if let copy = copyContext?.instance, !stillActive, frameCount > 1 {
                        conversionCopies[index, default: []].append((copy, inputs, outputs[index]))
                    }
                    // The first frame has no laid-out tree, so the next frame is asked for.
                    wantsFrame[index] = frameCount == 1
                    break
                }
                if node.kind == "origamiImageInfo" {
                    evaluateImageURL(at: index, inputs: inputs)
                    break
                }
                if node.kind == "origamiResourceInfo" {
                    outputs[index] = StandardPatches.origamiImageInfoRows(inputs, forLayer: false, host: pictureMetadata)
                    break
                }
                // A pulse that arrives two frames running is two pulses, though the inputs
                // look the same as last frame: two taps a frame apart count twice.
                let pulsed = inputs.contains { $0.contains(where: \.pulseValue) }
                // Boolean inputs lose the pulse marker during coercion. A feedback cable
                // or Delay 1 carries a previous frame's value, not a fresh event.
                let forced = node.trigger.map { source in
                    source.node < index && nodes[source.node].kind != "origamiDelayOne"
                        && nodes[source.node].ports.outputs[source.output].type == .pulse
                        && outputLoop(source.node, source.output).contains(where: \.pulseValue)
                } ?? false
                if !mapScroll.isEmpty, let deltas = mapScroll[index] {
                    for (instance, delta) in deltas {
                        if let copyContext, copyContext.instance != instance { continue }
                        let row = copyContext == nil ? instance : 0
                        guard states[index].indices.contains(row), var map = states[index][row] as? OrigamiMapView.State else { continue }
                        map.wheel = delta
                        states[index][row] = map
                        wantsFrame[index] = true
                    }
                }
                let isMapView = node.kind == OrigamiMapView.kind
                if isMapView {
                    // A map row that shows the user location is handed the device's fix, or
                    // none while location is not allowed or read, and runs when it changes.
                    for row in states[index].indices {
                        guard var map = states[index][row] as? OrigamiMapView.State, map.locates,
                              map.updateLocation(from: device) else { continue }
                        states[index][row] = map
                        wantsFrame[index] = true
                    }
                }
                if wantsFrame[index] || pulsed || forced || lastInputs[index] != inputs ||
                    (cameraChanged && node.kind == "origamiCameraStream") ||
                    (!snapshotResults.isEmpty && node.kind == OrigamiSnapshot.kind) ||
                    (!scriptReplies.isEmpty && scriptReplies[ScriptTarget(node: node.id, copy: copyContext?.id)] != nil) {
                    evaluate(definition, at: index, inputs: inputs, dt: dt, triggerForcedDirty: forced)
                }
                // Read before the next copy swaps these slots out, including on cache hits.
                if node.kind == "origamiCameraStream" {
                    for case let state as OrigamiCameraStream.State in states[index] {
                        if let active = state.recording.active { cameraRecordingRequests[active.id] = active.facing }
                        if let pending = state.recording.pending { cameraRecordingPending.insert(pending.id) }
                    }
                }
                // Count actual rows even on a cache hit. Any empty input empties the patch;
                // an enabled row with no reading yet still needs the first sample.
                if !microphoneRequested, !microphoneReaders.isEmpty, microphoneReaders.contains(index),
                   OrigamiMicrophone.requestsDevice(inputs, rows: outputs[index].indices) {
                    microphoneRequested = true
                }
                // Location runs while any row of a map asks for it, as Location Override's do.
                if isMapView, !mapHeadingRequested {
                    for case let map as OrigamiMapView.State in states[index] where map.locates {
                        locationRequested = true
                        if map.tracksHeading {
                            mapHeadingRequested = true
                            break
                        }
                    }
                }
                if node.kind == PatchKind.button, pressedControls.remove(node.id) != nil {
                    for row in outputs[index].indices where !outputs[index][row].isEmpty { outputs[index][row][0] = .pulse(true) }
                }
                if !mapPinLayers.isEmpty, let layers = mapPinLayers[index],
                   let pins = states[index].first as? OrigamiMapPins.State {
                    if copyContext == nil {
                        scopedRows[layers.pin] = pins.ranges
                        // Annotations is itself a loopable Map View input in Origami.
                        if pins.sources.count > 1, repeats[layers.map] != 0 {
                            repeats[layers.map] = max(repeats[layers.map] ?? 1, pins.sources.count)
                        }
                    } else {
                        // finishCopies joins the copies' rows in order and truncates
                        // the result. Keep empty slices, including those past the cap.
                        let start = scopedRows[layers.pin]?.last?.upperBound ?? 0
                        let limit = StandardPatches.origamiLoopLimit
                        if pins.ranges.isEmpty {
                            scopedRows[layers.pin, default: []].append(start..<start)
                        } else {
                            for range in pins.ranges {
                                let lower = min(start + range.lowerBound, limit)
                                let upper = min(start + range.upperBound, limit)
                                scopedRows[layers.pin, default: []].append(lower..<upper)
                            }
                        }
                    }
                }
                // Inside a copy, the rows of every copy decide it (`finishCopies`).
                if let layer = node.repeatsLayer, copyContext == nil {
                    let count = outputs[index].count
                    let known = repeats[layer]
                    repeats[layer] = (known == 0 || count == 0) ? 0 : max(known ?? 1, count)
                }
            case .unknown:
                break
            }

            lastInputs[index] = inputs
            if wantsFrame[index] { stillActive = true }
            if node.pulseOutputs.contains(where: { outputLoop(index, $0).contains(where: \.pulseValue) }) {
                stillActive = true
            }
        }

        if !cameraImages.isEmpty { cameraImages.removeAll(keepingCapacity: true) }
        if !cameraVideos.isEmpty { cameraVideos.removeAll(keepingCapacity: true) }
        if !snapshotResults.isEmpty { dropSnapshotResults() }

        // Which camera, at what Quality, follows the inputs every Camera Stream saw this
        // frame: the camera first, so a switch starts with the Quality that follows it.
        if !origamiCameraStreams.isEmpty || cameraFacing != nil || cameraRequestUnsent {
            let request = OrigamiCameraStream.request(origamiCameraStreams.compactMap { lastInputs[$0] })
            if request?.facing != cameraFacing || cameraRequestUnsent {
                cameraFacing = request?.facing
                effects.append(.cameraFacing(cameraFacing))
            }
            if request?.quality != cameraQuality || cameraRequestUnsent {
                cameraQuality = request?.quality
                effects.append(.cameraQuality(cameraQuality))
            }
            cameraRequestUnsent = false
            // Only an item that asks for a camera starts it.
            let wanted = hasNativeCamera || request != nil
            if wanted != capabilities.contains(.camera) {
                if wanted { capabilities.insert(.camera) } else { capabilities.remove(.camera) }
            }
        }

        // Origami commits backwards edges for the next frame. Compare what the reader
        // actually saw, including row count and coercion, without making another input loop.
        for edge in feedback where !stillActive {
            guard let seen = lastInputs[edge.reader]?[edge.slot] else { continue }
            let rows = outputLoop(edge.source, edge.output)
            let port = nodes[edge.reader].ports.inputs[edge.slot]
            stillActive = seen.count != rows.count || rows.indices.contains { row in
                let value = rows[row].coerced(to: port.type) ?? port.defaultValue
                return !StandardPatches.DelayState.same(value, seen[row])
            }
        }
        if arena.needsFrames { stillActive = true }
        if virtualTouches.needsFrame { stillActive = true }
        if usesTwoFinger, twoFinger.active { stillActive = true }
        // TrackpadPatch schedules the next frame while down, including the frame that clears it.
        if usesTrackpad, case let .array(fingers)? = device["trackpad.touches"], !fingers.isEmpty { stillActive = true }
        if !keysPressed.isEmpty { stillActive = true }
        if !deviceEvents.isEmpty { stillActive = true }

        // Put each field's edited text on the resolved tree, not into a loop: typing
        // must never decide how many times a repeated field appears.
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
                // An imported screen stays put and its content slides and fades, as in Origami.
                let moving = screenContents[page] ?? page
                if placement.offset != .zero { overrides[moving, default: [:]][.position] = [.point(placement.offset)] }
                if placement.opacity != 1 { overrides[moving, default: [:]][.opacity] = [.number(placement.opacity)] }
            }
        }
        if usesInterfaceOrientation {
            if !interfaceOrientationClaimed { interfaceOrientationState = .init() }
            // A Device Info earlier in the graph saw the previous size.
            if previousOrientation != interfaceOrientation && usesOrigamiDeviceInfo { stillActive = true }
            // A cable on the screen's size still wins.
            let orientedSize = orientedScreenSize
            if orientedSize != document.screen.value(.size).sizeValue {
                overrides[expanded.screen.id, default: [:]][.size] = [.size(orientedSize)]
            }
        }
        for (layer, ports) in driven { apply(ports, to: layer, in: &overrides) }
        for clone in cloneLayers { repeats[clone] = cloneCopies[clone] ?? 1 }
        mapPinScopes = scopedRows
        var tree = ResolvedLayer(expanded.screen, loops: overrides, repeats: repeats, scopedRows: scopedRows)
        if !cloneLayers.isEmpty {
            countClones(in: &tree, loops: overrides, repeats: &repeats, scopedRows: scopedRows)
        }
        if navigation.hasPages, !showsEveryScreen {
            // Presentation order can differ from the layer list after a second push.
            let drawn = navigation.drawnStack
            let moving = navigation.movingOrder
            if let moving {
                for entry in moving.dropFirst() { tree.bringPageToFront(entry.page) }
            } else {
                for entry in drawn.dropFirst() { tree.bringPageToFront(entry.page) }
            }
            if let front = navigation.front { tree.bringPageToFront(front) }
            // A sheet and any screens pushed over it cover the tab bar too.
            var covering = navigation.pages.filter(navigation.coversEverything)
            if let moving, let sheet = moving.firstIndex(where: { covering.contains($0.page) }) {
                for entry in moving[sheet...].dropFirst() where !covering.contains(entry.page) {
                    covering.append(entry.page)
                }
            } else if let sheet = drawn.firstIndex(where: { $0.style == .modal }) {
                for entry in drawn[sheet...].dropFirst() where entry.style != .modal {
                    covering.append(entry.page)
                }
            }
            if !covering.isEmpty { tree.liftToTop(covering) }
            // An imported ios.Screen draws its own Push backdrop and edge shadow, which
            // follow its spring's Progress and which way it is going.
            for index in tree.children.indices where tree.children[index].isPage {
                let page = tree.children[index].id
                if let push = navigation.importedPush(of: page) {
                    var decoration = ImportedPush(progress: push.progress, presenting: push.presenting)
                    if let content = screenContents[page], case let .point(offset)? = overrides[content]?[.position]?.first {
                        decoration.edge = offset.x
                    }
                    tree.children[index].importedPush = decoration
                } else if screenContents[page] != nil, let entry = drawn.last(where: { $0.page == page }) {
                    // At rest the backdrop remains behind transparent content. The initial
                    // page has no presenting patch, so read its own Navigate settings.
                    let decorated: Bool
                    if entry.rank == 0, let source = navigateNodes[page]?.first, let inputs = lastInputs[source] {
                        decorated = inputs[3].first?.boolValue == true && inputs[5].first?.boolValue != true
                            && Navigation.Style.named(inputs[1].first?.textValue ?? "") == .push
                    } else {
                        decorated = entry.origamiTiming && !entry.material && entry.style == .push
                    }
                    if decorated {
                        tree.children[index].importedPush = ImportedPush(progress: 1, presenting: true)
                    }
                }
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
        let previousPointerOrigin = origamiPointerOrigin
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
        fieldCaret.step(editing: focus, at: time)
        if let focus {
            switch resolved.markEditing(focus, caretOpacity: fieldCaret.opacity) {
            case nil:
                // The field went away.
                self.focus = nil
            case .animatedCaret?:
                // Its Repeating Animation asks for every frame while Editing is on.
                stillActive = true
            case .field?:
                break
            }
        }
        // A press on a clear button that has gone (the field, or the button) is let go.
        if let press = clearPress, !resolved.markClearPressed(press.hit) { clearPress = nil }
        // An imported iOS Text Field measures its text against its Text Container as Layer
        // Info last saw it, once its clear button is settled for the frame. A width that is
        // not yet the laid-out one is reported on the next frame, so that frame is drawn.
        if hasImportedFields {
            let measured = resolved.measureFields(from: fieldInfoWidths)
            fieldInfoWidths = measured.widths
            if measured.changed { stillActive = true }
        }
        // Keyboard Info can precede any field in the graph. Publish the final responder’s
        // settings together for the next frame, including a dismissal or a removed field.
        if focusedKeyboard?.field != focus { focusedKeyboard = nil }
        if keyboardStatus != focusedKeyboard {
            keyboardStatus = focusedKeyboard
            stillActive = true
        }
        // A field focused without a Text Input patch, or after its patch ran, asks for the
        // default keyboard; a dismissed or removed one clears the status.
        if textInputStatus?.field != focus {
            textInputStatus = focus.map { OrigamiTextInputStatus(field: $0, keyboardType: nil) }
        }
        if publishedTextInputStatus != textInputStatus {
            publishedTextInputStatus = textInputStatus
            stillActive = true
        }
        // The tree is final for this frame: scroll views are found in it again when asked.
        shownScrollViews = nil
        // Only attached readers need another tick. A missing layer still has one idle row.
        if !instanceReaders.isEmpty || hasCabledTargets {
            let counts = resolved.instanceCounts()
            func changed(_ layer: LayerID) -> Bool { max(counts[layer] ?? 0, 1) != max(instanceCounts[layer] ?? 0, 1) }
            if !stillActive {
                stillActive = instanceReaders.contains(where: changed)
                    || cabledTargets.values.contains { $0.contains { $0.map(changed) ?? false } }
            }
            instanceCounts = counts
        }
        if !sceneFrames.isEmpty { sceneFrames.removeAll(keepingCapacity: true) }
        // Like frame outputs, scene queries read the last displayed pose. A
        // camera or object cable may have changed it on this final tick.
        if !stillActive, let hoverPoint, !sceneHoverLayers.isEmpty || !origamiHoverObserved.isEmpty {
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
            if !stillActive, !origamiHoverObserved.isEmpty {
                // A repeated local body combines its outputs, not its individual target
                // loops. Compare hits observed during evaluation, across all copies.
                if previousPointerOrigin != origamiPointerOrigin {
                    origamiHoverHits.formUnion(hits)
                } else {
                    origamiHoverHits.formSymmetricDifference(hits)
                }
                stillActive = !origamiHoverHits.isDisjoint(with: origamiHoverObserved)
            }
        }
        for (index, node) in nodes.enumerated() where !stillActive {
            if case let .sceneRead(layer) = node.role, let inputs = lastInputs[index],
               sceneRows(index, layer, inputs) != outputs[index] { stillActive = true }
        }
        conversionPaths = OrigamiSpatialConversion.Lookup()
        for (index, node) in nodes.enumerated() where !stillActive && node.kind == "origamiConvertPosition" {
            if let copies = conversionCopies[index] {
                stillActive = copies.contains { spatialConversionRows($0.inputs, at: index, paths: &conversionPaths, copy: $0.copy) != $0.rows }
            } else if let inputs = lastInputs[index], spatialConversionRows(inputs, at: index, paths: &conversionPaths) != outputs[index] {
                stillActive = true
            }
        }
        // Video Time patches report where each video was at the end of this frame.
        for (index, node) in nodes.enumerated() where !stillActive {
            switch node.role {
            case let .videoTime(layer):
                stillActive = videoRows(of: layer, asking: frameCount + 1) != outputs[index]
            case .origamiVideoInfo:
                let targets = cabledTargets[node.id] ?? rowTargets(lastInputs[index]?[0] ?? []) { max(instanceCounts[$0] ?? 0, 1) }
                stillActive = frameCount == 1 || videoInfoRows(targets: targets, asking: frameCount + 1) != outputs[index]
            default: break
            }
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
                case let .cabledLayerInfo(slot):
                    let targets = rowTargets(lastInputs[index]?[slot] ?? []) { laidOutFrames(of: $0).count }
                    if frameCount == 1 || layerInfoRows(of: targets, firstFrame: false) != outputs[index] {
                        stillActive = true
                    }
                case let .view(layer, _, _):
                    if let slot = node.frameSlot, frameRows(at: index, slot: slot, of: layer) != outputs[index] { stillActive = true }
                default:
                    break
                }
            }
        }
        if !waitingCopies.isEmpty {
            forgetScriptRequests { owner in owner.target.copy.map(waitingCopies.contains) == true }
        }
        // A changed URL, revoked consent or vanished loop copy no longer waits.
        for (id, owner) in imageRequests where owner.frame != frameCount { forgetImageRequest(id) }
        // An immediate reply, including an offline refusal, runs the patch next frame.
        if responses.keys.contains(where: { scriptRequests[$0] != nil || imageRequests[$0] != nil }) { stillActive = true }
        // A field a Clear emptied gives its empty Text on the next frame.
        if !fieldsCleared.isEmpty { stillActive = true }
        // As does a field whose clear button was tapped.
        if !fieldsToClear.isEmpty || restartPending { stillActive = true }
        if locationRequested != capabilities.contains(.location) {
            if locationRequested { capabilities.insert(.location) } else { capabilities.remove(.location) }
        }
        if microphoneRequested != capabilities.contains(.microphone) {
            if microphoneRequested { capabilities.insert(.microphone) } else { capabilities.remove(.microphone) }
        }
        openURLs.endFrame()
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
        func walk(_ node: ResolvedLayer, parent: LayerID?, parentSize: Size2, inLayout: Bool) {
            if framedLayers.contains(node.id) {
                let position = node.position
                let size = node.size
                let layerPosition = inLayout ? node.origin : position
                let layerAnchor = inLayout ? Point2.zero : node.anchor
                let scale = node.scaleAxes
                found[node.id, default: []].append((node.instance, LaidOutFrame(
                    x: finite(position.x), y: finite(position.y), width: finite(size.width), height: finite(size.height),
                    layerX: finite(layerPosition.x), layerY: finite(layerPosition.y),
                    anchorX: finite(layerAnchor.x), anchorY: finite(layerAnchor.y),
                    scale: SIMD3(finite(scale.x), finite(scale.y), finite(scale.z)), parent: parent,
                    parentWidth: finite(parentSize.width), parentHeight: finite(parentSize.height),
                    paddingX: finite(node.value(.paddingLeft).numberValue + node.value(.paddingRight).numberValue),
                    paddingY: finite(node.value(.paddingTop).numberValue + node.value(.paddingBottom).numberValue),
                    enabled: true
                )))
            }
            guard !node.children.isEmpty else { return }
            let arranges = node.arrangesChildren
            // Root children have an empty parent path. A screen's internal sublayer
            // container and the group Tango inserts around mask siblings aren't
            // public parents; they still determine the children's layout.
            let passesParent = node.id == tree.id || node.isScreenContent || node.isMaskGroup
            let childParent = passesParent ? parent : node.id
            let childParentSize = passesParent ? parentSize : node.size
            for child in node.children {
                walk(child, parent: childParent, parentSize: childParentSize, inLayout: arranges && child.takesPartInLayout)
            }
        }
        walk(tree, parent: nil, parentSize: .zero, inLayout: false)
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
        laidOutFrames(of: layer).map { layerInfoRow(firstFrame ? LaidOutFrame() : $0) }
    }

    /// Output rows of a Layer Info whose Layer is cabled: row k reads copy k of the layer its
    /// row names, and a name that matches no layer reads as a layer that is not there.
    private func layerInfoRows(of targets: [LayerID?], firstFrame: Bool) -> [[Value]] {
        targets.enumerated().map { row, layer in
            guard !firstFrame, let layer, let frames = laidOut[layer], row < frames.count else {
                return layerInfoRow(LaidOutFrame())
            }
            return layerInfoRow(frames[row])
        }
    }

    private func layerInfoRow(_ frame: LaidOutFrame) -> [Value] {
        [.bool(frame.enabled),
         .point(Point2(x: frame.layerX, y: frame.layerY)),
         .size(Size2(width: frame.width, height: frame.height)),
         frame.enabled ? OrigamiLayerScale.drawn(frame.scale) : OrigamiLayerScale.fallback,
         .point(Point2(x: frame.anchorX, y: frame.anchorY)),
         .text(frame.parent?.uuidString ?? "")]
    }

    /// The layer an imported Layer input names: an ID as text, or the root for an empty one,
    /// as Origami reads an empty layer path. A name that matches no layer gives nil.
    private func layerTarget(_ value: Value) -> LayerID? {
        let text = value.textValue
        if text.isEmpty { return resolved.id }
        guard let id = UUID(uuidString: text), id == resolved.id || layersByID[id] != nil else { return nil }
        return id
    }

    /// Each row's layer for a patch whose Layer input is cabled. As Origami loops a layer
    /// patch by the layer its first value names, there is a row per copy of that layer
    /// (`copies`), and row k reads the k-th value, repeating a shorter loop. An empty loop
    /// leaves one row with no layer.
    private func rowTargets(_ loop: [Value], copies: (LayerID) -> Int) -> [LayerID?] {
        guard let first = loop.first else { return [nil] }
        let lead = layerTarget(first)
        let count = lead.map(copies) ?? 1
        return (0..<count).map { row in row == 0 ? lead : layerTarget(loop[row % loop.count]) }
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

    /// Video Time reports the previous layout. Its rows must not keep removed copies
    /// alive through the view's own Scrub or Clock. Other views and controls can repeat it.
    private func trimVideoFeedback(layer: LayerID, view: Int, clock: Int, inputs: [[Value]],
                                   driven: inout [LayerID: [String: [Value]]]) {
        guard let controls = lastInputs[clock] else { return }
        var count = 1
        var readsSelf = false
        for (slot, source) in nodes[clock].sources.enumerated() {
            if case let .cable(reader, _) = source, case .videoTime(layer) = nodes[reader].role,
               ["playerTime", "duration"].contains(nodes[clock].ports.inputs[slot].id) {
                readsSelf = true
            } else {
                count = max(count, controls[slot].count)
            }
        }
        guard readsSelf else { return }
        let node = nodes[view]
        for (slot, source) in node.sources.enumerated() {
            if case .cable(clock, _) = source { continue }
            count = max(count, inputs[slot].count)
        }
        for (slot, source) in node.sources.enumerated() where inputs[slot].count > count {
            guard case .cable(clock, _) = source else { continue }
            driven[layer]?[node.ports.inputs[slot].id] = Array(inputs[slot].prefix(count))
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
            if node.kind == .video, VideoStream.isSource(source) {
                videos[hit] = nil
                let reading = videoStreamReading?(node)
                if VideoStream.advance(&node, reading: reading) { moving = true }
                return
            }
            let asked = finite(node.value(.time).numberValue)
            // As fast as a player goes (`VideoPlayer.maxRate`), so the playhead here keeps
            // with the picture, and a far rate does not overflow the time.
            let rate = Runtime.videoRate(node.value(.playbackRate).numberValue)
            let playing = node.value(.playing).boolValue && !source.isEmpty
                && !ResolvedLayer.isCameraFrame(source) && !unplayableVideos.contains(source)
            var state = videos[hit] ?? VideoState(time: asked, asked: asked)
            if node.origamiTransform, node.kind == .video, state.shown != source {
                state.shown = source
                state.shownFrame = frameCount
                // A paused file with cached metadata gets no host callback to wake it
                // for the intermediate frame before Video Time can see the change.
                if videoDurations[source] != nil || videoSizes[source] != nil { moving = true }
            }
            let scrubbing: Bool
            let loadingItem: Bool
            switch videoDrivers[node.id] {
            case let .clock(index, pulse, _):
                // The Video Clock has already advanced or sampled this row.
                let clocks = states[index]
                if !clocks.isEmpty, let clock = clocks[node.instance % clocks.count] as? StandardPatches.OrigamiVideoClockState {
                    node.usesPlayerClock = clock.usesPlayerClock
                }
                let isPlaying = playing && rate != 0
                let rows = outputs[index]
                let ended = !rows.isEmpty && rows[node.instance % rows.count][pulse].pulseValue
                state.time = asked
                state.asked = asked
                state.wasPlaying = isPlaying
                if ended { state.endedFrame = frameCount }
                videos[hit] = state
                node.playhead = Playhead(time: asked, isPlaying: isPlaying)
                if isPlaying || ended { moving = true }
                return
            case let .scrub(index, active):
                node.usesPlayerClock = node.kind == .video
                let rows = outputs[index]
                scrubbing = !rows.isEmpty && rows[node.instance % rows.count][active].boolValue
                // DRAVPlayerLayer creates a new item at zero. The render assigning its URL
                // cannot apply playback or seek settings yet. Remember the scrub adapter's
                // held request so an old seek doesn't jump the replacement to that time.
                loadingItem = state.shownFrame == frameCount
                if loadingItem {
                    state.time = 0
                    state.asked = asked
                    state.stopped = false
                }
            case nil:
                loadingItem = false
                scrubbing = false
            }
            let duration = videoDuration(of: source)
            // A scrub can seek back to the same target after the player has moved on.
            if (scrubbing && !loadingItem) || asked != state.asked {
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
            if advancing && !loadingItem { state.time += dt * rate }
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

    /// VideoInfoPatch reads copy k of the layer named by row k. Walk once even when
    /// every row names a different view. Missing copies keep their unknown-time row.
    private func videoInfoRows(targets: [LayerID?], asking frame: Int) -> [[Value]] {
        var rows = Array(repeating: [Value.number(0), .number(0)], count: targets.count)
        guard frame > 1 else { return rows }
        func walk(_ node: ResolvedLayer) {
            let row = node.instance
            if node.kind == .video, row < targets.count, targets[row] == node.id {
                let source = node.value(.video).textValue
                if VideoStream.isSource(source) {
                    if node.value(.visible).boolValue, let reading = videoStreamReading?(node) {
                        rows[row] = [.number(reading.duration), .number(reading.time)]
                    }
                } else {
                    let state = videos[ResolvedLayer.Hit(layer: node.id, instance: row)]
                    let timing = videoTiming(node, source: source, state: state, asking: frame)
                    rows[row] = [.number(timing.duration), .number(timing.time)]
                }
            }
            node.children.forEach(walk)
        }
        walk(resolved)
        return rows
    }

    private func videoTiming(_ node: ResolvedLayer, source: String, state: VideoState?, asking frame: Int)
        -> (known: Bool, duration: Double, time: Double) {
        let known = !node.origamiTransform || node.kind != .video
            || state.map { $0.shown == source && $0.shownFrame <= frame - 2 } == true
        let duration = node.kind.hasPlayhead && known ? videoDuration(of: source) ?? 0 : 0
        switch videoDrivers[node.id] {
        case .scrub, .clock(_, _, true):
            if node.kind == .video, let videoPlayerTime {
                return (known, duration, known ? videoPlayerTime(node) : 0)
            }
        default: break
        }
        return (known, duration, node.playhead?.time ?? 0)
    }

    /// Output rows of a Video Time patch, one per repetition of the video, for the patch's
    /// turn in frame `frame`: where the playhead was when the frame before it ended.
    private func videoRows(of layer: LayerID, asking frame: Int) -> [[Value]] {
        var rows: [[Value]] = []
        func walk(_ node: ResolvedLayer) {
            if node.id == layer {
                let source = node.value(.video).textValue
                if node.kind == .video, VideoStream.isSource(source) {
                    rows.append(VideoStream.row(node, reading: videoStreamReading?(node)))
                    return
                }
                let state = videos[ResolvedLayer.Hit(layer: layer, instance: node.instance)]
                // An imported Origami video file's Duration and Natural Size are its player's
                // (`-[DRAVPlayerLayer length]`, `naturalSize`: zero until `_readyToPlay`). The
                // render that first shows the file sets `videoURL`, and DRAVPlayerItemCreator
                // makes the item and reports it ready from status KVO only after that render
                // has read them (`-[DRViewRenderer _updateVideoLayer:withRenderLayer:]`); a
                // render's reading reaches the engine on the next frame
                // (`requestsHaveFinishedForFrame:`). So they show two frames after the file
                // first does, however soon Tango knows them.
                let (known, duration, time) = videoTiming(node, source: source, state: state, asking: frame)
                let size: Size2
                if !node.kind.hasPlayhead {
                    size = .zero
                } else if node.origamiTransform, ResolvedLayer.isCameraFrame(source) {
                    size = origamiStreamSize(source, playing: node.value(.playing).boolValue)
                } else {
                    size = known ? videoSize(of: source) ?? .zero : .zero
                }
                let ended = state?.endedFrame == frame - 1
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

    // MARK: Running copies of imported component bodies

    /// Finds the imported bodies that run once per copy and the order their patches run in.
    ///
    /// Origami evaluates a component whose inputs choose their loop behaviors once per index
    /// of the longest loop on an input set to Loop the Component, at least once: each copy is
    /// its own container with its own state, reads that index of such an input (the whole
    /// loop when it has one value or none) and the whole loop of every other input, and the
    /// copies' outputs are appended one after another (EvalContainerInstance.cpp,
    /// evaluationLoopCount; EvalPatchInstance.cpp, maxInputLoopSize; CopyPortValueUtils.cpp,
    /// copyPortValues; EvalContainerOutputCombiner.cpp, combineLoop). Evaluator.cpp,
    /// processContainerInstance, runs every copy's patches before what comes after the
    /// component; here each run of a body's patches does.
    private func planCopies(_ byID: [NodeID: PatchNode], boundaries: [UUID: [NodeID]], keepingState: Bool, kept: Set<NodeID>) {
        copyBodies = []
        copyProgram = nil
        copyBoundaries = [:]
        copyContext = nil
        var repeating: [UUID: [(node: Int, slot: Int)]] = [:]
        for (body, inputs) in boundaries {
            for id in inputs {
                guard byID[id]?.inputs["loops"]?.textValue != PatchKind.passLoopInside,
                      let index = indexByID[id],
                      let slot = nodes[index].ports.inputs.firstIndex(where: { $0.id == "value" }) else { continue }
                repeating[body, default: []].append((index, slot))
            }
        }
        guard !repeating.isEmpty else {
            copyFrames = [:]
            return
        }
        var bodyIndex: [UUID: Int] = [:]
        for (id, inputs) in repeating {
            bodyIndex[id] = copyBodies.count
            for input in inputs { copyBoundaries[input.node] = (copyBodies.count, input.slot) }
            copyBodies.append(CopyBody(id: id, repeating: inputs))
        }
        // Each patch's bodies that repeat, outermost first. A body none of whose inputs
        // repeats it runs once, as part of the body around it.
        let chains: [[Int]] = nodes.map { node in byID[node.id]?.origamiBodies?.compactMap { bodyIndex[$0] } ?? [] }
        func perCopy(_ node: Int) -> Bool {
            guard !chains[node].isEmpty else { return false }
            switch nodes[node].role {
            case .patch, .imageDetection, .origamiPhoto, .origamiVirtualTouch, .edgeSwipe, .videoMetering: return true
            default: return false
            }
        }
        func run(_ body: Int, _ members: [Int], depth: Int) -> CopyRun {
            var seen = Set(members)
            var touched = members, sliced: [Int] = [], children: [UUID] = []
            func include(_ source: Source) {
                guard case let .cable(node, _) = source, chains[node].count > depth, chains[node][depth] == body,
                      seen.insert(node).inserted else { return }
                if perCopy(node) { touched.append(node) } else { sliced.append(node) }
            }
            var nested = Set<Int>()
            for member in members {
                for source in nodes[member].sources { include(source) }
                // A child split across runs reads its repeat drivers on every entry,
                // even in runs that don't contain the Component Input itself.
                for child in chains[member].dropFirst(depth + 1) where nested.insert(child).inserted {
                    if child == chains[member][depth + 1] { children.append(copyBodies[child].id) }
                    for input in copyBodies[child].repeating {
                        include(nodes[input.node].sources[input.slot])
                    }
                }
            }
            return CopyRun(body: body, members: members, touched: touched, sliced: sliced, children: children)
        }
        var program: [CopyStep] = []
        program.reserveCapacity(nodes.count + 2)
        func build(_ indices: ArraySlice<Int>, depth: Int) {
            var position = indices.startIndex
            while position < indices.endIndex {
                let first = indices[position]
                guard perCopy(first), chains[first].count > depth else {
                    program.append(.node(first))
                    position += 1
                    continue
                }
                let body = chains[first][depth]
                var end = position + 1
                while end < indices.endIndex, perCopy(indices[end]), chains[indices[end]].count > depth,
                      chains[indices[end]][depth] == body {
                    end += 1
                }
                let copies = run(body, Array(indices[position..<end]), depth: depth)
                program.append(.enter(copies))
                copies.start = program.count
                build(indices[position..<end], depth: depth + 1)
                program.append(.leave(copies))
                position = end
            }
        }
        build(Array(nodes.indices)[...], depth: 0)
        copyProgram = program
        // After an edit, each copy keeps what its patches held, as every patch does.
        copyFrames = keepingState ? Self.kept(copyFrames, bodies: Set(copyBodies.map(\.id)), nodes: kept) : [:]
    }

    private static func kept(_ stores: [UUID: [CopyFrame]], bodies: Set<UUID>, nodes: Set<NodeID>) -> [UUID: [CopyFrame]] {
        var result: [UUID: [CopyFrame]] = [:]
        for (body, frames) in stores where bodies.contains(body) {
            result[body] = frames.map { frame in
                var copy = CopyFrame(id: frame.id)
                for (id, slot) in frame.slots where nodes.contains(id) {
                    var slot = slot
                    slot.lastInputs = nil
                    copy.slots[id] = slot
                }
                copy.bodies = kept(frame.bodies, bodies: bodies, nodes: nodes)
                return copy
            }
        }
        return result
    }

    /// Explicit component copies share a node ID, but their host sessions belong to
    /// their individual state slots. Dropping a slot also retires its session.
    private func mediaID(at index: Int) -> NodeID {
        guard copyContext != nil else { return nodes[index].id }
        if let id = states[index][0] as? NodeID { return id }
        let id = NodeID()
        states[index][0] = id
        return id
    }

    /// Starts a run's first copy: as many copies as the longest loop on an input that
    /// repeats the body, and at least one.
    private func enterCopies(_ run: CopyRun) {
        let body = copyBodies[run.body]
        var count = 1
        for input in body.repeating {
            if case let .cable(source, port) = nodes[input.node].sources[input.slot] {
                count = max(count, outputLoop(source, port).count)
            }
        }
        count = min(count, StandardPatches.origamiLoopLimit)
        // Taken out, not shared, so each copy's values change in place.
        run.frames = copyFrames.removeValue(forKey: body.id) ?? []
        // Origami drops the containers past the loop count, and their state with them.
        if run.frames.count > count { run.frames.removeLast(run.frames.count - count) }
        while run.frames.count < count {
            nextCopyID += 1
            run.frames.append(CopyFrame(id: nextCopyID))
        }
        // Child counts can differ between outer copies. Accumulate the preceding
        // runs, starting over at the first outer copy of each frame.
        run.firstInstance = (copyContext?.instance ?? 0) == 0 ? 0 : run.firstInstance + run.count
        run.count = count
        run.copy = 0
        run.outer = copyContext
        run.wholes = run.sliced.map { outputs[$0] }
        beginCopy(run)
    }

    private func beginCopy(_ run: CopyRun) {
        swapCopy(run)
        // A view or gesture of the body has a row per repetition of its layer: one per copy.
        // A gesture on a map's pins has a row per pin: each copy takes the rows of its own.
        for (node, whole) in zip(run.sliced, run.wholes) where run.count > 1 {
            var pinLayer: LayerID?
            switch nodes[node].role {
            case let .tap(layer), let .longPress(layer), let .pan(layer), let .pinch(layer), let .rotation(layer),
                 let .swipe(layer):
                pinLayer = layer
            default: break
            }
            if let pinLayer, let scopes = mapPinScopes[pinLayer] {
                let scope = scopes.indices.contains(run.copy) ? scopes[run.copy].clamped(to: whole.indices) : 0..<0
                outputs[node] = Array(whole[scope])
            } else if whole.count == run.count {
                outputs[node] = [whole[run.copy]]
            }
        }
        let id = run.frames[run.copy].id
        copyContext = CopyContext(body: run.body, index: run.copy, id: id, instance: run.firstInstance + run.copy)
        if !waitingCopies.isEmpty { waitingCopies.remove(id) }
    }

    /// Ends the current copy; true when another follows.
    private func nextCopy(_ run: CopyRun) -> Bool {
        copyContext = run.outer
        swapCopy(run)
        run.copy += 1
        guard run.copy < run.count else { return false }
        beginCopy(run)
        return true
    }

    /// Exchanges what the run's patches hold with what they held in the current copy.
    private func swapCopy(_ run: CopyRun) {
        let copy = run.copy
        for node in run.touched {
            let id = nodes[node].id
            var slot = run.frames[copy].slots.removeValue(forKey: id)
                ?? CopySlot(outputs: nodes[node].initialOutputs, states: [nil], lastInputs: nil, wants: false)
            swap(&outputs[node], &slot.outputs)
            swap(&states[node], &slot.states)
            swap(&lastInputs[node], &slot.lastInputs)
            swap(&wantsFrame[node], &slot.wants)
            run.frames[copy].slots[id] = slot
        }
        for child in run.children {
            let inner = run.frames[copy].bodies.removeValue(forKey: child)
            let current = copyFrames.removeValue(forKey: child)
            if let current { run.frames[copy].bodies[child] = current }
            if let inner { copyFrames[child] = inner }
        }
    }

    // EvalPort.writeLoop truncates after combining copies. Stop appending as soon
    // as the port is full rather than first building the entire Cartesian product.
    private func appendCopy<T>(_ values: [T], to result: inout [T]) {
        let space = StandardPatches.origamiLoopLimit - result.count
        if space > 0 { result.append(contentsOf: values.prefix(space)) }
    }

    /// Gives each Clone Layer as many copies as the view it mirrors has in `tree`, and makes
    /// the tree again while that changes any. The view is named by the first item of the
    /// clone's Layer (CloneLayerPatch observes the LayerLoopCount of that layer). No view
    /// keeps one copy; a view that is not there keeps the last count. A chain of clones
    /// settles one link a pass, so there are at most as many passes as clones.
    private func countClones(
        in tree: inout ResolvedLayer, loops: [LayerID: [LayerProperty: [Value]]], repeats: inout [LayerID: Int],
        scopedRows: [LayerID: [Range<Int>]]
    ) {
        for _ in 0...cloneLayers.count {
            let counts = tree.instanceCounts()
            var changed = false
            for clone in cloneLayers {
                let named = loops[clone]?[.cloneLayer]?.first ?? layersByID[clone]?.value(.cloneLayer) ?? .text("")
                let count: Int
                if let source = UUID(uuidString: named.textValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    guard let shown = counts[source] else { continue }
                    count = shown
                } else {
                    count = 1
                }
                if (cloneCopies[clone] ?? 1) != count {
                    cloneCopies[clone] = count
                    repeats[clone] = count
                    changed = true
                }
            }
            guard changed else { return }
            tree = ResolvedLayer(expanded.screen, loops: loops, repeats: repeats, scopedRows: scopedRows)
        }
    }

    /// After the last copy: what the run's patches show the rest of the graph is every copy's
    /// rows, one copy after another, or the one copy's own.
    private func finishCopies(_ run: CopyRun, repeats: inout [LayerID: Int]) {
        for (node, whole) in zip(run.sliced, run.wholes) { outputs[node] = whole }
        for node in run.members {
            let id = nodes[node].id
            if run.frames.count == 1 {
                guard let slot = run.frames[0].slots[id] else { continue }
                if !nodes[node].columnar, slot.outputs.count > StandardPatches.origamiLoopLimit {
                    outputs[node] = Array(slot.outputs.prefix(StandardPatches.origamiLoopLimit))
                } else {
                    outputs[node] = slot.outputs
                }
                lastInputs[node] = slot.lastInputs
                wantsFrame[node] = slot.wants
                continue
            }
            let columnar = nodes[node].columnar
            var rows: [[Value]] = columnar ? Array(repeating: [], count: nodes[node].ports.outputs.count) : []
            var seen = run.frames.first?.slots[id]?.lastInputs
            var wants = false
            for (copy, frame) in run.frames.enumerated() {
                guard let slot = frame.slots[id] else { continue }
                if columnar {
                    for port in rows.indices { appendCopy(slot.outputs[port], to: &rows[port]) }
                } else {
                    appendCopy(slot.outputs, to: &rows)
                }
                wants = wants || slot.wants
                guard copy > 0, seen != nil else { continue }
                if let more = slot.lastInputs, more.count == seen?.count {
                    for port in more.indices { appendCopy(more[port], to: &seen![port]) }
                } else {
                    seen = nil
                }
            }
            outputs[node] = rows
            lastInputs[node] = seen
            wantsFrame[node] = wants
        }
        copyFrames[copyBodies[run.body].id] = run.frames
        run.frames = []
        run.wholes = []
        // A layer the body repeats has one copy per row its Component Input passed on.
        guard run.outer == nil else { return }
        for node in run.members {
            guard let layer = nodes[node].repeatsLayer else { continue }
            let count = copyBoundaries[node]?.body == run.body ? run.count : outputs[node].count
            let known = repeats[layer]
            repeats[layer] = (known == 0 || count == 0) ? 0 : max(known ?? 1, count)
        }
    }

    /// Per input port, every value arriving on it this frame: one for a literal or a plain
    /// cable, one per index for a loop.
    private func gatherInputs(at index: Int) -> [[Value]] {
        let node = nodes[index]
        var values: [[Value]] = []
        values.reserveCapacity(node.sources.count)
        for (slot, source) in node.sources.enumerated() {
            let port = node.ports.inputs[slot]
            switch source {
            case .literal:
                values.append(node.literals[slot] ?? [])
            case let .cable(sourceNode, output):
                let loop = outputLoop(sourceNode, output)
                if let copy = copyContext, let boundary = copyBoundaries[index],
                   boundary.body == copy.body, slot == boundary.slot, loop.count > 1 {
                    values.append([loop[copy.index % loop.count].coerced(to: port.type) ?? port.defaultValue])
                } else if case .view(_, false, _) = node.role, port.id == LayerProperty.clearButton.rawValue {
                    // Resolve the indexed choice before number-to-text display formatting
                    // rounds the cable. The inspector and stored property use the choice name.
                    values.append(loop.map { .text(LayerProperty.clearButtonModes[ResolvedLayer.clearButtonMode($0)]) })
                } else {
                    values.append(loop.map { $0.coerced(to: port.type) ?? port.defaultValue })
                }
            }
        }
        return values
    }

    private func spatialConversionRows(_ inputs: [[Value]], at index: Int, paths: inout OrigamiSpatialConversion.Lookup,
                                       firstFrame: Bool = false, copy: Int? = nil) -> [[Value]] {
        if !firstFrame, let layer = mapProbes[index], (instanceCounts[layer] ?? 0) > 1,
           inputs[0].allSatisfy({ $0.textValue.isEmpty }),
           inputs[3].allSatisfy({ UUID(uuidString: $0.textValue) == layer }) {
            return OrigamiSpatialConversion.mapProbeRows(inputs, layer: layer, copy: copy, in: resolved)
        }
        return paths.rows(inputs, in: resolved, firstFrame: firstFrame, copy: copy)
    }

    private func evaluate(_ definition: PatchDefinition, at index: Int, inputs: [[Value]], dt: Double, triggerForcedDirty: Bool = false) {
        let valueType = nodes[index].valueType

        // Finish this frame, including the other copies of this component, before
        // rebuilding the graph. A startup pulse must not restart the new run.
        if definition.kind == "restartPrototype" {
            if frameCount > 1, inputs[0].contains(where: \.boolValue) { restartPending = true }
            return
        }

        if let schema = nodes[index].origamiScript {
            let node = nodes[index].id
            let runtime = states[index][0] as? OrigamiScriptRuntime
                ?? OrigamiScriptRuntime(source: nodes[index].script ?? "", schema: schema) { message, isError in
                    ScriptLog.note(ScriptLine(extensionID: nil, item: "JavaScript", message: message, isError: isError, node: node))
                }
            let result = runtime.run(inputs: inputs, dt: dt, time: time)
            outputs[index] = result.outputs
            states[index][0] = runtime
            wantsFrame[index] = result.wantsNextFrame
            return
        }

        if let evaluateLoop = definition.evaluateLoop {
            var context = LoopContext(
                inputs: inputs, outputs: outputs[index], state: states[index].first ?? nil,
                dt: dt, time: time, valueType: valueType
            )
            context.origamiArithmetic = nodes[index].origamiArithmetic
            context.origamiLogType = nodes[index].origamiLogType
            context.triggerForcedDirty = triggerForcedDirty
            // A patch that sees its whole loop makes its requests once, as row 0.
            let node = nodes[index].id
            context.node = node
            let target = ScriptTarget(node: node, copy: copyContext?.id)
            context.replies = (scriptReplies.removeValue(forKey: target) ?? []).map(\.reply)
            evaluateLoop(&context)
            effects.append(contentsOf: context.effects)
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
        let target = ScriptTarget(node: node, copy: copyContext?.id)
        let arrived = scriptReplies.removeValue(forKey: target) ?? []
        if scriptRequests.contains(where: { $0.value.target == target && $0.value.row >= count }) {
            forgetScriptRequests { $0.target == target && $0.row >= count }
        }

        let running = nodes[index].kind == "origamiCameraStream" ? runningCamera : nil
        let translates = !mapTranslations.isEmpty && mapTranslations.contains(index)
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
            context.frameCount = frameCount
            context.jsonVectorSpace = nodes[index].jsonVectorSpace
            context.script = nodes[index].script
            context.scriptNode = node
            context.scriptRow = row
            context.mediaPath = OrigamiMediaPath(node: node, copyID: copyContext?.id, copyIndex: copyContext?.instance, row: row)
            context.base64Resources = base64Resources
            context.runningCamera = running
            if (!cameraImages.isEmpty || !cameraVideos.isEmpty), let state = context.state as? OrigamiCameraStream.State {
                if let image = state.image { context.cameraImage = cameraImages[image.id] }
                if let pending = state.recording.pending { context.cameraVideo = cameraVideos[pending.id] }
            }
            context.mapPanTranslation = translates
            if !snapshotResults.isEmpty, let pending = context.state as? OrigamiSnapshot.Request,
               let succeeded = snapshotResults[pending.id] {
                context.snapshotResult = (pending.id, succeeded)
            }
            context.replies = arrived.filter { $0.row == row }.map(\.reply)
            if nodes[index].importedMicrophone {
                OrigamiMicrophone.evaluate(&context, imported: true)
            } else {
                definition.evaluate(&context)
            }
            if context.tookSnapshotResult, let taken = context.snapshotResult { snapshotResults[taken.request] = nil }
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

    /// An imported Image layer's Image Info, every frame: its rows measure what the layer
    /// shows, and its URL asks the host for a picture (`OrigamiImageURL`).
    private func evaluateImageURL(at index: Int, inputs: [[Value]]) {
        let node = nodes[index].id
        var state = (states[index].first ?? nil) as? OrigamiImageURL.State ?? OrigamiImageURL.State()
        outputs[index] = OrigamiImageURL.evaluate(inputs, previous: outputs[index], state: &state, send: { request in
            imageRequests[request.id] = (node, frameCount)
            openRequests.insert(request.id)
            dispatch(request)
        }, receive: { id in
            guard let response = responses.removeValue(forKey: id) else {
                imageRequests[id]?.frame = frameCount
                return nil
            }
            imageRequests[id] = nil
            openRequests.remove(id)
            return response
        }, host: pictureMetadata)
        states[index] = [state]
    }

    private func forgetImageRequest(_ id: UUID) {
        imageRequests[id] = nil
        openRequests.remove(id)
        if responses.removeValue(forKey: id) == nil { cancelImageRequest?(id) }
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
        scriptRequests[request.id] = (ScriptTarget(node: node, copy: copyContext?.id), row, asked.token)
        dispatch(request)
    }

    private func dispatch(_ request: NetworkRequest) {
        if let requestHandler {
            requestHandler(request)
        } else {
            responses[request.id] = NetworkResponse(status: 0, error: "This player cannot make network requests.")
        }
    }

    /// The output rows of a patch attached to a layer: one per repetition of the layer, and
    /// one (idle) row when a loop has removed it.
    private func rows(at index: Int, for layer: LayerID, count requested: Int? = nil) -> [[Value]] {
        let count = requested ?? max(instanceCounts[layer] ?? 0, 1)
        var rows = outputs[index]
        let defaults = nodes[index].ports.outputs.map(\.defaultValue)
        rows.removeLast(max(rows.count - count, 0))
        while rows.count < count { rows.append(defaults) }
        return rows
    }

    private func evaluateTextInput(at index: Int, layer: LayerID, inputs: [[Value]], count: Int?,
                                   secureText: [Value]?, focusChanged: inout Bool, keyboard: inout KeyboardStatus?) {
        let imported = count != nil
        if let count, count < outputs[index].count {
            for row in count..<outputs[index].count {
                fieldText[.init(layer: layer, instance: row)] = nil
            }
        }
        var rows = rows(at: index, for: layer, count: count)
        func value(_ port: Int, _ row: Int) -> Value? {
            guard port < inputs.count, !inputs[port].isEmpty else { return nil }
            return inputs[port][row % inputs[port].count]
        }
        func pulsed(_ port: Int, _ row: Int) -> Bool { value(port, row)?.pulseValue == true }
        for row in rows.indices {
            let hit = ResolvedLayer.Hit(layer: layer, instance: row)
            let begin = pulsed(0, row), end = pulsed(1, row), setText = pulsed(5, row)
            if begin, !imported || (!end && !focusChanged && focus != hit) {
                focus = hit
                focusChanged = true
            }
            if end, focus == hit {
                focus = nil
                focusChanged = true
            }
            // TextInputLayerPatch follows Text until the first Set Text or Begin Editing.
            // From then on the field owns its string, independently for each loop index.
            let previous = setText ? fieldText[hit] : nil
            let shown: String
            if imported, setText || fieldText[hit] == nil {
                shown = value(7, row)?.textValue ?? layersByID[layer]?.value(.text).textValue ?? ""
                if setText || focus == hit { fieldText[hit] = shown }
            } else {
                shown = text(of: hit)
            }
            // Emptied by a Clear last frame: the empty Text arrives now, with its Changed.
            let secure: Bool
            if let secureText, !secureText.isEmpty {
                secure = secureText[row % secureText.count].boolValue
            } else {
                secure = imported && layersByID[layer]?.properties[.secureText]?.boolValue == true
            }
            let published = secure ? ResolvedLayer.maskedText(shown) : shown
            var changed = setText ? (previous.map { $0 != shown } ?? (rows[row][0] != .text(published)))
                                  : fieldChanged.contains(hit) || fieldsClearedBefore.contains(hit)
            if pulsed(2, row), !shown.isEmpty {
                // The field empties now, but Text gives what was there for this one frame
                // more: a Clear that comes from the field's own Return (through a cycle, which
                // may be ordered either way) must not empty the words the same Return sends.
                // Changed comes on the next frame, with the empty Text.
                fieldText[hit] = ""
                fieldsCleared.insert(hit)
                changed = fieldChanged.contains(hit)
            }
            // Origami writes the Keyboard Type into its status when the field begins
            // editing, on Set Text and when typing changes the text.
            if focus == hit, textInputStatus?.field != hit || setText || pulsed(2, row) || fieldChanged.contains(hit) {
                textInputStatus = OrigamiTextInputStatus(field: hit, keyboardType: rows[row].count > 4 ? value(3, row) : nil)
            }
            rows[row][0] = .text(published)
            rows[row][1] = .bool(focus == hit)
            rows[row][2] = .pulse(changed)
            rows[row][3] = .pulse(!setText && fieldSubmitted.contains(hit))
            if rows[row].count > 4 {
                rows[row][4] = device["keyboard.height"]?.coerced(to: .number) ?? .number(0)
                if focus == hit {
                    // Origami configures the keyboard on entry and when switching fields.
                    let spellcheck = keyboardStatus?.field == hit ? keyboardStatus?.spellcheck : value(6, row)?.boolValue
                    keyboard = KeyboardStatus(field: hit, type: value(3, row) ?? .number(0),
                                              appearance: value(4, row) ?? .number(0), spellcheck: spellcheck ?? false)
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

    /// `count` rows, row k observing copy k of the layer `target` gives it; a row with no
    /// layer stays idle.
    private func evaluateInteraction(at index: Int, count: Int, enabled: [Value], origami: Bool,
                                     target: (Int) -> LayerID?) {
        // Outputs: down, tap, drag, position, velocity, double tap, long press; imported
        // Origami Interactions also have force: that of the finger each copy follows.
        // One row per repetition of the layer.
        // A layer that an empty loop has removed still reports one (idle) touch state.
        // Otherwise its own empty outputs, wired back into its properties, would keep it
        // removed for good.
        var rows = outputs[index]
        let defaults = nodes[index].ports.outputs.map(\.defaultValue)
        let forceSlot = origami ? nodes[index].ports.outputs.firstIndex { $0.id == "force" } : nil
        rows.removeLast(max(rows.count - count, 0))
        while rows.count < count { rows.append(defaults) }
        for row in 0..<count {
            guard let layer = target(row) else {
                rows[row] = defaults
                continue
            }
            let hit = ResolvedLayer.Hit(layer: layer, instance: row)
            guard !enabled.isEmpty, enabled[row % enabled.count].boolValue else {
                if origamiDragTouches.contains(index) {
                    arena.suspendInteraction(owner: index, hit: hit)
                } else if origami {
                    arena.disableInteraction(owner: index, hit: hit)
                }
                rows[row] = defaults
                continue
            }
            // An imported Drag turned on again takes back a finger still held on its layer.
            let reading = arena.reading(owner: index, hit: hit)
                ?? (origamiDragTouches.contains(index) && arena.resumeInteraction(owner: index, hit: hit)
                    ? arena.reading(owner: index, hit: hit) : nil)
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
                // Only an absent reading defaults to an ordinary click, not UIKit's zero.
                if let forceSlot { rows[row][forceSlot] = .number(reading.isActive ? reading.force ?? 1 : 0) }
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
        // An empty Origami layer path measures from the viewport centre, not the active page.
        if layer == resolved.id { return finite(point - origamiPointerOrigin) }
        let hit = ResolvedLayer.Hit(layer: layer, instance: instance)
        return OrigamiTouchLocation.location(of: point, at: hit, in: resolved)
    }

    /// Each row of an imported Gesture follows its own touch (`OrigamiGesture`), row k on
    /// copy k of its layer. Returns whether a row is down or tapped: Origami runs it every
    /// frame while one is, so a still finger's Velocity falls to zero, and the frame after
    /// sees the release and ends the Tap.
    private func evaluateOrigamiGesture(at index: Int, attached: LayerID?, layers: [Value], enabled: [Value], dt: Double) -> Bool {
        func copies(_ layer: LayerID) -> Int { max(instanceCounts[layer] ?? 0, 1) }
        let targets: [LayerID?]
        if let attached {
            targets = Array(repeating: attached, count: copies(attached))
        } else {
            targets = rowTargets(layers) { copies($0) }
            cabledTargets[nodes[index].id] = targets
        }
        let touches = gestureFrame
        let defaults = nodes[index].ports.outputs.map(\.defaultValue)
        var rows = outputs[index], rowStates = states[index]
        if let trace = gestureObservation, rowStates.count > targets.count {
            for row in targets.count..<rowStates.count {
                if let old = rowStates[row] as? OrigamiGesture, let contact = old.contact {
                    trace(.init(observer: nodes[index].id, row: row, target: old.observed, contact: contact, following: false))
                }
            }
        }
        rows.removeLast(max(rows.count - targets.count, 0))
        rowStates.removeLast(max(rowStates.count - targets.count, 0))
        while rows.count < targets.count { rows.append(defaults) }
        while rowStates.count < targets.count { rowStates.append(nil) }
        var active = false
        for (row, layer) in targets.enumerated() {
            var gesture = rowStates[row] as? OrigamiGesture ?? OrigamiGesture()
            let output: OrigamiGesture.Output
            if !enabled.isEmpty, enabled[row % enabled.count].boolValue {
                let target: OrigamiGesture.Target
                if let layer {
                    target = layer == resolved.id
                        ? .document
                        : .layer(ResolvedLayer.Hit(layer: layer, instance: copies(layer) > 1 ? row : 0))
                } else {
                    target = .missing
                }
                output = gesture.step(touches, target: target, dt: dt)
            } else {
                output = gesture.disable()
            }
            if let trace = gestureObservation {
                let old = rowStates[row] as? OrigamiGesture
                if old?.contact != gesture.contact || old?.observed != gesture.observed {
                    if let contact = old?.contact {
                        trace(.init(observer: nodes[index].id, row: row, target: old?.observed, contact: contact, following: false))
                    }
                    if let contact = gesture.contact {
                        trace(.init(observer: nodes[index].id, row: row, target: gesture.observed, contact: contact, following: true))
                    }
                }
            }
            rowStates[row] = gesture
            rows[row] = [.bool(output.down), .pulse(output.tap), .point(output.position),
                         .point(output.velocity), .point(output.translation)]
            active = active || output.down || output.tap
        }
        outputs[index] = rows
        states[index] = rowStates
        return active
    }

    private func gestureHits(_ hits: ArraySlice<ResolvedLayer.Hit>, targets: TouchTargets,
                             observed: Set<ResolvedLayer.Hit>) -> (ResolvedLayer.Hit?, [ResolvedLayer.Hit]) {
        func interactive(_ hit: ResolvedLayer.Hit) -> Bool {
            guard hit.layer != resolved.id else { return false }
            if observed.contains(hit) || isTextField(hit) || scrollTarget(hit) != nil { return true }
            return targets.gestures[hit.layer]?.contains { listener in
                listener.kind != .origamiTouch || (setting(listener.owner, 0, instance: hit.instance)?.boolValue == true
                    && observes(listener.owner, hit))
            } == true
        }
        guard let front = hits.first(where: interactive) else { return (nil, []) }
        return (front, hits.filter { hit in
            hit.layer != front.layer && layersByID[hit.layer]?.contains(front.layer) == true && interactive(hit)
        })
    }

    /// Host touches keep their initial hit. VirtualTouchUtils instead hits the tree anew
    /// for each generated point, and uses the supplied point itself as the global location.
    private func prepareGestureFrame() {
        gestureFrame = origamiGestureTouches.touches(screenTouches.down, origin: origamiPointerOrigin)
        let mouse = mouseButtons.contains(.left) && !screenTouches.down.isEmpty ? nil : mousePoint
        if mouse == nil { gestureMouse = nil }
        guard mouse != nil || !virtualTouches.current.isEmpty else { return }
        let targets = touchTargets(), observed = origamiGestureObserved()
        func contact(_ id: Int, _ point: Point2, location: Point2, held: OrigamiGesture.Touch? = nil) -> OrigamiGesture.Touch {
            let (layer, ancestors) = held.map { ($0.layer, $0.ancestors.map(\.hit)) }
                ?? gestureHits(resolved.hits(at: point, options: .touch)[...], targets: targets, observed: observed)
            func local(_ hit: ResolvedLayer.Hit) -> Point2 {
                origamiPosition(point, layer: hit.layer, instance: hit.instance)
            }
            return .init(id: id, location: location, layerLocation: layer.map(local) ?? location,
                         layer: layer, ancestors: ancestors.map { .init(hit: $0, location: local($0)) })
        }
        // Physical serials start at one. All desktop buttons share one mouse identity;
        // a left click already delivered as a finger must not be reported twice.
        if let mouse {
            let touch = contact(0, mouse, location: finite(mouse - origamiPointerOrigin), held: gestureMouse)
            gestureMouse = touch
            gestureFrame.append(touch)
        }
        for touch in virtualTouches.current {
            gestureFrame.append(contact(-touch.id, touch.point, location: touch.point))
        }
    }

    /// The copies of layers enabled Gestures made touch targets when they last ran.
    private func origamiGestureObserved() -> Set<ResolvedLayer.Hit> {
        var observed: Set<ResolvedLayer.Hit> = []
        for index in origamiGestureReaders {
            for state in states[index] {
                if let hit = (state as? OrigamiGesture)?.observed { observed.insert(hit) }
            }
        }
        return observed
    }

    /// Each finger that comes down is a new touch for Gestures, even one that reuses an id;
    /// one that arrives again is measured again in the layers it came down on, at the point
    /// the Touches list now has for it.
    private func sampleOrigamiGesture(_ event: InputEvent) {
        switch event {
        case let .touchBegan(id, _):
            origamiGestureTouches.arrive(id)
        case let .touchChanged(id, _), let .touchEnded(id, _):
            guard let finger = screenTouches.down.first(where: { $0.id == id }) else { return }
            origamiGestureTouches.sample(id) { origamiPosition(finger.point, layer: $0.layer, instance: $0.instance) }
        default:
            break
        }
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
    /// starts at rest. `layer` names the layer row k scrolls, copy k of it (nil for none, which
    /// no finger reaches). `step` moves one copy and gives whether it is still moving and the
    /// first outputs of its row.
    private func runScrolls(
        at index: Int, count: Int, layer: (_ row: Int) -> LayerID?,
        _ step: (_ row: Int, _ state: inout ScrollState, _ finger: GestureArena.Reading?) -> (moving: Bool, values: [Value])
    ) {
        // The standalone Scroll's two axis offsets would overwrite a view's frame X/Y.
        let scrollSlots = nodes[index].frameSlot ?? nodes[index].ports.outputs.count
        var rowStates = states[index]
        var rows = outputs[index]
        rowStates.removeLast(max(rowStates.count - count, 0))
        rows.removeLast(max(rows.count - count, 0))
        var moving = false
        for row in 0..<count {
            var state = row < rowStates.count ? rowStates[row] as? ScrollState ?? ScrollState() : ScrollState()
            let finger = layer(row).flatMap { target in
                arena.reading(owner: scrollOwners[target] ?? index, hit: ResolvedLayer.Hit(layer: target, instance: row))
            }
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

    /// A Scroll switched off, or one whose Content Layer changed: it keeps where it is and its
    /// page, and lets go of its finger and its speed, rubber band and jump.
    private func stopScrolling(_ state: inout ScrollState) {
        state.velocity = 0
        state.velocityX = 0
        state.velocityY = 0
        state.grab = nil
        state.jumpTarget = nil
        state.origami?.disable()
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
        return outputLoop(index, output).first
    }

    /// Every value on an output port: more than one when the patch is running in a loop.
    public func outputValues(_ ref: PortRef) -> [Value] {
        inspect(running: inspectionMap.map { PortRef(node: $0(ref.node), port: ref.port) } ?? ref, input: false)?.values ?? []
    }

    /// Every value that arrived on an input port on the last tick.
    public func inputValues(_ ref: PortRef) -> [Value] {
        inspect(running: inspectionMap.map { PortRef(node: $0(ref.node), port: ref.port) } ?? ref, input: true)?.values ?? []
    }

    /// A port's values as of the last tick, by the id its patch runs under: `inspectionMap` is
    /// not applied, so a patch inside nested component instances the editor never shows can
    /// be read (`ComponentExpansion.derive`). A published port reads what it stands for.
    /// `rows` is how many values the port has, more than one in a loop; `values` holds all of
    /// them or, given `row`, only that one (none when it is past the last), so one repetition
    /// of a long loop is read without copying the rest. Nil when no patch runs under the id.
    public func inspect(running ref: PortRef, input: Bool, row: Int? = nil) -> (rows: Int, values: [Value])? {
        let ref = expanded.aliases[ref] ?? ref
        guard let index = indexByID[ref.node] else { return nil }
        if input {
            guard let port = nodes[index].ports.inputs.firstIndex(where: { $0.id == ref.port }),
                  let values = lastInputs[index], port < values.count
            else { return (0, []) }
            let all = values[port]
            guard let row else { return (all.count, all) }
            return (all.count, all.indices.contains(row) ? [all[row]] : [])
        }
        guard let port = nodes[index].ports.outputs.firstIndex(where: { $0.id == ref.port }) else { return (0, []) }
        let all = outputLoop(index, port)
        guard let row else { return (all.count, all.columnar ? all.data[port] : Array(all)) }
        return (all.count, all.indices.contains(row) ? [all[row]] : [])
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
