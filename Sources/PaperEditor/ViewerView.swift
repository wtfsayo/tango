import AppKit
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import QuartzCore
import SwiftUI

/// The second finger the Viewer adds while Option is held: the mirror image of the mouse
/// through a pivot, as in the iOS Simulator. Points are view points.
nonisolated enum TwoFingerGesture {
    /// Where the other finger is: the mirror image of `finger` through the pivot.
    static func mirror(of finger: CGPoint, through pivot: CGPoint) -> CGPoint {
        CGPoint(x: 2 * pivot.x - finger.x, y: 2 * pivot.y - finger.y)
    }
}

/// Runs the prototype. The mouse is one finger; holding Option adds a second, mirrored
/// through the middle of the screen, as in the iOS Simulator. Option-3 to Option-0 leave
/// fingers 3 to 10 resting where the pointer is (`PinnedTouches`).
///
/// The prototype itself (its runtime, renderer, pictures, videos, fetched fonts and icons,
/// network requests and Apple's models) is a `PrototypeHost`, as on the phone. This view
/// adds what only the Mac has: the mouse, keys and trackpad, the display link, recording,
/// the assistant's replays, this Mac's hardware (`DeviceServices`), and the person's keys
/// for cloud AI (`AIService`), Unsplash and extensions.
public final class ViewerView: NSView {
    private let store: DocumentStore
    /// The running prototype and everything it needs that is not this view.
    let host: PrototypeHost
    public var runtime: Runtime { host.runtime }
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var scale: CGFloat { host.scale }
    private var origin: CGPoint { host.origin }
    private var restartToken: Int
    private var lastDocumentRevision: Int
    private var photoSheet: NSHostingView<ViewerPhotoPicker>? {
        didSet {
            if (oldValue == nil) != (photoSheet == nil) { onPhotoSheetChanged?() }
        }
    }
    var hasPhotoSheet: Bool { photoSheet != nil }
    var onPhotoSheetChanged: (() -> Void)?
    private let urlReview = ViewerURLReview()
    // Only the document's live Viewer opts in, never a snapshot, variation or recording.
    var allowsExternalActions = false
    var canReviewExternalAction: Bool {
        allowsExternalActions && usesDevice && isVisibleOnScreen && NSApp.isActive && store.runtime === runtime
            && !isAgentWorking && !store.isExternallyActive && !isReplaying && !handlingMirroredInput
            && recorder == nil && !hasPhotoSheet
    }
    private var photoSheetRequest: UUID?
    private var photoSheetKeyMonitor: Any?
    var macPickerSource = MacPickerSource.shared
    private var importedPreviewPhotos: [PreviewPhoto] = []
    private var handlingMirroredInput = false
    /// The glow and sweep over the screen while an agent changes this prototype.
    private let workingOverlay = ViewerWorkingOverlay()

    private var timingBadge: CALayer?
    private var timingLabel: CATextLayer?
    private(set) var debuggerPanel: RendererDebugger?
    private(set) var inspectionFrozen = false
    private(set) var pausedByAgent = false

    /// Separate from visibility and the renderer debugger. Invalidate the clock so the
    /// first frame back uses a single display interval, not the time spent paused.
    func setAgentPaused(_ paused: Bool) {
        guard paused != pausedByAgent else { return }
        pausedByAgent = paused
        if paused { stopDisplayLink() }
        syncVisibility()
        // A covered window still runs, without hardware, even when not visible on screen.
        if !paused { wake() }
    }

    @objc private func viewerBecameKey(_ notification: Notification) {
        setAgentPaused(false)
    }

    /// Live assistant snapshots always show the prototype at its current pose.
    func normalPicture(scale: CGFloat) -> CGImage? {
        let mode = host.sceneDebugMode
        host.renderer.finishGPUWork()
        // The user may have closed the debugger before the next display
        // callback. The selected mode can already be normal while the layer
        // still holds a diagnostic image.
        if !host.renderer.hasPresentedScenes(in: .normal) {
            host.renderer.sceneDebugMode = .normal
            host.renderCurrent()
        }
        defer {
            if mode != .normal {
                host.renderer.sceneDebugMode = mode
                host.renderCurrent(waits: false)
            }
        }
        guard host.renderer.hasPresentedScenes(in: .normal) else { return nil }
        return host.picture(scale: scale)
    }

    func openRendererDebugger() {
        guard !isRecording else { return }
        setAgentPaused(false)
        if debuggerPanel == nil {
            debuggerPanel = RendererDebugger(viewer: self)
            updateDiagnostics()
        }
        debuggerPanel?.show()
    }

    func freezeInspection(_ freeze: Bool) {
        inspectionFrozen = freeze
        if freeze { link?.isPaused = true }
        else { lastTimestamp = nil; wake() }
    }

    func endInspection() {
        debuggerPanel = nil
        freezeInspection(false)
        host.sceneDebugMode = .normal
        updateDiagnostics()
    }

    private func updateDiagnostics() {
        guard showsGPUTiming || debuggerPanel != nil else { host.showSceneDiagnostics(nil); return }
        host.showSceneDiagnostics { [weak self] report in
            self?.debuggerPanel?.receive(report)
            self?.updateBadge(report.compactText)
        }
    }

    var showsGPUTiming = false {
        didSet {
            guard oldValue != showsGPUTiming else { return }
            timingBadge?.removeFromSuperlayer()
            timingBadge = nil
            timingLabel = nil
            defer { updateDiagnostics() }
            guard showsGPUTiming else { return }
            let badge = CALayer()
            let label = CATextLayer()
            badge.addSublayer(label)
            badge.zPosition = 12
            label.contentsScale = window?.backingScaleFactor ?? 2
            badge.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
            badge.cornerRadius = 7
            layer?.addSublayer(badge)
            timingBadge = badge
            timingLabel = label
        }
    }

    private func updateBadge(_ text: String) {
        guard let label = timingLabel, let badge = timingBadge else { return }
        let title = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        label.string = title
        label.frame = CGRect(x: 7, y: 5, width: ceil(title.size().width), height: ceil(title.size().height) + 2)
        badge.bounds = label.frame.insetBy(dx: -7, dy: -5)
        self.placeTimingBadge()
        CATransaction.commit()
    }

    private func placeTimingBadge() {
        guard let badge = timingBadge else { return }
        badge.position = CGPoint(x: bounds.midX, y: bounds.height - 46 - badge.bounds.height / 2)
    }

    /// Makes the calls of AI patches with the person's keys. Apple's models are the host's.
    let ai: AIService

    /// What is behind the prototype where it does not fill the Viewer.
    static let backdrop = NSColor(white: 0.12, alpha: 1).cgColor

    /// `sendsRequests` off makes a Viewer whose Network Request patches never get an answer
    /// and send nothing, for pictures. It has to be decided here: the prototype's first
    /// frame, which may already ask for something, runs before this returns.
    ///
    /// `usesMicrophone` off is for a prototype shown beside the document's own. It too is
    /// decided here: a Transcribe patch whose Record is already on asks in the first frame.
    public init(store: DocumentStore, sendsRequests: Bool = true, usesMicrophone: Bool = true) {
        self.store = store
        self.usesMicrophone = usesMicrophone
        // On the screen the person asked to preview from, or the first.
        host = PrototypeHost(
            package: DocumentPackage(document: store.runtimeDocument, assets: store.assets),
            registry: store.runtimeRegistry, sendsRequests: sendsRequests,
            startScreen: store.previewScreen, restartToken: store.restartToken, startsAtOnce: false, loadsModelsInBackground: true
        )
        ai = AIService(apple: host.apple)
        restartToken = store.restartToken
        lastDocumentRevision = store.documentRevision
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Self.backdrop
        layer?.addSublayer(host.layer)
        layer?.addSublayer(workingOverlay.layer)
        workingOverlay.hostView = self
        secondFinger.isHidden = true
        secondFinger.borderWidth = 1
        secondFinger.zPosition = 10
        layer?.addSublayer(secondFinger)
        firstFinger.isHidden = true
        firstFinger.borderWidth = 1
        firstFinger.zPosition = 10
        layer?.addSublayer(firstFinger)
        let services = DeviceServices(runtime: host.runtime, voiceInput: ai.voiceInput)
        self.services = services
        // The document's assets change as the person adds pictures: read them from the store.
        host.assetSource = { [weak store] in store?.assets ?? [:] }
        host.renderer.cameraLayerProvider = { [weak self] in self?.services?.previewLayer }
        // Photos taken by the Camera patch live with the Viewer, not in the document; so
        // do pictures a Network Request fetched. `PictureStore` tells them apart by name.
        host.pictures.captured = { [weak self] name in self?.services?.photo(named: name) }
        // The fetched fonts and icons it drew are kept in the document; an arrival needs a
        // frame only when it is one of them.
        let renderer = ObjectIdentifier(host.renderer)
        host.renderer.onDrawnWebAssets = { [weak store] in store?.setDrawnWebAssets($0, by: renderer) }
        host.usesWebAsset = { [weak store] name in store?.usesWebAsset(name) ?? false }
        host.onWake = { [weak self] in self?.wake() }
        host.hardware.requestAuthorization = { [weak self] answer in
            guard let self, self.isVisibleOnScreen, let window = self.window else { answer(false); return }
            let alert = NSAlert()
            alert.messageText = "Allow Device Input?"
            alert.informativeText = "This prototype wants to read Bluetooth devices or game controllers while it is visible."
            alert.addButton(withTitle: "Allow Device Input")
            alert.addButton(withTitle: "Don’t Allow")
            alert.beginSheetModal(for: window) { response in
                answer(response == .alertFirstButtonReturn)
            }
        }
        host.cameraClips.requestAuthorization = { [weak self] answer in
            guard let self, self.canReviewExternalAction, let window = self.window, window.attachedSheet == nil else {
                answer(false)
                return
            }
            let alert = Self.cameraRecordingAlert()
            alert.beginSheetModal(for: window) { [weak self, weak window] response in
                guard let self, let window, self.window === window, self.canReviewExternalAction else {
                    answer(false)
                    return
                }
                answer(response == .alertSecondButtonReturn)
            }
        }
        host.hardware.origamiBluetooth.requestWriteAuthorization = { [weak self] target, answer in
            guard let self, self.canReviewExternalAction, let window = self.window, window.attachedSheet == nil else {
                answer(false)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Allow sending to this Bluetooth device?"
            alert.informativeText = target.message
            alert.addButton(withTitle: "Don’t Allow").keyEquivalent = "\r"
            alert.addButton(withTitle: "Allow Sending").keyEquivalent = ""
            alert.beginSheetModal(for: window) { [weak self, weak window] response in
                guard let self, let window, self.window === window, self.canReviewExternalAction else {
                    answer(false)
                    return
                }
                answer(response == .alertSecondButtonReturn)
            }
        }
        host.runtime.previewPhotoSheet = { [weak self, weak host] request, dark in
            guard let self, self.canPresentPicker, !self.host.photoPicker.isChoosing else {
                host?.runtime.finishPickingPhoto(request, name: nil)
                return
            }
            self.showPhotoSheet(request: request, dark: dark)
        }
        host.runtime.onPhotoSelection = { [weak store, weak host] request, names in
            if let host { store?.sendPhotoSelection?(request, names, host) }
        }
        host.runtime.onPhotoSheet = { [weak store] event in store?.sendPhotoSheet?(event) }
        host.runtime.dismissPhotoSheet = { [weak self] request in
            guard let self, photoSheetRequest == request else { return }
            dismissPhotoSheet()
        }
        host.runtime.pickPhoto = { [weak self, weak host] request in
            guard let self, self.canPresentPicker else {
                host?.runtime.finishPickingPhoto(request, name: nil)
                return
            }
            self.host.choosePhoto(from: self, request: request)
        }
        host.onEffect = { [weak self] effect in
            guard let self else { return }
            if case .mouseCursor = effect {
                self.services?.perform(effect, assets: self.host.assets(for: effect))
                self.window?.invalidateCursorRects(for: self)
                return
            }
            guard self.usesDevice else { return }
            if case .origamiHaptic = effect, !self.isVisibleOnScreen || self.isReplaying || self.handlingMirroredInput { return }
            if case .sound = effect, !self.isVisibleOnScreen { return }
            if case .origamiSound = effect, !self.isVisibleOnScreen { return }
            self.services?.perform(effect, assets: self.host.assets(for: effect))
        }
        ghostFingers = [TouchMarker.make(), TouchMarker.make()]
        for finger in agentFingers + [agentRest] + ghostFingers {
            finger.isHidden = true
            finger.borderWidth = 1.5
            finger.zPosition = 10
            layer?.addSublayer(finger)
        }
        ghostPointerRing.isHidden = true
        ghostPointerRing.zPosition = 10
        layer?.addSublayer(ghostPointerRing)
        highlightLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        highlightLayer.strokeColor = NSColor.controlAccentColor.cgColor
        highlightLayer.lineWidth = 2
        highlightLayer.zPosition = 9
        layer?.addSublayer(highlightLayer)
        // AI patches: the service makes the call and reports back here. A Viewer for
        // pictures sends nothing, so they stay loading, as Network Request does.
        ai.deliver = { [weak self] id, update in
            self?.runtime.update(ai: id, update)
            self?.wake()
        }
        ai.picture = { [weak self] name in self?.host.renderer.imageProvider?(name) }
        ai.keep = { [weak self] name, picture in self?.host.pictures.keep(picture, named: name) }
        ai.ask = { [weak self] provider, answer in self?.askToUseKey(provider, answer) ?? answer(false) }
        host.handlesAI = { [weak self] request in
            guard let self else { return }
            // The assistant showing what it did is not the person using the prototype: it
            // must not spend their credit, speak, or open the microphone.
            if self.isReplaying, request.phase == .send || request.phase == .startRecording {
                self.runtime.update(ai: request.id, .failed(Self.notSentDuringReplay))
                return
            }
            // One microphone, the document's prototype's: a prototype shown beside it
            // must not open it, least of all by itself the moment it starts.
            if !self.usesMicrophone, request.phase == .startRecording {
                self.runtime.update(ai: request.id, .failed(Self.noMicrophoneBeside))
                return
            }
            self.ai.handle(request)
        }
        // The prototype's own requests go out through the host; those of an extension's
        // script and Unsplash's need what only this Mac has.
        host.forwardsRequest = { [weak self] request in self?.forward(request) }
        services.onChange = { [weak self] in self?.wake() }
        store.attach(self)
        store.runningPrototype(runtime) { host.start() }
    }

    // Browser chrome belongs to the Viewer cell, outside the prototype's transformed
    // screen. Publish the opening frame too, even when the display link starts idle.
    var onBrowserChromeChanged: ((OrigamiBrowserChrome?) -> Void)? {
        didSet {
            displayedChrome = runtime.browserChrome
            if let displayedChrome { onBrowserChromeChanged?(displayedChrome) }
        }
    }
    private var displayedChrome: OrigamiBrowserChrome?

    private func syncBrowserChrome() {
        let chrome = runtime.browserChrome
        guard chrome != displayedChrome else { return }
        displayedChrome = chrome
        onBrowserChromeChanged?(chrome)
    }

    func pressBrowserButton(back: Bool) {
        guard isActive, let chrome = runtime.browserChrome,
              (back ? chrome.enableBack : chrome.enableForward) else { return }
        setAgentPaused(false)
        runtime.deviceEvent(back ? "browser.back" : "browser.forward")
        wake()
    }

    /// Looks up the key an extension's request names. Set by the app; a Viewer made for
    /// a test or a picture has none, so such a request is refused.
    public var keyLookup: (@Sendable (_ extensionID: String, _ secret: ExtensionManifest.Secret) -> String?)?
    /// Sends what `ExtensionNetwork` has prepared; replaced in tests.
    var extensionTransport: ExtensionNetwork.Transport = ExtensionNetwork.send

    /// What a request the host cannot send by itself becomes: nil once it is answered or
    /// will be, else the request to send.
    private func forward(_ request: NetworkRequest) -> NetworkRequest? {
        if let origin = request.origin {
            // A request from an extension's script: what it may reach and carry is
            // decided by the extension's manifest, not by the script.
            sendForExtension(request, origin)
            return nil
        }
        if request.service == Unsplash.service { return signedForUnsplash(request) }
        return request
    }

    private func sendForExtension(_ request: NetworkRequest, _ origin: String) {
        guard let member = store.runtimeRegistry.extensions.member(origin), member.isAvailable else {
            host.answer(request.id, with: NetworkResponse(status: 0, error: "The extension that asked is not installed."))
            return
        }
        let manifest = member.package.manifest
        let lookup = keyLookup
        let transport = extensionTransport
        let id = request.id
        Task { [weak self] in
            let answer = await ExtensionNetwork.perform(
                request, for: manifest, key: { lookup?(origin, $0) }, transport: transport
            )
            // A script gets no Image output, so a picture it fetched is not kept.
            self?.host.answer(id, with: answer, keepsPicture: false)
        }
    }

    /// The Unsplash access key, from Settings; replaced in tests.
    var unsplashKey: () -> String? = { AIKeys.shared.key(account: AIKeys.unsplash) }

    /// A request of the Unsplash Photo patch: to Unsplash's API only, with the person's key.
    private func signedForUnsplash(_ request: NetworkRequest) -> NetworkRequest? {
        guard let key = unsplashKey() else {
            host.answer(request.id, with: NetworkResponse(status: 0, error: "Add an Unsplash access key in Settings > AI to find photos."))
            return nil
        }
        guard var signed = Unsplash.signed(request, key: key) else {
            host.answer(request.id, with: NetworkResponse(status: 0, error: "Only Unsplash's own API can be asked."))
            return nil
        }
        signed.service = nil
        return signed
    }

    private var services: DeviceServices?
    private var isActive = true
    /// Set by `ViewerPanelController` while moving this view between the floating panel and a
    /// docked container so `viewDidMoveToWindow` preserves live hardware, AI calls, and video.
    var isReparenting = false

    var hasDisplayLink: Bool { link != nil }
    var hasModifierMonitor: Bool { modifierMonitor != nil }
    var hasOcclusionObserver: Bool { occlusionObserver != nil }
    var hasArrivalObserver: Bool { host.listensForWebAssets }
    var activeDeviceCapabilities: Set<DeviceCapability> { services?.activeCapabilities ?? [] }
    /// A covered window still runs. Hiding the Viewer or detaching it ends playback.
    var hasActiveWindow: Bool { isActive && window != nil }
    var isPlaying: Bool { hasActiveWindow && !pausedByAgent && !inspectionFrozen }
    /// How the 3D iPhone around this Viewer is turned: what its Device Motion patches
    /// report, while the setting lets them (`DeviceServices.orbit`).
    var orbitTilt: DeviceOrientation3D = .identity {
        didSet {
            guard orbitTilt != oldValue else { return }
            services?.orbit = (orbitTilt.pitch, orbitTilt.yaw, orbitTilt.roll)
        }
    }
    /// On while a paired phone's tilt turns the 3D iPhone (`DeviceServices.orbitFollowsPhone`).
    var orbitFollowsPhone = false {
        didSet { services?.orbitFollowsPhone = orbitFollowsPhone }
    }

    isolated deinit {
        stop()
    }
    /// Whether this Viewer may use the Mac's camera, microphone and so on. Off for
    /// snapshots and tests, which must not prompt for access.
    public var usesDevice = false {
        didSet {
            if !usesDevice { urlReview.cancel(in: self) }
            syncDevice()
        }
    }

    /// Whether AI patches here may record from the microphone. Off for a prototype shown
    /// beside the document's own in the Viewer (`usesDevice` covers the rest of the Mac's
    /// hardware, which goes through `DeviceServices`). Set when the Viewer is made, before
    /// its first frame runs.
    public let usesMicrophone: Bool

    /// What an AI patch says when it asks for the microphone in such a prototype.
    static let noMicrophoneBeside = "The microphone is used by the document's own prototype only. Apply this one to record with it."

    private var isVisibleOnScreen: Bool {
        guard isActive, !pausedByAgent, let window else { return false }
        return window.occlusionState.contains(.visible)
    }

    static func cameraRecordingAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = CameraClips.title
        alert.informativeText = CameraClips.message
        alert.addButton(withTitle: "Don’t Allow").keyEquivalent = "\r"
        alert.addButton(withTitle: "Allow Recording").keyEquivalent = ""
        return alert
    }

    private func syncDevice() {
        // Trackpad input belongs to the Viewer under the pointer, including a deck
        // variation that may not use the document's camera and microphone.
        let visible = isVisibleOnScreen
        syncTrackpad(active: visible)
        let active = usesDevice && visible
        host.hardware.isActive = active
        if !active { host.cameraClips.suspend() }
        host.playsSound = active
        if active { services?.sync(runtime.capabilities) } else { services?.stop() }
    }

    /// An extension was installed, updated or switched off: what patches do changed.
    func registryChanged() {
        urlReview.cancel(in: self)
        setAgentPaused(false)
        host.update(registry: store.runtimeRegistry)
        syncDevice()
        wake()
    }

    /// Suspends or resumes live hardware, timers and video while the Viewer stays in its
    /// window (for example when the floating Viewer panel hides or shows).
    public func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if !active {
            pausedByAgent = false
            urlReview.cancel(in: self)
            host.cameraClips.suspend()
            syncTrackpad(active: false)
            debuggerPanel?.close()
            closePhotoSheet()
            host.photoPicker.cancel()
            releasePressedKeys()
            cancelTouches()
            services?.stop()
            host.playsSound = false
            ai.quiet()
            workingOverlay.setActive(false)
            stopDisplayLink()
            removeModifierMonitor()
            if host.playsVideo {
                host.playsVideo = false
                host.renderer.render(runtime.resolved)
            }
        } else {
            syncVisibility()
            wake()
        }
    }

    /// Tears down all live resources owned by this Viewer: hardware services, AI calls,
    /// requests in flight, display link, active recording, event monitors and observers.
    /// The store's live values and replays pass to the Viewer opened before it, if any.
    public func stop() {
        urlReview.cancel(in: self)
        debuggerPanel?.close()
        closePhotoSheet()
        // Lifted before leaving the deck, so the others let go of them too.
        cancelPins()
        removeKeyWindowObserver()
        mirror?.leave(self)
        isActive = false
        pausedByAgent = false
        syncTrackpad(active: false)
        releasePressedKeys()
        services?.stop()
        ai.stopAll()
        workingOverlay.stop()
        host.stop()
        stopDisplayLink()
        if let activeRecorder = recorder {
            recorder = nil
            lifted = nil
            store.isRecording = false
            Task {
                _ = await activeRecorder.finish()
                try? FileManager.default.removeItem(at: activeRecorder.url)
            }
        }
        removeModifierMonitor()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        store.detach(ObjectIdentifier(self), runtime: host.runtime, renderer: ObjectIdentifier(host.renderer))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// In its own window the prototype fills the view edge to edge and scales with it,
    /// up as well as down. Otherwise it keeps a margin and never grows past actual size.
    public var fillsWindow = false {
        didSet { needsLayout = true }
    }

    /// Whether an agent is changing this prototype: the working overlay shows over the screen.
    public var isAgentWorking = false {
        didSet {
            guard isAgentWorking != oldValue else { return }
            if isAgentWorking { urlReview.cancel(in: self) }
            workingOverlay.setWorking(isAgentWorking)
            if isAgentWorking { layoutWorkingOverlay() }
        }
    }

    /// Display corner radius of the active device screen in view points (e.g. docked solo
    /// iPhone 18 Pro), so the working edge glow hugs curved corners cleanly.
    var screenCornerRadius: CGFloat = 0 {
        didSet {
            guard abs(screenCornerRadius - oldValue) > 0.25 else { return }
            layoutWorkingOverlay()
        }
    }

    var isShowingWorkingOverlay: Bool { workingOverlay.isVisible }
    var isAnimatingWorkingOverlay: Bool { workingOverlay.isAnimating }
    var workingOverlayReduceMotion: () -> Bool {
        get { workingOverlay.reduceMotionProvider }
        set {
            workingOverlay.reduceMotionProvider = newValue
            workingOverlay.refreshAccessibilityState()
        }
    }

    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Document updates

    public func update(document: PaperModel.Document, restartToken: Int) {
        let changed = self.restartToken != restartToken || lastDocumentRevision != store.documentRevision
        if changed {
            urlReview.cancel(in: self)
            if inspectionFrozen { debuggerPanel?.resume() }
        }
        // Component previews can rebuild their graph without an edit. Their screen ID
        // is stable until the person changes the component being previewed.
        if pausedByAgent && (changed || runtime.document.screen.id != document.screen.id) { setAgentPaused(false) }
        if restartToken != self.restartToken {
            self.restartToken = restartToken
            // Starting over is the person's call: what the assistant was showing ends, and
            // so does what AI patches were doing (an answer, speech, a recording). Resting
            // fingers lift from the run that ends: the new one never saw them come down.
            cancelReplay()
            cancelPins()
            queuedTouches = []
            ai.stopAll()
        }
        // On a new token the host starts over, on the screen the person asked to preview
        // from or the first, and cancels the requests still in flight.
        host.update(document: document, restartToken: restartToken, startScreen: store.previewScreen)
        if let request = photoSheetRequest, !runtime.isPickingPhoto(request) { removePhotoSheet() }
        let revision = store.documentRevision
        if revision != lastDocumentRevision {
            lastDocumentRevision = revision
            if isAgentWorking { workingOverlay.noteEdit() }
        }
        syncDevice()
        needsLayout = true
        wake()
    }

    private var canPresentPicker: Bool {
        usesDevice && isVisibleOnScreen && (!handlingMirroredInput || runtime.applyingPhotoSheet) && !isReplaying && photoSheetRequest == nil
    }

    private func showPhotoSheet(request: UUID, dark: Bool) {
        macPickerSource.checkPermission()
        photoSheetRequest = request
        let options = runtime.optionsForPhotoRequest(request)
        let supplied = options.previewImages
        var seen = Set<String>()
        let photos = importedPreviewPhotos + supplied.map { previewPhoto(named: $0, album: "Prototype") }
        let picker = ViewerPhotoPicker(
            photos: photos.filter { seen.insert($0.id).inserted }, screenWidth: max(1, host.screenSize.width), dark: dark, multiple: options.multiple,
            close: { [weak self] in self?.dismissPhotoSheet() },
            choose: { [weak self] selected, progress in
                guard let self, photoSheetRequest == request else { return }
                var names: [String] = []
                var uncommitted: [String] = []
                defer { host.photoPicker.discardLibraryImages(uncommitted) }
                for photo in selected {
                    try Task.checkCancellation()
                    switch photo.source {
                    case let .reference(name, _): names.append(name)
                    case let .library(asset):
                        guard let image = await MacPickerImage.preview(asset) else { throw CocoaError(.fileReadUnknown) }
                        try Task.checkCancellation()
                        let name = try await host.photoPicker.keepLibraryImage(image)
                        uncommitted.append(name)
                        names.append(name)
                    }
                    progress(names.count)
                }
                guard !Task.isCancelled, photoSheetRequest == request else { return }
                uncommitted.removeAll()
                dismissPhotoSheet(names: names)
            },
            source: macPickerSource,
            importPhotos: { [weak self] multiple, append in
                guard let self, photoSheetRequest == request else { return }
                host.photoPicker.choose(from: self, multiple: multiple) { [weak self] names in
                    guard let self, photoSheetRequest == request else { return }
                    let items = names.enumerated().map { index, name in
                        previewPhoto(named: name, album: "Mac Photos", title: "Photo " + String(importedPreviewPhotos.count + index + 1))
                    }
                    importedPreviewPhotos.insert(contentsOf: items, at: 0)
                    append(items)
                }
            }
        )
        let view = NSHostingView(rootView: picker)
        view.sizingOptions = []
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        photoSheet = view
        layoutWorkingOverlay()
        addSubview(view)
        // Mount the sheet below the phone before animating it into its resting position.
        view.layoutSubtreeIfNeeded()
        picker.presentation.present()
        runtime.photoSheetDidPresent(request, dark: dark)
        window?.makeFirstResponder(view)
        // The embedded Viewer shares the editor window's key equivalents. Route Escape
        // to its modal sheet even when AppKit leaves focus in the patch editor.
        photoSheetKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, event.window === self.window,
                  let window = self.window, window.isKeyWindow, window.attachedSheet == nil,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
            self.dismissPhotoSheet()
            return nil
        }
    }

    private func previewPhoto(named name: String, album: String, title: String? = nil) -> PreviewPhoto {
        PreviewPhoto(title: title ?? name, album: album, source: .reference(name, { [weak host] pixels in
            if let thumbnail = host?.photoPicker.image(named: name, maxPixels: pixels) { return thumbnail }
            return host?.renderer.imageProvider?(name)
        }))
    }

    private func removePhotoSheet() {
        if let photoSheetKeyMonitor { NSEvent.removeMonitor(photoSheetKeyMonitor); self.photoSheetKeyMonitor = nil }
        if let request = photoSheetRequest { runtime.photoSheetDidDismiss(request) }
        photoSheetRequest = nil
        photoSheet?.removeFromSuperview()
        photoSheet = nil
        window?.makeFirstResponder(self)
    }

    private func dismissPhotoSheet(names: [String] = []) {
        guard let request = photoSheetRequest else { return }
        runtime.photoSheetDidDismiss(request)
        photoSheet?.rootView.presentation.dismiss { [weak self] in
            guard let self, photoSheetRequest == request else { return }
            closePhotoSheet(names: names)
        }
    }

    private func closePhotoSheet(names: [String] = []) {
        guard let request = photoSheetRequest else { return }
        removePhotoSheet()
        runtime.finishPickingPhotos(request, names: names)
    }

    // MARK: Layout

    /// Set while the docked screen's handles are dragged: like a window's live resize, the
    /// pixel density stays put until the drag ends.
    var holdsDensity = false {
        didSet { if holdsDensity != oldValue, !holdsDensity { needsLayout = true } }
    }

    /// Resolves an edit now, with no time passing, so the next layout has the new screen's
    /// size instead of the last frame's (a drag of the docked screen's handles). Two frames: a
    /// view's frame outputs report the frame before, so a view cabled from the screen's size
    /// (`frameWidth` into `width`) takes the new size only in the second. Not during a replay,
    /// whose frames are counted.
    func resolveNow() {
        guard !pausedByAgent, !isReplaying else { return }
        store.runningPrototype(runtime) { host.tick(frames: 2, of: 0) }
        syncBrowserChrome()
    }

    public override func layout() {
        super.layout()
        // While the window is being dragged to a new size the pixel density stays put until
        // the drag ends and the picture is only scaled.
        host.layout(
            in: bounds, fills: fillsWindow, backingScale: window?.backingScaleFactor ?? 2,
            keepsDensity: inLiveResize || holdsDensity
        )
        layoutWorkingOverlay()
        placeTimingBadge()
        placeAgentBadge()
        // Resting fingers keep their place on the screen, wherever it is now drawn.
        if !pinned.isEmpty { drawPins() }
    }

    private func layoutWorkingOverlay() {
        let size = host.screenSize
        let screenRect: CGRect
        if size.width > 0, size.height > 0, scale > 0 {
            let width = size.width * scale
            let height = size.height * scale
            let rect = CGRect(x: origin.x, y: bounds.height - (origin.y + height), width: width, height: height)
            screenRect = rect.isNull || rect.isInfinite ? bounds : rect
        } else {
            screenRect = bounds
        }
        photoSheet?.frame = screenRect
        photoSheet?.layer?.cornerRadius = screenCornerRadius
        workingOverlay.layout(in: screenRect, cornerRadius: screenCornerRadius, backingScale: window?.backingScaleFactor ?? 2)
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsLayout = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncTrackpad(active: false)
        if window == nil {
            pausedByAgent = false
            cancelTouches()
        }
        removeModifierMonitor()
        removeKeyWindowObserver()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        if let window {
            store.openPendingDebugger(in: self)
            NotificationCenter.default.addObserver(self, selector: #selector(viewerBecameKey(_:)),
                name: NSWindow.didBecomeKeyNotification, object: window)
            // Resting fingers are lifted with Escape or their shortcut, which reach this
            // Viewer only while its window is key: they go when the keys go elsewhere.
            keyWindowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelPins() }
            }
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncVisibility() }
            }
            if isReparenting {
                // Moved between the floating panel and the editor window: the new window may
                // be shown only a moment later (the panel is ordered front after the move), so
                // what is out of sight is decided then, not now, or speech and the microphone
                // would stop for nothing.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil else { return }
                    self.syncVisibility()
                }
            } else {
                syncVisibility()
            }
            // In a window, seen or not, the prototype runs (see `syncVisibility`).
            wake()
        } else {
            urlReview.cancel(in: self)
            stopDisplayLink()
            workingOverlay.setActive(false)
            // Keys go up whatever the move: the key-up may reach another window now.
            releasePressedKeys()
            if !isReparenting {
                services?.stop()
                host.playsSound = false
                ai.stopAll()
                host.playsVideo = false
            }
        }
    }

    private var occlusionObserver: NSObjectProtocol?
    private var keyWindowObserver: NSObjectProtocol?

    private func removeKeyWindowObserver() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if let keyWindowObserver {
            NotificationCenter.default.removeObserver(keyWindowObserver)
            self.keyWindowObserver = nil
        }
    }

    private func installModifierMonitorIfNeeded() {
        guard modifierMonitor == nil else { return }
        // Option can go down or up while the pointer rests over the Viewer.
        modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.modifiersChanged(event.modifierFlags)
            return event
        }
    }

    private func removeModifierMonitor() {
        if let modifierMonitor {
            NSEvent.removeMonitor(modifierMonitor)
            self.modifierMonitor = nil
        }
    }

    private func stopDisplayLink() {
        link?.invalidate()
        link = nil
        lastTimestamp = nil
    }

    /// Keeps hardware, AI speech/recording, video playback and event monitors aligned with
    /// whether this Viewer is actually visible on screen.
    private func syncVisibility() {
        let shown = isVisibleOnScreen
        // Opening a link can itself cover the Viewer. Keep an accepted reply.
        if !shown, runtime.openURLs.review != nil { urlReview.cancel(in: self) }
        syncDevice()
        workingOverlay.setActive(shown)
        // Out of sight (covered, or the panel hidden because another app is in front) the
        // prototype goes on running, so the patch graph's live values and what it is
        // waiting for (an answer, a timer) still move: only the hardware, sound, video and
        // keys stop. Hiding the Viewer on purpose (`setActive(false)`) stops it too.
        if shown {
            installModifierMonitorIfNeeded()
        } else {
            // Pausing a visible frame must not synthesize key-ups or lift resting fingers.
            if !pausedByAgent || window?.occlusionState.contains(.visible) != true {
                releasePressedKeys()
                cancelPins()
            }
            removeModifierMonitor()
        }
        if host.playsVideo != shown {
            // Out of sight, nothing speaks or listens.
            if shown { ai.hidden = false } else { ai.quiet() }
            host.playsVideo = shown
            host.renderer.render(runtime.resolved)
        } else if !shown {
            ai.quiet()
        }
        if shown { wake() }
    }

    /// Asks, once per provider while this Viewer is open, whether the prototype may use the
    /// person's key: a prototype from someone else should not spend their credit unasked.
    private func askToUseKey(_ provider: AIProvider, _ answer: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Let this prototype use your \(provider.name) API key?"
        alert.informativeText = "Its AI patches send what you type, and any pictures it shows them, to \(provider.name). Requests are charged to your account. You can stop asking in Settings."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don’t Allow")
        guard let window else { return answer(alert.runModal() == .alertFirstButtonReturn) }
        alert.beginSheetModal(for: window) { response in answer(response == .alertFirstButtonReturn) }
    }

    // MARK: Frame clock

    /// Weak target proxy so `CADisplayLink` does not create a strong retain cycle with `ViewerView`.
    private final class DisplayLinkProxy: NSObject {
        weak var viewer: ViewerView?
        init(_ viewer: ViewerView) { self.viewer = viewer }
        @objc func step(_ link: CADisplayLink) {
            guard let viewer else {
                link.invalidate()
                return
            }
            viewer.step(link)
        }
    }

    private func wake() {
        guard isPlaying else { return }
        if link == nil {
            let created = displayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.step(_:)))
            created.add(to: .main, forMode: .common)
            link = created
        }
        if link?.isPaused == true { lastTimestamp = nil }
        link?.isPaused = false
    }

    private func step(_ link: CADisplayLink) {
        guard link === self.link else { return }
        displayFrame(at: link.targetTimestamp, duration: link.duration)
    }

    func displayFrame(at timestamp: CFTimeInterval, duration: CFTimeInterval) {
        guard isPlaying else { return }
        host.displayCallback()
        let dt: Double
        if let last = lastTimestamp {
            dt = min(max(timestamp - last, 0), 1.0 / 20.0)
        } else {
            dt = min(max(duration, 1.0 / 240.0), 1.0 / 30.0)
        }
        lastTimestamp = timestamp
        // A frame the display link draws is only shown: the main thread does not wait for
        // the GPU to finish it, unless it is being recorded, which reads it back at once.
        advance(by: dt, recordingAt: CACurrentMediaTime() - recordingStart, waits: recorder != nil)
        // A touch that just lifted is still fading out of the recording.
        if !host.needsAnotherFrame, lifted == nil, !isReplaying, agentFade == nil, ghostFade == nil, queuedTouches.isEmpty {
            link?.isPaused = true
        }
    }

    /// Advances the prototype and draws the result. Also used for tests and `papertool
    /// record`. A recording normally runs on the wall clock, so pauses in the prototype are
    /// pauses in the movie. Without `recordingAt` it runs on the prototype's own time
    /// instead. A screen whose size changed (an edit, a patch) is fitted again.
    public func advance(by dt: Double, recordingAt: Double? = nil, waits: Bool = true) {
        guard !pausedByAgent else { return }
        // A replay runs the prototype on its own clock, a sixtieth at a time, exactly as the
        // run it shows did. Otherwise time is what has passed on the display.
        store.runningPrototype(runtime) {
            if let ticks = playReplay(dt) {
                host.cameraClips.suspend()
                host.step(frames: ticks, of: ViewerSnapshot.frameLength, waits: waits)
            } else {
                host.allowsBluetoothWrites = canReviewExternalAction
                host.step(dt: dt, waits: waits)
                host.allowsBluetoothWrites = false
                host.cameraClips.sync(host, live: canReviewExternalAction)
                urlReview.presentIfNeeded(in: self)
            }
        }
        // What the prototype needs can change with a frame (an imported Location Override
        // asks for the device only while a row picks it); an unchanged set costs nothing.
        if usesDevice, host.hardware.isActive, isVisibleOnScreen { services?.sync(runtime.capabilities) }
        syncBrowserChrome()
        handlingMirroredInput = false
        // What a `tap(at:)` has still to send, seen on the next frame.
        if !queuedTouches.isEmpty { sendInput(queuedTouches.removeFirst()) }
        fadeGhosts(dt)
        // Only the Viewer whose runtime the store shows feeds the patch graph its frames.
        if store.runtime === runtime { store.frameDidTick() }
        // A highlighted view that moves is followed.
        if !highlightedLayers.isEmpty { drawHighlight() }
        if let recorder, let layer {
            recordedTime += dt
            // On screen the pointer's finger is a cursor, which no movie contains, and its
            // twin shows whenever Option is held. A movie shows fingers only while they
            // touch, drawn as layers for this one picture.
            let twinShown = !secondFinger.isHidden
            let touches = recordedTouches(advancing: dt)
            let savedCornerRadius = layer.cornerRadius
            let savedMasksToBounds = layer.masksToBounds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.cornerRadius = 0
            layer.masksToBounds = false
            secondFinger.isHidden = true
            // Resting fingers' numbers are the Viewer's: a movie draws them as touches, or not at all.
            for marker in pinMarkers.values { marker.isHidden = true }
            // What the Tools panel lights up and the working overlay are the editor's, not the prototype's.
            highlightLayer.isHidden = true
            timingBadge?.isHidden = true
            workingOverlay.setHiddenForCapture(true)
            // Mirrored fingers are touches too: a movie without touches shows none of them.
            if !recordsTouches {
                for finger in ghostFingers { finger.isHidden = true }
                ghostPointerRing.isHidden = true
            }
            for (finger, touch) in zip(recordedFingerLayers(touches.count), touches) {
                style(finger, pressed: true)
                finger.position = touch.position
                finger.opacity = Float(touch.opacity)
                finger.isHidden = false
            }
            CATransaction.commit()
            recorder.append(layer, at: recordingAt ?? recordedTime)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.cornerRadius = savedCornerRadius
            layer.masksToBounds = savedMasksToBounds
            firstFinger.isHidden = true
            recordedTwin.isHidden = true
            for finger in recordedExtras { finger.isHidden = true }
            for marker in pinMarkers.values { marker.isHidden = false }
            secondFinger.isHidden = !twinShown
            highlightLayer.isHidden = false
            timingBadge?.isHidden = false
            workingOverlay.setHiddenForCapture(false)
            CATransaction.commit()
            if !recordsTouches { drawGhosts() }
        }
    }

    // MARK: Recording

    private var recorder: PrototypeRecorder?
    private var recordingStart: CFTimeInterval = 0
    private var recordedTime = 0.0
    private var usesWallClock = true

    public var isRecording: Bool { recorder != nil }

    /// The setting for whether movies show where fingers touch. On unless switched off.
    public static let recordsTouchesKey = "recordsTouches"
    public static var recordsTouchesByDefault: Bool {
        UserDefaults.standard.object(forKey: recordsTouchesKey) as? Bool ?? true
    }

    /// Whether the movie being recorded shows touches.
    public private(set) var recordsTouches = true
    /// How long a lifted finger takes to fade from a movie, so a quick tap can be seen.
    public static let touchLinger = 0.3

    /// A finger to draw into one picture of a movie, in view coordinates.
    struct RecordedTouch: Equatable {
        var position: CGPoint
        var opacity: Double
    }

    private let firstFinger = CALayer()
    private lazy var recordedTwin: CALayer = {
        let twin = CALayer()
        twin.isHidden = true
        twin.borderWidth = 1
        twin.zPosition = 10
        layer?.addSublayer(twin)
        return twin
    }()
    /// Layers for the fingers past the mouse's and its twin in one picture: resting ones.
    private var recordedExtras: [CALayer] = []
    /// Where a finger just lifted, and how much of its fade is left.
    private var lifted: (positions: [CGPoint], left: Double)?

    /// At least `count` layers to draw a picture's fingers with.
    private func recordedFingerLayers(_ count: Int) -> [CALayer] {
        while 2 + recordedExtras.count < count {
            let finger = CALayer()
            finger.isHidden = true
            finger.borderWidth = 1
            finger.zPosition = 10
            layer?.addSublayer(finger)
            recordedExtras.append(finger)
        }
        return [firstFinger, recordedTwin] + recordedExtras
    }

    /// The fingers the next picture of the movie shows: those touching now, or those that
    /// just lifted, fading, and those resting on the screen. Moves the fade on by `dt`.
    func recordedTouches(advancing dt: Double) -> [RecordedTouch] {
        guard recordsTouches else {
            lifted = nil
            return []
        }
        let resting = pinned.sorted { $0.key < $1.key }.map { RecordedTouch(position: viewPoint($0.value), opacity: 1) }
        if isTouching, let pointer {
            lifted = nil
            var touches = [RecordedTouch(position: pointer, opacity: 1)]
            if secondFingerDown {
                touches.append(RecordedTouch(position: TwoFingerGesture.mirror(of: pointer, through: currentPivot), opacity: 1))
            }
            return touches + resting
        }
        guard let fading = lifted else { return resting }
        let touches = fading.positions.map { RecordedTouch(position: $0, opacity: max(fading.left / Self.touchLinger, 0)) }
        let left = fading.left - dt
        lifted = left > 0 ? (fading.positions, left) : nil
        return touches + resting
    }

    /// A finger lifted at these places: let it fade from the movie instead of vanishing.
    private func fingersLifted(_ positions: [CGPoint]) {
        guard recorder != nil, recordsTouches else { return }
        lifted = (positions, Self.touchLinger)
    }

    /// Touches `tap(at:)` has yet to send, one after each frame.
    private var queuedTouches: [InputEvent] = []

    /// A tap that did not come from the mouse (a script or `papertool`), shown in a movie
    /// like any other. The finger is down for one frame and lifts on the next, as in
    /// `ViewerSnapshot`, so a tap here does what the assistant's tap did there.
    public func tap(at point: Point2) {
        guard !pausedByAgent else { return }
        if queuedTouches.isEmpty {
            sendInput(.touchDown(point))
        } else {
            queuedTouches.append(.touchDown(point))
        }
        queuedTouches.append(.touchUp(point))
        fingersLifted([viewPoint(point)])
        wake()
    }

    // MARK: What a design tool changes

    /// The views the control under the pointer in the Tools panel changes, outlined over the
    /// prototype as it runs.
    var highlightedLayers: Set<LayerID> = [] {
        didSet {
            guard highlightedLayers != oldValue else { return }
            drawHighlight()
        }
    }
    /// View under the pointer while picking a reference for the Agent composer.
    private var hoveredPickLayer: LayerID? {
        didSet {
            guard hoveredPickLayer != oldValue else { return }
            drawHighlight()
        }
    }
    private let highlightLayer = CAShapeLayer()

    /// Outlines each highlighted view where it is now, turned and scaled as it is drawn.
    private func drawHighlight() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let combined = hoveredPickLayer.map { highlightedLayers.union([$0]) } ?? highlightedLayers
        guard !combined.isEmpty else {
            highlightLayer.path = nil
            return
        }
        // The whole tree the Viewer draws: views over every screen (a tab bar) are in it,
        // and a screen sliding in is where it is drawn. Inside a component the ids are the
        // ones written, which run under the instance's.
        let tree = runtime.resolved
        let path = CGMutablePath()
        for written in combined {
            let id = runtime.inspectionMap?(written) ?? written
            guard let found = tree.find(id), let transform = tree.transform(toRootFrom: id) else { continue }
            let size = found.size
            let corners = [CGPoint.zero, CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height), CGPoint(x: 0, y: size.height)]
                .map { $0.applying(transform) }
                .map { viewPoint(Point2(x: $0.x, y: $0.y)) }
            guard corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { continue }
            path.addLines(between: corners)
            path.closeSubpath()
        }
        highlightLayer.path = path
    }

    /// Where a point of the screen is in this view.
    private func viewPoint(_ point: Point2) -> CGPoint {
        CGPoint(x: origin.x + point.x * scale, y: bounds.height - (origin.y + point.y * scale))
    }

    // MARK: Mirrored touches

    /// Passes the person's touches on to the other Viewers of the deck this one is in.
    weak var mirror: TouchMirror?

    /// Whether the person is holding something here now: a finger, a pinch, a key.
    var holdsInput: Bool {
        isTouching || secondFingerDown || isMagnifying || isRotating || !pressedKeys.isEmpty || !heldMouseButtons.isEmpty
            || !pinned.isEmpty
    }

    /// The setting for whether touches are mirrored across the prototypes in the Viewer.
    public static let mirrorsTouchesKey = TouchMirror.key

    /// Something the person did to this prototype: it is told, and so are the others
    /// shown beside it.
    private func sendInput(_ event: InputEvent, from source: NSEvent? = nil) {
        handlingMirroredInput = false
        if let source, source === NSApp.currentEvent, source.window === window, canReviewExternalAction {
            runtime.sendFromViewer(event)
        } else {
            runtime.send(event)
        }
        mirror?.broadcast(event, from: self)
    }

    /// The fingers held down here by a touch on another prototype, by the id each was
    /// sent with, in this prototype's screen points.
    private var ghostDown: [Int: Point2] = [:]
    private var ghostHovers = false
    private var ghostPinches = false
    /// The mouse buttons held here by another prototype's mouse.
    private var ghostButtons: MouseButtons = []
    /// The keys held down here by another prototype's keyboard.
    private var ghostKeys: Set<String> = []
    /// Where mirrored fingers just lifted, and how much of their fade is left.
    private var ghostFade: (positions: [CGPoint], left: Double)?
    /// Grows as more fingers come down elsewhere: the mouse's, its twin, resting ones.
    private var ghostFingers: [CALayer] = []
    /// Where the person's pointer rests over another prototype without touching, in this
    /// prototype's screen points: drawn as a dotted ring, whether or not anything here
    /// listens for a pointer.
    private var ghostPointer: Point2?
    private let ghostPointerRing = CAShapeLayer()

    /// Where the mirrored pointer is drawn now, in view coordinates, for tests.
    var ghostPointerPosition: CGPoint? { ghostPointerRing.isHidden ? nil : ghostPointerRing.position }

    /// The fingers held here by a touch from elsewhere, by id, for tests.
    var mirroredFingers: Set<Int> { Set(ghostDown.keys) }

    /// Where mirrored fingers are drawn now, in view coordinates, for tests.
    var ghostFingerPositions: [CGPoint] {
        ghostFingers.filter { !$0.isHidden }.map(\.position)
    }

    /// What the person did to another prototype of the deck, done here too. `screen` is
    /// that prototype's size: a point keeps its place across the screen when the two differ.
    func receiveMirrored(_ event: InputEvent, onScreenOf screen: CGSize) {
        // A finger resting here is the person's own: the same finger from elsewhere is not
        // put down on it, moved or lifted.
        switch event {
        case let .touchBegan(id, _), let .touchChanged(id, _), let .touchEnded(id, _), let .touchCancelled(id), let .touchForce(id, _):
            if pinned[id] != nil { return }
        default: break
        }
        // The prototype is the person's first, here as in the one they are touching:
        // nothing new starts under their own fingers. What ends does end, or a finger or
        // key held from before would stay held for good.
        if pausedByAgent || isTouching || isMagnifying || isRotating {
            switch event {
            case .touchEnded, .touchUp, .touchCancelled, .pinchEnded, .keyUp, .hover(.none): break
            case let .mouseButtons(buttons, _) where buttons.isSubset(of: ghostButtons): break
            default: return
            }
        }
        let mine = host.screenSize
        // Kept finite: the point is drawn as a layer's position, which Core Animation stops
        // the app over when it is not.
        func here(_ point: Point2) -> Point2 {
            let scaled = screen.width > 0 && screen.height > 0 && screen != mine
                ? Point2(x: point.x * mine.width / screen.width, y: point.y * mine.height / screen.height)
                : point
            let reach = 1e6
            return Point2(x: scaled.x.clampedFinite(-reach...reach), y: scaled.y.clampedFinite(-reach...reach))
        }
        let mapped: InputEvent
        switch event {
        case let .touchBegan(id, point):
            mapped = .touchBegan(id: id, here(point))
            ghostDown[id] = here(point)
            ghostFade = nil
            followPointer(id, here(point))
        case let .touchDown(point):
            mapped = .touchBegan(id: 0, here(point))
            ghostDown[0] = here(point)
            ghostFade = nil
        case let .touchChanged(id, point):
            guard ghostDown[id] != nil else { return }
            mapped = .touchChanged(id: id, here(point))
            ghostDown[id] = here(point)
            followPointer(id, here(point))
        case let .touchMoved(point):
            guard ghostDown[0] != nil else { return }
            mapped = .touchChanged(id: 0, here(point))
            ghostDown[0] = here(point)
        case let .touchEnded(id, point):
            guard ghostDown[id] != nil else { return }
            mapped = .touchEnded(id: id, here(point))
            liftGhost(id)
        case let .touchUp(point):
            guard ghostDown[0] != nil else { return }
            mapped = .touchEnded(id: 0, here(point))
            liftGhost(0)
        case let .touchCancelled(id):
            guard ghostDown[id] != nil else { return }
            mapped = event
            liftGhost(id)
        case let .touchForce(id, _):
            guard ghostDown[id] != nil else { return }
            mapped = event
        case let .hover(point):
            // The pointer is shown wherever it is. Only a prototype with a Hover patch
            // hears of it, as with its own, and not while the assistant is showing
            // something: a pointer drifting past is not the person taking over.
            ghostPointer = point.map(here)
            drawGhosts()
            guard !isReplaying, runtime.usesHover, point != nil || ghostHovers else { return }
            ghostHovers = point != nil
            runtime.send(.hover(ghostPointer))
            wake()
            return
        case let .pinchBegan(point):
            mapped = .pinchBegan(here(point))
            ghostPinches = true
        case .pinchChanged:
            guard ghostPinches else { return }
            mapped = event
        case .pinchEnded:
            guard ghostPinches else { return }
            mapped = event
            ghostPinches = false
        case let .keyDown(key):
            mapped = event
            ghostKeys.insert(key)
        case let .keyUp(key):
            guard ghostKeys.remove(key) != nil else { return }
            mapped = event
        case .text, .deleteBackward, .submit:
            mapped = event
        case let .mouseButtons(buttons, point):
            // As in the Viewer pressed: a press while the assistant shows something here is
            // not the person taking over, so only a release goes through then.
            guard !(buttons.isEmpty && ghostButtons.isEmpty) else { return }
            if isReplaying, !buttons.isSubset(of: ghostButtons) { return }
            ghostButtons = buttons
            runtime.send(.mouseButtons(buttons, here(point)))
            wake()
            return
        case .mouseForce:
            // Only for buttons the other prototype's mouse holds here.
            guard !ghostButtons.isEmpty else { return }
            runtime.send(event)
            wake()
            return
        case let .scrollWheel(dx, dy, point):
            guard !isReplaying, runtime.usesScrollWheel else { return }
            runtime.send(.scrollWheel(dx: dx, dy: dy, at: point.map(here)))
            wake()
            return
        }
        // What the assistant was showing here ends, as it does where the person touches.
        cancelReplay()
        handlingMirroredInput = true
        runtime.send(mapped)
        drawGhosts()
        wake()
    }

    /// Lets go of everything a touch on another prototype holds here: that Viewer left,
    /// or mirroring was switched off.
    /// Keys paired phones hold down here, by how many hold each: one is up only when the
    /// last lets go. Apart from `ghostKeys`, so letting go of another Viewer's leaves them.
    private var phoneKeys: [String: Int] = [:]

    /// A paired phone's touch or key. Its fingers have ids of their own and go as another
    /// Viewer's do; its keys are counted by holder (`phoneKeys`).
    func receivePhone(_ event: InputEvent, onScreenOf screen: CGSize) {
        switch event {
        case let .keyDown(key):
            phoneKeys[key, default: 0] += 1
            guard phoneKeys[key] == 1 else { return }
        case let .keyUp(key):
            guard let holders = phoneKeys[key] else { return }
            phoneKeys[key] = holders > 1 ? holders - 1 : nil
            guard holders == 1 else { return }
        default:
            return receiveMirrored(event, onScreenOf: screen)
        }
        cancelReplay()
        handlingMirroredInput = true
        runtime.send(event)
        wake()
    }

    /// Keys paired phones hold here, for tests.
    var phoneHeldKeys: Set<String> { Set(phoneKeys.keys) }

    /// A paired phone's fingers and keys are not another Viewer's: `DeviceLink` lets go of them.
    func dropMirrored() {
        let others = ghostDown.keys.filter { !PhoneInputs.isPhoneFinger($0) }
        guard !others.isEmpty || ghostHovers || ghostPinches || ghostPointer != nil || !ghostKeys.isEmpty || !ghostButtons.isEmpty else { return }
        ghostPointer = nil
        // A key held there would stay held here for good: its release is never mirrored now.
        for key in ghostKeys.sorted() { runtime.send(.keyUp(key)) }
        ghostKeys = []
        for id in others.sorted() {
            runtime.send(.touchCancelled(id: id))
            liftGhost(id)
        }
        if ghostHovers { runtime.send(.hover(nil)) }
        if ghostPinches { runtime.send(.pinchEnded) }
        if !ghostButtons.isEmpty { runtime.send(.mouseButtons([], .zero)) }
        ghostHovers = false
        ghostPinches = false
        ghostButtons = []
        drawGhosts()
        wake()
    }

    /// The mouse's finger moved while pressing: the pointer is there when it lifts.
    private func followPointer(_ id: Int, _ point: Point2) {
        if id == 0, ghostPointer != nil { ghostPointer = point }
    }

    /// A mirrored finger lifted: it fades where it was, so a quick tap can be seen.
    private func liftGhost(_ id: Int) {
        guard let point = ghostDown.removeValue(forKey: id) else { return }
        // Two fingers lifting together fade together.
        let fading = ghostFade.map { $0.left == Self.touchLinger ? $0.positions : [] } ?? []
        ghostFade = (fading + [viewPoint(point)], Self.touchLinger)
    }

    /// Moves the fade of lifted mirrored fingers on by `dt`.
    private func fadeGhosts(_ dt: Double) {
        guard var fade = ghostFade else { return }
        fade.left -= dt
        ghostFade = fade.left > 0 ? fade : nil
        drawGhosts()
    }

    /// Draws the mirrored fingers as they are now. Resting fingers carry their number, as
    /// they do in the prototype they rest on.
    private func drawGhosts() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let down = ghostDown.sorted { $0.key < $1.key }
        var touches: [(point: CGPoint, opacity: Double, finger: Int?)] = down.map {
            (viewPoint($0.value), 1, PinnedTouches.isPinned($0.key) ? PinnedTouches.finger(ofID: $0.key) : nil)
        }
        // Resting fingers stay put, so they do not stand for the pointer or hide a fade.
        let moving = down.contains { !PinnedTouches.isPinned($0.key) }
        if !moving, let fade = ghostFade {
            touches += fade.positions.map { (point: $0, opacity: max(fade.left / Self.touchLinger, 0), finger: Int?.none) }
        }
        while ghostFingers.count < touches.count {
            let finger = TouchMarker.make()
            finger.borderWidth = 1.5
            layer?.addSublayer(finger)
            ghostFingers.append(finger)
        }
        for (index, finger) in ghostFingers.enumerated() {
            guard index < touches.count else {
                finger.isHidden = true
                continue
            }
            styleGhost(finger)
            TouchMarker.label(finger, touches[index].finger, scale: window?.backingScaleFactor ?? 2)
            finger.position = touches[index].point
            finger.opacity = Float(touches[index].opacity)
            finger.isHidden = false
        }
        // The pointer shows while no finger is down; pressing, the finger's ring stands for it.
        if let ghostPointer, !moving {
            styleGhostPointer()
            ghostPointerRing.position = viewPoint(ghostPointer)
            ghostPointerRing.isHidden = false
        } else {
            ghostPointerRing.isHidden = true
        }
        CATransaction.commit()
    }

    /// A dotted ring the size of the resting touch cursor: the pointer over another
    /// prototype, near the screen and not on it.
    private func styleGhostPointer() {
        let diameter: CGFloat = 32
        let ring = ghostPointerRing
        guard ring.path == nil else { return }
        ring.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 1, dy: 1), transform: nil)
        ring.fillColor = NSColor(white: 1, alpha: 0.08).cgColor
        ring.strokeColor = NSColor(white: 1, alpha: 0.95).cgColor
        ring.lineWidth = 2
        ring.lineDashPattern = [3, 3]
        ring.shadowColor = NSColor.black.cgColor
        ring.shadowOpacity = 0.45
        ring.shadowRadius = 3
        ring.shadowOffset = .zero
    }

    /// A hollow ring: the person's own finger, echoed from the prototype they are touching.
    /// Not the solid grey of a finger in a recording, nor the accent color of the assistant's.
    private func styleGhost(_ finger: CALayer) {
        style(finger, pressed: true)
        finger.backgroundColor = NSColor(white: 1, alpha: 0.18).cgColor
        finger.borderColor = NSColor(white: 1, alpha: 0.95).cgColor
        finger.borderWidth = 2
        finger.shadowColor = NSColor.black.cgColor
        finger.shadowOpacity = 0.45
        finger.shadowRadius = 3
        finger.shadowOffset = .zero
    }

    // MARK: The assistant's touches

    /// The setting for whether the Viewer shows what the assistant does when it tries the
    /// prototype. On unless switched off.
    public static let showsAssistantTouchesKey = "showsAssistantTouches"
    public static var showsAssistantTouches: Bool {
        UserDefaults.standard.object(forKey: showsAssistantTouchesKey) as? Bool ?? true
    }

    /// The frames still to play of what the assistant did, and how far along they are.
    private var replayFrames: [ViewerSnapshot.Frame] = []
    private var replayIndex = 0
    private var replayClock = 0.0
    /// What to play once this replay is over. Only the newest is kept.
    private var waitingReplay: [ViewerSnapshot.Step]?
    private var waitingReplayStart: LayerID?
    /// The assistant's fingers on the screen now, in screen points.
    private var agentTouches: [Point2] = []
    /// Its pointer or an approaching finger.
    private var agentResting: Point2?
    /// What the prototype has been told and not yet told the end of: the fingers that are
    /// down and where (by the id each was sent with), a pointer hovering. Kept
    /// from what was really sent, so letting go is right even when the steps stop short
    /// of a lift.
    private var agentDown: [Int: Point2] = [:]
    private var agentKeys: [String] = []
    private var agentButtonPoint: Point2?
    private var agentHovers = false

    /// Where its fingers just lifted, and how much of their fade is left.
    private var agentFade: (positions: [CGPoint], left: Double)?
    private var agentFingers = [CALayer(), CALayer()]
    private let agentRest = CALayer()

    /// Whether the assistant's steps are being played.
    public var isReplaying: Bool { replayIndex < replayFrames.count }

    /// What an AI patch says when the assistant's replay presses its Send.
    static let notSentDuringReplay = "Not sent while the agent shows the prototype. Try it yourself to send."


    /// Where the assistant's fingers are drawn now, in view coordinates, for tests.
    var agentFingerPositions: [CGPoint] {
        agentFingers.filter { !$0.isHidden }.map(\.position)
    }

    var showsAgentBadge: Bool { !agentBadge.isHidden }

    /// Plays `steps` on the prototype from its start, at a speed a person can follow, with
    /// the assistant's fingers drawn. This is a showing of what the assistant did to its own
    /// hidden copy (`ViewerSnapshot`), not that run itself. A replay asked for while one is
    /// playing waits for it.
    public func replay(_ steps: [ViewerSnapshot.Step], from start: LayerID? = nil) {
        guard !pausedByAgent else { return }
        urlReview.cancel(in: self)
        debuggerPanel?.close()
        // The prototype is the person's first: not while they are touching it, and not in
        // a Viewer that is out of sight, where it would sit waiting to play later.
        guard !isTouching, !secondFingerDown, !isMagnifying, !isRotating, pinned.isEmpty else { return }
        // Nor while they are touching it through another prototype in the deck.
        guard ghostDown.isEmpty, !ghostPinches else { return }
        guard pressedKeys.isEmpty, ghostKeys.isEmpty, phoneKeys.isEmpty else { return }
        guard heldMouseButtons.isEmpty, ghostButtons.isEmpty else { return }
        if let window, !window.isVisible { return }
        guard !isReplaying else {
            waitingReplay = steps
            waitingReplayStart = start
            return
        }
        let frames = ViewerSnapshot.beats(for: steps, paced: true).compactMap { beat -> ViewerSnapshot.Frame? in
            if case let .frame(frame) = beat { return frame }
            return nil
        }
        guard !frames.isEmpty else { return }
        // The document as it is now: an edit made a moment ago may not have reached here yet.
        runtime.update(document: store.runtimeDocument)
        // On the screen the hidden run the assistant looked at started on.
        runtime.startPage = start
        runtime.restart()
        // The same two first frames the hidden run has had before its steps begin.
        store.runningPrototype(runtime) {
            runtime.tick(dt: 0)
            runtime.tick(dt: ViewerSnapshot.frameLength)
        }
        needsLayout = true
        replayFrames = frames
        replayIndex = 0
        replayClock = 0
        agentFade = nil
        drawAgent()
        wake()
    }

    /// Ends the replay, lifting any finger of the assistant's that is down. The person
    /// touching the prototype does this: it is theirs first.
    public func cancelReplay() {
        guard isReplaying || waitingReplay != nil || agentFade != nil else { return }
        replayFrames = []
        replayIndex = 0
        waitingReplay = nil
        letGo()
        agentFade = nil
        drawAgent()
    }

    /// Takes the assistant's fingers and pointer off the prototype, whatever the steps left
    /// there: a finger that stayed down would hold the prototype for good.
    private func letGo() {
        for (id, point) in agentDown.sorted(by: { $0.key < $1.key }) { runtime.send(.touchEnded(id: id, point)) }
        if !agentTouches.isEmpty { agentFade = (agentTouches.map(viewPoint), Self.touchLinger) }
        if let agentButtonPoint { runtime.send(.mouseButtons([], agentButtonPoint)) }
        agentButtonPoint = nil
        if agentHovers { runtime.send(.hover(nil)) }
        for key in agentKeys { runtime.send(.keyUp(key)) }
        agentKeys.removeAll()
        agentTouches = []
        agentResting = nil
        agentDown = [:]
        agentHovers = false
    }

    /// Moves the replay on by `dt`: one of its frames for each sixtieth of a second, so it
    /// plays at the same speed whatever the display's rate. Returns how many sixtieths of
    /// its own time the prototype runs now, or nil when nothing is being replayed.
    private func playReplay(_ dt: Double) -> Int? {
        if var fade = agentFade {
            fade.left -= dt
            agentFade = fade.left > 0 ? fade : nil
        }
        guard isReplaying else {
            if !agentFingers[0].isHidden || !agentBadge.isHidden { drawAgent() }
            return nil
        }
        replayClock += dt
        guard replayClock >= ViewerSnapshot.frameLength - 1e-9 else {
            drawAgent()
            return 0
        }
        // A slow frame does not earn a burst of them afterwards.
        replayClock = min(replayClock - ViewerSnapshot.frameLength, ViewerSnapshot.frameLength)
        let frame = replayFrames[replayIndex]
        replayIndex += 1
        for event in frame.events {
            runtime.send(event)
            switch event {
            case let .touchDown(point), let .touchMoved(point): agentDown[0] = point
            case .touchUp: agentDown[0] = nil
            case let .touchBegan(id, point), let .touchChanged(id, point): agentDown[id] = point
            case let .touchEnded(id, _), let .touchCancelled(id): agentDown[id] = nil
            case let .hover(point): agentHovers = point != nil
            case let .mouseButtons(buttons, point): agentButtonPoint = buttons.isEmpty ? nil : point
            case let .keyDown(key): agentKeys.append(key)
            case let .keyUp(key): agentKeys.removeAll { $0.utf8.elementsEqual(key.utf8) }
            default: break
            }
        }
        if frame.fingers.isEmpty, !agentTouches.isEmpty {
            agentFade = (agentTouches.map(viewPoint), Self.touchLinger)
        } else if !frame.fingers.isEmpty {
            agentFade = nil
        }
        agentTouches = frame.fingers
        agentResting = frame.resting
        if !isReplaying {
            replayFrames = []
            replayIndex = 0
            letGo()
            if let next = waitingReplay {
                waitingReplay = nil
                replay(next, from: waitingReplayStart)
            }
        }
        drawAgent()
        return frame.ticks
    }

    /// Draws the assistant's fingers and its badge as they are now.
    private func drawAgent() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var touches: [(CGPoint, Double)] = agentTouches.map { (viewPoint($0), 1) }
        if touches.isEmpty, let fade = agentFade {
            touches = fade.positions.map { ($0, max(fade.left / Self.touchLinger, 0)) }
        }
        while agentFingers.count < touches.count {
            let finger = CALayer()
            finger.zPosition = 10
            layer?.addSublayer(finger)
            agentFingers.append(finger)
        }
        for (index, finger) in agentFingers.enumerated() {
            guard index < touches.count else {
                finger.isHidden = true
                continue
            }
            styleAgent(finger, pressed: true)
            finger.position = touches[index].0
            finger.opacity = Float(touches[index].1)
            finger.isHidden = false
        }
        if let resting = agentResting, agentTouches.isEmpty || agentButtonPoint != nil {
            styleAgent(agentRest, pressed: agentButtonPoint != nil)
            agentRest.position = viewPoint(resting)
            agentRest.isHidden = false
        } else {
            agentRest.isHidden = true
        }
        agentBadge.isHidden = !(isReplaying || agentFade != nil)
        CATransaction.commit()
    }

    /// The touch cursor's look in the accent color: the assistant's finger, not the person's.
    private func styleAgent(_ finger: CALayer, pressed: Bool) {
        style(finger, pressed: pressed)
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        finger.backgroundColor = accent.withAlphaComponent(pressed ? 0.7 : 0.35).cgColor
        finger.borderColor = NSColor(white: 1, alpha: 0.95).cgColor
        // A white ring and a shadow keep it in sight on any color, the accent color included.
        finger.borderWidth = 2
        finger.shadowColor = NSColor.black.cgColor
        finger.shadowOpacity = 0.35
        finger.shadowRadius = 3
        finger.shadowOffset = .zero
    }

    /// Says whose fingers these are, at the top of the Viewer, while they are at work.
    private lazy var agentBadge: CALayer = {
        let title = NSAttributedString(string: "Agent", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let size = title.size()
        let text = CATextLayer()
        text.string = title
        text.contentsScale = window?.backingScaleFactor ?? 2
        text.frame = CGRect(x: 9, y: 3, width: ceil(size.width), height: ceil(size.height))
        let badge = CALayer()
        badge.bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 18, height: ceil(size.height) + 6)
        badge.cornerRadius = badge.bounds.height / 2
        badge.backgroundColor = (NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue).cgColor
        badge.zPosition = 11
        badge.isHidden = true
        badge.addSublayer(text)
        layer?.addSublayer(badge)
        return badge
    }()

    private func placeAgentBadge() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        agentBadge.position = CGPoint(x: bounds.midX, y: bounds.height - 12 - agentBadge.bounds.height / 2)
        CATransaction.commit()
    }

    /// Captures one clean rectangular frame into `recorder` without display corner masking
    /// or editor-only overlays.
    private func appendCleanFrame(to recorder: PrototypeRecorder, layer: CALayer, at seconds: Double) {
        let savedCornerRadius = layer.cornerRadius
        let savedMasksToBounds = layer.masksToBounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = 0
        layer.masksToBounds = false
        highlightLayer.isHidden = true
        timingBadge?.isHidden = true
        workingOverlay.setHiddenForCapture(true)
        CATransaction.commit()
        recorder.append(layer, at: seconds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = savedCornerRadius
        layer.masksToBounds = savedMasksToBounds
        highlightLayer.isHidden = false
        timingBadge?.isHidden = false
        workingOverlay.setHiddenForCapture(false)
        CATransaction.commit()
    }

    /// Starts capturing the Viewer into a movie at `url`. `touches` says whether it shows
    /// where fingers touch; left out, the app's setting decides.
    public func startRecording(to url: URL, wallClock: Bool = true, touches: Bool? = nil) throws {
        guard recorder == nil, let layer else { return }
        if debuggerPanel != nil {
            debuggerPanel?.close()
            // The first frame is appended before the next display callback.
            host.renderCurrent()
        }
        recordsTouches = touches ?? Self.recordsTouchesByDefault
        lifted = nil
        let created = try PrototypeRecorder(size: bounds.size, url: url)
        setAgentPaused(false)
        urlReview.cancel(in: self)
        recorder = created
        recordingStart = CACurrentMediaTime()
        recordedTime = 0
        usesWallClock = wallClock
        appendCleanFrame(to: created, layer: layer, at: 0)
    }

    /// Stops capturing and closes the movie. Returns its location, or nil if it failed.
    public func stopRecording() async -> URL? {
        guard let finished = recorder, let layer else { return nil }
        lifted = nil
        // One last picture so the movie lasts until now, even if nothing was moving.
        appendCleanFrame(to: finished, layer: layer, at: usesWallClock ? CACurrentMediaTime() - recordingStart : recordedTime)
        recorder = nil
        return await finished.finish() ? finished.url : nil
    }

    // MARK: Touch cursor

    /// The Viewer stands for a phone, so the pointer over it is a fingertip, not an arrow.
    public static let touchCursor = makeTouchCursor(pressed: false)
    /// The fingertip while it is touching the screen: smaller and more solid.
    public static let pressedTouchCursor = makeTouchCursor(pressed: true)

    private static func makeTouchCursor(pressed: Bool) -> NSCursor {
        let side: CGFloat = 40
        let diameter: CGFloat = pressed ? 26 : 32
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let inset = (side - diameter) / 2
            let circle = NSBezierPath(ovalIn: NSRect(x: inset, y: inset, width: diameter, height: diameter))
            // Grey with a light and a dark ring, so it reads on any prototype.
            NSColor(white: 0.5, alpha: pressed ? 0.6 : 0.35).setFill()
            circle.fill()
            NSColor(white: 0, alpha: 0.3).setStroke()
            circle.lineWidth = 1
            circle.stroke()
            let inner = NSBezierPath(ovalIn: NSRect(x: inset, y: inset, width: diameter, height: diameter).insetBy(dx: 1, dy: 1))
            NSColor(white: 1, alpha: 0.7).setStroke()
            inner.lineWidth = 1
            inner.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }

    private var isTouching = false
    /// The press under way picked a view instead of touching: its drags and its release
    /// are not touches either, so the prototype, the mirror and a recording never see a
    /// touch end with no beginning.
    private(set) var isPressPicking = false
    private var cursorArea: NSTrackingArea?

    /// Whether a click right now picks a view to reference in the assistant instead of touching
    /// the prototype: pick mode toggled in Agent mode, Command-Click in Agent mode, or
    /// Option-Command-Click in either mode.
    func isPickingView(modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        if store.isPickingViewerView { return true }
        if modifiers.contains([.option, .command]) { return true }
        return store.viewMode == .agent && modifiers.contains(.command)
    }

    /// The view to reference for a click at `point`, as the document writes it. Inside a
    /// component the Viewer shows a stand-in instance whose views have derived ids, so a hit
    /// is mapped back through `inspectionMap` to the definition's view.
    func pickCandidate(at point: Point2) -> LayerID? {
        let hits = host.runtime.resolved.hitTest(point, options: .editing)
        let document = store.document
        var written: [LayerID: LayerID] = [:]
        if let map = host.runtime.inspectionMap {
            for layer in document.screen.flattened { written[map(layer.id)] = layer.id }
        }
        let candidates = hits.compactMap { hit in document.layer(hit) != nil ? hit : written[hit] }
        return candidates.first(where: { $0 != document.screen.id }) ?? candidates.first
    }

    private func showTouchCursor(modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if !isTouching, isPickingView(modifiers: modifiers) {
            NSCursor.crosshair.set()
            return
        }
        // In 3D mode the cell's open hand is the cursor over the phone.
        if isTiltInspecting, !isTouching { return }
        if let cursor = services?.prototypeCursor { cursor.set(); return }
        (isTouching ? Self.pressedTouchCursor : Self.touchCursor).set()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea) }
        // The Viewer is a floating panel that is often not the key window, so the cursor
        // has to follow the pointer whichever window is active.
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        cursorArea = area
    }

    public override func resetCursorRects() {
        if isTiltInspecting, !isTouching, !isPickingView() { return }
        let cursor = (!isTouching && isPickingView()) ? NSCursor.crosshair : (services?.prototypeCursor ?? (isTouching ? Self.pressedTouchCursor : Self.touchCursor))
        addCursorRect(bounds, cursor: cursor)
    }

    /// Maps a window-space pointer location into this view's local bounds (AppKit Y-up),
    /// overridden by `ViewerDeckCell` when the screen is tilted in 3D so ray-plane unprojection
    /// keeps touches and view picking pixel-accurate at any 3D angle.
    var screenPointFromWindow: ((NSPoint) -> CGPoint?)?

    /// Set by a framed `ViewerDeckCell` in 3D mode, where a drag turns the phone: the Viewer
    /// shows no touch cursor and sends no hover, unless a view is being picked.
    var isTiltInspecting = false {
        didSet {
            guard isTiltInspecting != oldValue else { return }
            window?.invalidateCursorRects(for: self)
        }
    }

    /// Where `event` is on the screen, or nil where a tilted screen has no point under it (it
    /// faces away, or the ray runs along it).
    func screenLocation(for event: NSEvent) -> CGPoint? {
        if let screenPointFromWindow { return screenPointFromWindow(event.locationInWindow) }
        return convert(event.locationInWindow, from: nil)
    }

    /// Where `event` is on the screen; a drag that leaves a tilted screen goes on from where
    /// the flat screen would have it.
    func viewLocation(for event: NSEvent) -> CGPoint {
        screenLocation(for: event) ?? convert(event.locationInWindow, from: nil)
    }

    public override func cursorUpdate(with event: NSEvent) { showTouchCursor(modifiers: event.modifierFlags) }
    public override func mouseEntered(with event: NSEvent) { showTouchCursor(modifiers: event.modifierFlags) }
    public override func mouseMoved(with event: NSEvent) {
        // No button is down while the pointer moves: one still held here was let go elsewhere.
        if !heldMouseButtons.subtracting(.left).isEmpty { releaseLostButtons(at: viewLocation(for: event)) }
        let picking = isPickingView(modifiers: event.modifierFlags)
        // Over a screen that faces away, or in 3D mode, there is nothing to hover.
        guard let location = screenLocation(for: event), !isTiltInspecting || picking else {
            hoveredPickLayer = nil
            pointer = nil
            hover(nil)
            return
        }
        showTouchCursor(modifiers: event.modifierFlags)
        let point = artboardPoint(view: location)
        if !isTouching, isPickingView(modifiers: event.modifierFlags) {
            pointer = location
            hoveredPickLayer = pickCandidate(at: point)
            hover(nil)
            return
        }
        hoveredPickLayer = nil
        hover(point)
        trackFingers(to: location, modifiers: event.modifierFlags)
    }

    public override func mouseExited(with event: NSEvent) {
        if !isTouching { NSCursor.arrow.set() }
        hoveredPickLayer = nil
        hover(nil)
        pointer = nil
        if !secondFingerDown { setSecondFinger(hidden: true) }
    }

    /// Only prototypes with a Hover patch hear about a pointer that is not touching, so
    /// moving the pointer over any other prototype costs no frames.
    private func hover(_ point: Point2?) {
        // The person's pointer drifting over the Viewer is not part of what is being shown.
        // The others are told wherever the pointer is, replay here or not (one that began
        // under the pointer must not leave it resting in them for good), and whatever this
        // prototype uses: another may have a Hover patch when this one has none.
        mirror?.broadcast(.hover(point), from: self)
        guard !isReplaying else { return }
        guard !pausedByAgent, runtime.usesHover else { return }
        runtime.send(.hover(point))
        wake()
    }

    // MARK: Two fingers

    // Holding Option puts a second finger on the screen, mirrored from the pointer through
    // a pivot that starts in the middle. Pressing then puts both fingers down, as two
    // touches of their own, and dragging spreads and turns them around the pivot. Holding
    // Shift as well moves the pivot with the pointer, so both fingers travel together:
    // before pressing, to put them somewhere else, and while pressing, to pan with two.
    private let secondFinger = CALayer()
    /// The point the fingers mirror through, in view coordinates. nil is the middle.
    private var pivot: CGPoint?
    /// Where the pointer was last seen over the Viewer, in view coordinates.
    private var pointer: CGPoint?
    /// Whether the mirrored finger is down with the mouse's: finger 1 beside finger 0.
    private var secondFingerDown = false
    private var modifierMonitor: Any?

    private var currentPivot: CGPoint { pivot ?? CGPoint(x: bounds.midX, y: bounds.midY) }

    /// Where the second finger is, in view coordinates, while it is showing.
    var secondFingerPosition: CGPoint? { secondFinger.isHidden ? nil : secondFinger.position }

    func artboardPoint(view point: CGPoint) -> Point2 {
        Point2(x: (point.x - origin.x) / scale, y: (bounds.height - point.y - origin.y) / scale)
    }

    private func setSecondFinger(hidden: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        secondFinger.isHidden = hidden
        CATransaction.commit()
    }

    /// The look of the touch cursor, for a finger that is drawn as a layer.
    private func style(_ finger: CALayer, pressed: Bool) {
        let diameter: CGFloat = pressed ? 26 : 32
        finger.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        finger.cornerRadius = diameter / 2
        finger.backgroundColor = NSColor(white: 0.5, alpha: pressed ? 0.6 : 0.35).cgColor
        finger.borderColor = NSColor(white: 1, alpha: 0.7).cgColor
    }

    private func placeSecondFinger() {
        guard let pointer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        style(secondFinger, pressed: secondFingerDown)
        secondFinger.position = TwoFingerGesture.mirror(of: pointer, through: currentPivot)
        secondFinger.isHidden = false
        CATransaction.commit()
    }

    private func trackFingers(to location: CGPoint, modifiers: NSEvent.ModifierFlags) {
        let before = pointer
        pointer = location
        guard modifiers.contains(.option) || secondFingerDown else {
            setSecondFinger(hidden: true)
            return
        }
        // With Shift the pivot travels with the pointer, so both fingers move as one.
        if modifiers.contains(.shift), let before {
            let middle = currentPivot
            pivot = CGPoint(x: middle.x + location.x - before.x, y: middle.y + location.y - before.y)
        }
        placeSecondFinger()
    }

    private func modifiersChanged(_ modifiers: NSEvent.ModifierFlags) {
        guard let pointer else { return }
        if !isTouching, isPickingView(modifiers: modifiers) {
            showTouchCursor(modifiers: modifiers)
            hoveredPickLayer = pickCandidate(at: artboardPoint(view: pointer))
            if !secondFingerDown { setSecondFinger(hidden: true) }
            return
        }
        hoveredPickLayer = nil
        showTouchCursor(modifiers: modifiers)
        if modifiers.contains(.option) {
            placeSecondFinger()
        } else if !secondFingerDown {
            setSecondFinger(hidden: true)
            // Letting go of Option puts the pivot back in the middle, as the Simulator does.
            pivot = nil
        }
    }

    // A trackpad pinch or twist over the Viewer is a pinch the Mac has already recognized:
    // the prototype is told of it as such, with no fingers (`InputEvent.pinchBegan`).
    private var pinchScale = 1.0
    private var pinchRotation = 0.0
    // Spreading and turning are two gestures to AppKit, each with its own start and end.
    // They are one pinch here, which lasts until both are over.
    private var isMagnifying = false
    private var isRotating = false

    /// `active` names the flag rather than lending it (`inout`): this reads both flags, and
    /// reading one that is lent out for the call stops the app.
    private func pinch(_ event: NSEvent, active: ReferenceWritableKeyPath<ViewerView, Bool>, change: () -> Void) {
        let wasPinching = isMagnifying || isRotating
        if event.phase.contains(.began) {
            setAgentPaused(false)
            cancelReplay()
            self[keyPath: active] = true
        }
        guard self[keyPath: active] else { return }
        if !wasPinching {
            pinchScale = 1
            pinchRotation = 0
            sendInput(.pinchBegan(artboardPoint(event)))
        }
        change()
        sendInput(.pinchChanged(scale: pinchScale, rotation: pinchRotation))
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            self[keyPath: active] = false
            if !isMagnifying, !isRotating { sendInput(.pinchEnded) }
        }
        wake()
    }

    public override func magnify(with event: NSEvent) {
        pinch(event, active: \.isMagnifying) { pinchScale = max(pinchScale * (1 + event.magnification), 0.05) }
    }

    public override func rotate(with event: NSEvent) {
        // AppKit turns counter-clockwise for positive values; layers turn clockwise.
        pinch(event, active: \.isRotating) { pinchRotation -= Double(event.rotation) }
    }

    // MARK: Input

    private func artboardPoint(_ event: NSEvent) -> Point2 {
        artboardPoint(view: viewLocation(for: event))
    }

    // MARK: Mouse buttons

    /// The mouse buttons held over the screen, as the prototype was last told
    /// (`InputEvent.mouseButtons`). The left is also finger 0; the right and middle touch
    /// nothing, so a framed phone still turns under a right-drag: only a Mouse patch reads them.
    private(set) var heldMouseButtons: MouseButtons = []
    /// The buttons AppKit holds down now (`NSEvent.pressedMouseButtons`); tests replace it.
    var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }

    /// Tells the prototype which buttons are held now, and where the pointer is.
    private func holdButtons(_ buttons: MouseButtons, at location: CGPoint) {
        guard buttons != heldMouseButtons else { return }
        // A press while the assistant shows something is not the person taking over (the
        // right button turns a framed phone): only a release goes through then.
        if isReplaying, !buttons.isSubset(of: heldMouseButtons) { return }
        heldMouseButtons = buttons
        sendInput(.mouseButtons(buttons, artboardPoint(view: location)))
        wake()
    }

    /// Lets go of a right or middle button AppKit no longer holds: its release went
    /// elsewhere (a framed phone's orbit drag follows the right button until it lifts).
    private func releaseLostButtons(at location: CGPoint) {
        let lost = heldMouseButtons.subtracting(.left).subtracting(.pressed(pressedMouseButtons()))
        if !lost.isEmpty { holdButtons(heldMouseButtons.subtracting(lost), at: location) }
    }

    /// The pointer moved with the right or middle button held: the prototype follows it.
    private func dragHeldButtons(_ event: NSEvent) {
        guard !heldMouseButtons.subtracting(.left).isEmpty, !isReplaying else { return }
        sendInput(.mouseButtons(heldMouseButtons, artboardPoint(event)))
        wake()
    }

    // MARK: Pressure

    /// How Origami's Viewer measures a press (`DEViewerController.mm`): what AppKit reads
    /// when a button goes down, then what a Force Touch trackpad or a tablet reads as it is
    /// pressed harder, scaled to UIKit's units. Nothing here is made up: a mouse without
    /// pressure reads 1 while its button is down, as AppKit says.
    enum Pressure {
        /// Origami's `kInitialClickPressure`, `kSecondaryClickPressure` and `kMaxClickPressure`:
        /// a click, a force click, and the hardest a 3D Touch screen reads.
        static let click = 1.0, forceClick = 3.0, most = 6.667

        /// Origami's `scaleRange`.
        private static func scale(_ value: Double, _ from: ClosedRange<Double>, _ to: ClosedRange<Double>) -> Double {
            to.lowerBound + (value - from.lowerBound) / (from.upperBound - from.lowerBound) * (to.upperBound - to.lowerBound)
        }

        /// A Force Touch trackpad (`pressureChange(with:)`): the pressure within a stage,
        /// counted on from the stage. The click's stage runs from 1 to 3, the force click's
        /// from 3 to 6.667; before the click it is the pressure as it is.
        static func forceTouch(pressure: Double, stage: Int) -> Double {
            let staged = pressure + Double(stage)
            if (1...2).contains(staged) { return scale(staged, 1...2, click...forceClick) }
            if staged > 2 { return scale(staged, 2...3, forceClick...most) }
            return pressure
        }

        /// A tablet's pen, whose pressure runs from 0 to 1: scaled to the whole range.
        static func tablet(_ pressure: Double) -> Double {
            scale(pressure, 0...1, 0...most)
        }
    }

    /// How hard the mouse presses now, as Origami's Viewer keeps it: one pressure for every
    /// button held and the fingers the left one makes, 0 once a button lifts.
    private(set) var mousePressure = 0.0

    /// The mouse presses this hard now: the fingers it holds down and its buttons say so.
    /// The prototype keeps it finite and not below zero.
    private func press(_ pressure: Double) {
        guard pressure != mousePressure else { return }
        mousePressure = pressure
        sendPressure()
    }

    /// Tells the prototype how hard the fingers and buttons the mouse holds press.
    private func sendPressure() {
        if isTouching {
            sendInput(.touchForce(id: 0, mousePressure))
            // The mirrored finger is pressed by the same press.
            if secondFingerDown { sendInput(.touchForce(id: 1, mousePressure)) }
        }
        if !heldMouseButtons.isEmpty { sendInput(.mouseForce(mousePressure)) }
        wake()
    }

    /// A button came down: its press is what AppKit read then, as in Origami's Viewer,
    /// where a button going down sets the one pressure every button shares.
    private func pressedButton(_ event: NSEvent) {
        mousePressure = Double(event.pressure)
        sendPressure()
    }

    /// A button lifted: Origami's Viewer sets the pressure to 0, for what is still held too.
    private func liftedButton() {
        press(0)
    }

    /// A Force Touch trackpad pressed harder or softer.
    public override func pressureChange(with event: NSEvent) {
        press(Pressure.forceTouch(pressure: Double(event.pressure), stage: event.stage))
        super.pressureChange(with: event)
    }

    /// A tablet's pen, which sends no pressure events of its own.
    public override func tabletPoint(with event: NSEvent) {
        press(Pressure.tablet(Double(event.pressure)))
        super.tabletPoint(with: event)
    }

    /// A drag from a tablet that makes no pressure events: its pressure comes with it.
    private func dragPressure(_ event: NSEvent) {
        guard event.subtype == .tabletPoint, !event.associatedEventsMask.contains(.pressure) else { return }
        press(Pressure.tablet(Double(event.pressure)))
    }

    public override func rightMouseDown(with event: NSEvent) {
        setAgentPaused(false)
        let location = viewLocation(for: event)
        holdButtons(heldMouseButtons.union(.right), at: location)
        pressedButton(event)
        // Let a framed `ViewerDeckCell` handle right-drag-to-orbit even when starting over the screen.
        superview?.rightMouseDown(with: event)
        releaseLostButtons(at: location)
    }

    public override func rightMouseDragged(with event: NSEvent) {
        dragHeldButtons(event)
        dragPressure(event)
        super.rightMouseDragged(with: event)
    }

    public override func rightMouseUp(with event: NSEvent) {
        holdButtons(heldMouseButtons.subtracting(.right), at: viewLocation(for: event))
        liftedButton()
        super.rightMouseUp(with: event)
    }

    /// Any button past the right counts as the middle, and any of them lifting lets it go,
    /// as in Origami's Viewer.
    public override func otherMouseDown(with event: NSEvent) {
        setAgentPaused(false)
        let location = viewLocation(for: event)
        holdButtons(heldMouseButtons.union(.middle), at: location)
        pressedButton(event)
        super.otherMouseDown(with: event)
        releaseLostButtons(at: location)
    }

    public override func otherMouseDragged(with event: NSEvent) {
        dragHeldButtons(event)
        dragPressure(event)
        super.otherMouseDragged(with: event)
    }

    public override func otherMouseUp(with event: NSEvent) {
        holdButtons(heldMouseButtons.subtracting(.middle), at: viewLocation(for: event))
        liftedButton()
        super.otherMouseUp(with: event)
    }

    /// Even a cancellation reports the remaining fingers, not the ones that left.
    private func readTrackpad(_ event: NSEvent) {
        guard allowedTouchTypes.contains(.indirect), window?.isKeyWindow == true else { return }
        let fingers = event.touches(matching: .touching, in: self).compactMap { touch -> TrackpadFinger? in
            guard touch.type == .indirect else { return nil }
            return TrackpadFinger(identity: touch.identity as AnyObject, position: touch.normalizedPosition)
        }
        reportTrackpad(fingers)
    }

    func reportTrackpad(_ fingers: [TrackpadFinger]) {
        guard runtime.usesTrackpad, !isReplaying else { return }
        runtime.setDevice("trackpad.touches", TrackpadFinger.snapshot(fingers, pressure: mousePressure, buttons: heldMouseButtons))
        wake()
    }

    public override func touchesBegan(with event: NSEvent) {
        readTrackpad(event)
        super.touchesBegan(with: event)
    }

    public override func touchesMoved(with event: NSEvent) {
        readTrackpad(event)
        super.touchesMoved(with: event)
    }

    public override func touchesEnded(with event: NSEvent) {
        readTrackpad(event)
        super.touchesEnded(with: event)
    }

    public override func touchesCancelled(with event: NSEvent) {
        readTrackpad(event)
        super.touchesCancelled(with: event)
    }

    /// Mouse observes the unscaled delta. Only a map under the pointer consumes it.
    public override func scrollWheel(with event: NSEvent) {
        setAgentPaused(false)
        let point = artboardPoint(event)
        let scroll = InputEvent.scrollWheel(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, at: point)
        mirror?.broadcast(scroll, from: self)
        if !isReplaying, runtime.usesScrollWheel {
            handlingMirroredInput = false
            runtime.send(scroll)
            wake()
            if runtime.wheelMap(at: point) != nil { return }
        }
        super.scrollWheel(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        // Control-drag tilts a framed 3D phone instead of touching the prototype.
        if event.modifierFlags.contains(.control), screenPointFromWindow != nil {
            superview?.mouseDown(with: event)
            return
        }
        // Picking a rendered view references it in the assistant without sending a touch:
        // active pick mode, Command-Click in Agent mode, or Option-Command-Click in either mode.
        if isPickingView(modifiers: event.modifierFlags) {
            let point = artboardPoint(event)
            if let hit = pickCandidate(at: point) {
                hoveredPickLayer = nil
                isPressPicking = true
                store.pickLayerFromViewer(hit)
                showTouchCursor(modifiers: event.modifierFlags)
                return
            }
            if store.isPickingViewerView {
                store.isPickingViewerView = false
                hoveredPickLayer = nil
                isPressPicking = true
                showTouchCursor(modifiers: event.modifierFlags)
                return
            }
        }
        setAgentPaused(false)
        cancelReplay()
        window?.makeFirstResponder(self)
        isTouching = true
        showTouchCursor()
        let location = viewLocation(for: event)
        pointer = location
        sendInput(.touchBegan(id: 0, artboardPoint(view: location)), from: event)
        if event.modifierFlags.contains(.option) {
            // Two fingers come down: the pointer's and its mirror image.
            secondFingerDown = true
            placeSecondFinger()
            sendInput(.touchBegan(id: 1, artboardPoint(view: TwoFingerGesture.mirror(of: location, through: currentPivot))))
        }
        holdButtons(heldMouseButtons.union(.left), at: location)
        pressedButton(event)
        wake()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard !isPressPicking else { return }
        showTouchCursor()
        let location = viewLocation(for: event)
        sendInput(.touchChanged(id: 0, artboardPoint(view: location)))
        if secondFingerDown {
            // The twin mirrors the pointer; with Shift the pivot comes along instead, and
            // the two fingers pan side by side.
            trackFingers(to: location, modifiers: event.modifierFlags)
            sendInput(.touchChanged(id: 1, artboardPoint(view: TwoFingerGesture.mirror(of: location, through: currentPivot))))
        } else {
            pointer = location
        }
        dragPressure(event)
        wake()
    }

    public override func mouseUp(with event: NSEvent) {
        if isPressPicking {
            isPressPicking = false
            return
        }
        isTouching = false
        let location = viewLocation(for: event)
        if secondFingerDown {
            let twin = TwoFingerGesture.mirror(of: location, through: currentPivot)
            fingersLifted([location, twin])
            secondFingerDown = false
            sendInput(.touchEnded(id: 0, artboardPoint(view: location)), from: event)
            sendInput(.touchEnded(id: 1, artboardPoint(view: twin)))
            holdButtons(heldMouseButtons.subtracting(.left), at: location)
            liftedButton()
            window?.invalidateCursorRects(for: self)
            trackFingers(to: location, modifiers: event.modifierFlags)
            wake()
            return
        }
        // A drag can end outside the Viewer, where the arrow belongs again.
        if bounds.contains(location) {
            showTouchCursor()
        } else {
            NSCursor.arrow.set()
        }
        window?.invalidateCursorRects(for: self)
        pointer = location
        fingersLifted([location])
        sendInput(.touchEnded(id: 0, artboardPoint(view: location)), from: event)
        holdButtons(heldMouseButtons.subtracting(.left), at: location)
        liftedButton()
        wake()
    }

    private func keyNames(_ event: NSEvent) -> [String] {
        guard let characters = event.characters, !characters.isEmpty else { return [] }
        let alternate: String?
        if event.keyCode == 53 {
            alternate = String(UnicodeScalar(NSTextMovement.cancel.rawValue)!)
        } else if !event.modifierFlags.intersection([.option, .control]).isEmpty {
            alternate = event.charactersIgnoringModifiers
        } else if !event.modifierFlags.intersection([.shift, .capsLock]).isEmpty {
            alternate = characters.localizedLowercase
        } else {
            alternate = nil
        }
        if let alternate, !alternate.isEmpty, alternate != characters { return [characters, alternate] }
        return [characters]
    }

    /// While a text field has focus, every key belongs to it: none reaches a Keyboard patch.
    private func type(_ event: NSEvent) -> Bool {
        guard runtime.isEditingText, !event.modifierFlags.contains(.command) else { return false }
        // Control combinations and dead keys (Option-E, waiting for its letter) type nothing.
        guard !event.modifierFlags.contains(.control), let characters = event.characters,
              let first = characters.unicodeScalars.first else { return true }
        switch Int(first.value) {
        case 0x0D, 0x03: if !event.isARepeat { sendInput(.submit) }
        case 0x7F, 0x08: sendInput(.deleteBackward)
        // Arrows, function keys and Forward Delete: the caret is always at the end.
        case 0xF700...0xF8FF: break
        default:
            let printable = String(String.UnicodeScalarView(characters.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
            if !printable.isEmpty { sendInput(.text(printable)) }
        }
        wake()
        return true
    }

    /// Edit > Paste while a text field has focus types what is on the pasteboard.
    @objc func paste(_ sender: Any?) {
        setAgentPaused(false)
        cancelReplay()
        guard runtime.isEditingText, let text = NSPasteboard.general.string(forType: .string) else { return }
        // A field is one line of printable text, and not a whole book.
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        let printable = String(String.UnicodeScalarView(line.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }).prefix(5000))
        guard !printable.isEmpty else { return }
        sendInput(.text(printable))
        wake()
    }

    /// Keys for which `keyDown` actually emitted `.keyDown` to the runtime (excluding keys
    /// consumed by text editing or command shortcuts) so `keyUp` never emits orphan events.
    private var pressedKeys: [UInt16: [String]] = [:]

    /// Lets go of a finger or pinch still down when the Viewer goes away mid-gesture (the
    /// panel hidden, the window closed): the mouse-up or pinch end never arrives here then,
    /// and the prototype would hold the touch for ever. Resting fingers lift too.
    func cancelTouches() {
        if runtime.usesTrackpad { runtime.setDevice("trackpad.touches", .array([])) }
        isPressPicking = false
        cancelPins()
        if isTouching {
            isTouching = false
            sendInput(.touchCancelled(id: 0))
            if secondFingerDown { sendInput(.touchCancelled(id: 1)) }
            secondFingerDown = false
        }
        if isMagnifying || isRotating {
            isMagnifying = false
            isRotating = false
            sendInput(.pinchEnded)
        }
        if !heldMouseButtons.isEmpty {
            heldMouseButtons = []
            sendInput(.mouseButtons([], .zero))
        }
        mousePressure = 0
    }

    private func releasePressedKeys() {
        guard !pressedKeys.isEmpty else { return }
        for key in Set(pressedKeys.values.joined()).sorted() { sendInput(.keyUp(key)) }
        pressedKeys.removeAll()
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        // Escape and the shortcuts that lift resting fingers go elsewhere now.
        if resigned { cancelPins() }
        return resigned
    }

    public override func keyDown(with event: NSEvent) {
        setAgentPaused(false)
        cancelReplay()
        // While a text field has focus every key is its own, these shortcuts too.
        if type(event) { return }
        if pinShortcut(event) { return }
        let keys = keyNames(event)
        guard !event.modifierFlags.contains(.command), !keys.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if !event.isARepeat, pressedKeys[event.keyCode] == nil {
            for key in keys where !pressedKeys.values.contains(where: { $0.contains(key) }) {
                sendInput(.keyDown(key), from: event)
            }
            pressedKeys[event.keyCode] = keys
        }
        wake()
    }

    public override func keyUp(with event: NSEvent) {
        // Modifiers may have changed since the press.
        guard let keys = pressedKeys.removeValue(forKey: event.keyCode) else { return }
        for key in keys where !pressedKeys.values.contains(where: { $0.contains(key) }) {
            sendInput(.keyUp(key), from: event)
        }
        wake()
    }

    // MARK: Resting fingers

    /// The fingers Option-3 to Option-0 left resting on the screen, by id, in screen points.
    private var pinned: [Int: Point2] = [:]
    private var pinMarkers: [Int: CALayer] = [:]

    /// Where each resting finger is drawn now, by its number, in view coordinates, for tests.
    var pinnedFingerPositions: [Int: CGPoint] {
        Dictionary(uniqueKeysWithValues: pinMarkers.filter { !$0.value.isHidden }.map {
            (PinnedTouches.finger(ofID: $0.key), $0.value.position)
        })
    }

    /// Option-3 to Option-0 put that finger down where the pointer is, or lift it; Escape
    /// cancels them all. Whether `event` was one of these shortcuts and is done with: any
    /// other key, or one of these while it cannot apply, is the prototype's as before.
    private func pinShortcut(_ event: NSEvent) -> Bool {
        if PinnedTouches.isEscape(keyCode: event.keyCode, modifiers: event.modifierFlags) {
            guard !pinned.isEmpty else { return false }
            if !event.isARepeat { cancelPins() }
            return true
        }
        guard let finger = PinnedTouches.finger(keyCode: event.keyCode, modifiers: event.modifierFlags) else { return false }
        let id = PinnedTouches.id(ofFinger: finger)
        if pinned[id] != nil {
            // Held down, the key repeats: the finger it put down stays.
            if !event.isARepeat { liftPin(id, from: event) }
            return true
        }
        guard let point = pinPoint(modifiers: event.modifierFlags) else { return false }
        // That finger is held here already, from another prototype in the deck.
        if event.isARepeat || ghostDown[id] != nil { return true }
        cancelReplay()
        pinned[id] = point
        sendInput(.touchBegan(id: id, point), from: event)
        drawPins()
        wake()
        return true
    }

    /// Where a finger would rest now: under the pointer, when it is over the screen and
    /// touching there is what a click would do (not picking a view, not turning the phone).
    private func pinPoint(modifiers: NSEvent.ModifierFlags) -> Point2? {
        guard let pointer, bounds.contains(pointer), !isTiltInspecting, !isPickingView(modifiers: modifiers) else { return nil }
        let point = artboardPoint(view: pointer)
        let size = host.screenSize
        guard point.x.isFinite, point.y.isFinite, (0...size.width).contains(point.x), (0...size.height).contains(point.y) else { return nil }
        return point
    }

    private func liftPin(_ id: Int, from event: NSEvent) {
        guard let point = pinned.removeValue(forKey: id) else { return }
        fingersLifted([viewPoint(point)])
        sendInput(.touchEnded(id: id, point), from: event)
        drawPins()
        wake()
    }

    /// Takes every resting finger off the screen without its touch ending: Escape, or the
    /// keys going elsewhere, the Viewer going away, the prototype starting over.
    func cancelPins() {
        guard !pinned.isEmpty else { return }
        for id in pinned.keys.sorted() { sendInput(.touchCancelled(id: id)) }
        pinned = [:]
        drawPins()
        wake()
    }

    /// Draws a marker with its number where each resting finger is.
    private func drawPins() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, marker) in pinMarkers where pinned[id] == nil {
            marker.removeFromSuperlayer()
            pinMarkers[id] = nil
        }
        for (id, point) in pinned {
            let marker: CALayer
            if let existing = pinMarkers[id] {
                marker = existing
            } else {
                marker = TouchMarker.make()
                marker.borderWidth = 1
                layer?.addSublayer(marker)
                pinMarkers[id] = marker
            }
            style(marker, pressed: true)
            TouchMarker.label(marker, PinnedTouches.finger(ofID: id), scale: window?.backingScaleFactor ?? 2)
            marker.position = viewPoint(point)
            marker.isHidden = false
        }
        CATransaction.commit()
    }

    #if DEBUG
    @objc func injected() {
        needsLayout = true
        needsDisplay = true
    }
    #endif
}

extension ViewerView: NSMenuItemValidation {
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(paste(_:)) {
            // Asks only whether there is text, without reading it: reading is what macOS
            // may show a privacy alert for.
            return runtime.isEditingText && NSPasteboard.general.availableType(from: [.string]) != nil
        }
        return true
    }
}
