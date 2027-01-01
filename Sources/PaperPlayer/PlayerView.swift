#if os(iOS)
import AVFoundation
import PaperEngine
import PaperHost
import PaperModel
import QuartzCore
import SwiftUI
import UIKit

/// Shows a running prototype on a phone and hands it the person's fingers and keys.
/// Everything else a host does is `PrototypeHost`'s; this is the one UIKit view of the player.
public final class PlayerView: UIView, UIKeyInput {
    public let host: PrototypeHost
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    /// Each finger on the glass, by the number the runtime knows it by.
    private var fingers: [ObjectIdentifier: Int] = [:]
    /// Haptics, sound, the clock, the appearance and the camera (`PlayerDevice`).
    private var device: PlayerDevice?
    /// The back camera, for Camera views and the Camera patch. Runs only while one is shown.
    private var camera: PlayerCamera?
    /// Called when three fingers are held down: the player's own bar, since every other
    /// touch belongs to the prototype.
    public var onMenu: (() -> Void)?

    /// Whether the app is in front (the scene is active). Off, the prototype pauses: no
    /// frames, no sound, no clock, as when it leaves the window.
    public var isActive = true {
        didSet {
            guard isActive != oldValue else { return }
            onScreenChanged()
        }
    }

    private var isShowing: Bool { window != nil && isActive }

    public init(host: PrototypeHost) {
        self.host = host
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        layer.addSublayer(host.layer)
        host.onWake = { [weak self] in self?.wake() }
        host.hardware.requestAuthorization = { [weak self] answer in
            guard let self, self.isShowing, var presenter = self.window?.rootViewController else { answer(false); return }
            while let next = presenter.presentedViewController { presenter = next }
            let alert = UIAlertController(title: "Allow device input?", message: "This prototype wants to read Bluetooth devices or game controllers while it is visible.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Don’t allow", style: .cancel) { _ in answer(false) })
            alert.addAction(UIAlertAction(title: "Allow device input", style: .default) { _ in answer(true) })
            presenter.present(alert, animated: true)
        }
        host.hardware.origamiBluetooth.requestWriteAuthorization = { [weak self] target, answer in
            guard let self, self.isShowing, let presenter = self.window?.rootViewController,
                  presenter.presentedViewController == nil else { answer(false); return }
            let alert = UIAlertController(title: "Allow sending to this Bluetooth device?", message: target.message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Don’t allow", style: .cancel) { _ in answer(false) })
            alert.addAction(UIAlertAction(title: "Allow sending", style: .default) { [weak self] _ in
                answer(self?.isShowing == true)
            })
            presenter.present(alert, animated: true)
        }
        let runtime = host.runtime
        // Photos the Camera patch took are kept by the host's pictures, not the camera: a
        // live prototype closed and opened again is a new view on the same host.
        let pictures = host.pictures
        let camera = PlayerCamera(
            report: { [weak runtime] key, value in runtime?.setDevice(key, value) },
            captured: { [weak runtime] in runtime?.deviceEvent("camera.captured") },
            keep: { pictures.keepPhoto($0) }
        )
        camera.onChange = { [weak self] in self?.wake() }
        self.camera = camera
        host.renderer.cameraLayerProvider = { [weak self] in self?.camera?.previewLayer }
        host.pictures.captured = { [weak self] name in self?.camera?.streamImage(named: name) }
        let device = PlayerDevice(runtime: host.runtime, camera: AVCaptureDevice.default(for: .video) == nil ? nil : camera) { [weak self] in
            self?.traitCollection ?? UITraitCollection.current
        }
        device.onChange = { [weak self] in self?.wake() }
        device.onMotion = { [weak host] in host?.onMotion?($0) }
        host.onRecenterMotion = { [weak device] in device?.recenterMotion() }
        self.device = device
        host.runtime.pickPhoto = { [weak self, weak host] request in
            guard let self, self.isShowing else {
                host?.runtime.finishPickingPhoto(request, name: nil)
                return
            }
            self.host.choosePhoto(from: self, request: request)
        }
        runtime.previewPhotoSheet = { [weak self, weak runtime] request, dark in
            guard let self, isShowing else { runtime?.finishPickingPhotos(request, names: []); return }
            self.host.choosePhoto(from: self, request: request, sheetDark: dark)
        }
        runtime.dismissPhotoSheet = { [weak host] _ in host?.photoPicker.cancel() }
        host.onEffect = { [weak self] effect in
            guard let self, self.isShowing else { return }
            self.device?.perform(effect, assets: self.host.assets(for: effect))
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PlayerView, _: UITraitCollection) in
            view.device?.appearanceChanged()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanging(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        let menu = UILongPressGestureRecognizer(target: self, action: #selector(menuPressed(_:)))
        menu.numberOfTouchesRequired = 3
        menu.minimumPressDuration = 0.6
        addGestureRecognizer(menu)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        link?.invalidate()
        host.hardware.isActive = false
        device?.stop()
    }

    @objc private func menuPressed(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onMenu?()
        }
    }

    #if targetEnvironment(simulator)
    /// The simulator cannot hold three fingers down (a click is one, Option-click two), so
    /// there a shake brings up the menu: Device > Shake, Control-Command-Z.
    public override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        guard motion == .motionShake, isShowing else { return super.motionEnded(motion, with: event) }
        onMenu?()
    }
    #endif

    // MARK: Layout

    // The guide gives the current overlap, not the keyboard’s full size during a transition.
    private var keyboardFrameHeight: CGFloat = 0

    @objc private func keyboardFrameChanging(_ notification: Notification) {
        guard isShowing, let screen = window?.screen,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        if let source = notification.object as? UIScreen, source !== screen { return }
        keyboardFrameHeight = convert(frame, from: screen.coordinateSpace).height
        setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        host.layout(in: bounds, fills: true, backingScale: window?.screen.scale ?? traitCollection.displayScale)
        let keyboard = keyboardLayoutGuide.layoutFrame
        let height = max(0, bounds.intersection(keyboard).height - safeAreaInsets.bottom)
        host.runtime.setDevice("keyboard.height", .number(height / max(host.scale, 0.001)))
        let fullHeight = keyboardFrameHeight - safeAreaInsets.bottom
        if height == 0 || fullHeight > 0 {
            host.runtime.setDevice("keyboard.progress", .number(height == 0 ? 0 : min(1, height / fullHeight)))
        }
        if host.runtime.needsAnotherFrame { wake() }
    }

    public override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        if isShowing, host.runtime.usesOrigamiDeviceInfo { reportSafeArea() }
    }

    private func reportSafeArea() {
        guard let insets = window?.safeAreaInsets else { return }
        device?.reportSafeArea(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right)
    }

    private func syncDevice() {
        device?.sync(host.runtime.capabilities)
        device?.syncOrigamiMotion(host.runtime.origamiMotionSources)
        device?.syncOrientation(host.runtime.usesOrigamiDeviceInfo) { reportSafeArea() }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setNeedsLayout() }
        onScreenChanged()
    }

    /// Only a prototype on screen, in an app that is in front, makes sound, runs frames and
    /// uses the phone: its video, on-device speech, the clock, the camera.
    private func onScreenChanged() {
        host.isOnScreen = isShowing
        host.playsSound = isShowing
        host.hardware.isActive = isShowing
        host.allowsBluetoothWrites = isShowing
        if isShowing {
            syncDevice()
            wake()
            // The player takes keys from now on, for Keyboard patches as well as text fields.
            if !isFirstResponder { becomeFirstResponder() }
        } else {
            device?.stop()
            link?.isPaused = true
            if window == nil {
                host.photoPicker.cancel()
                link?.invalidate()
                link = nil
            }
            // A finger down when the app left is lifted for the prototype, and the keyboard goes.
            for id in fingers.values.sorted() { host.send(.touchCancelled(id: id)) }
            fingers = [:]
            forces = [:]
            // So is a key held down: its release goes elsewhere, and the prototype would
            // otherwise hold it for ever.
            for name in Set(pressedKeys.values).sorted() { host.send(.keyUp(name)) }
            pressedKeys = [:]
            if isFirstResponder { resignFirstResponder() }
        }
    }

    // MARK: Frame clock

    /// Holds the view weakly for its display link, which keeps its target: the view would
    /// otherwise live as long as the link.
    private final class Ticker: NSObject {
        weak var view: PlayerView?
        init(_ view: PlayerView) { self.view = view }

        @objc func step(_ link: CADisplayLink) {
            guard let view else { return link.invalidate() }
            view.step(link)
        }
    }

    /// Runs frames until the prototype wants no more; then the display link rests.
    private func wake() {
        guard isShowing else { return }
        if link == nil {
            let link = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            link.isPaused = true
            self.link = link
        }
        if link?.isPaused == true {
            lastTimestamp = nil
            link?.isPaused = false
        }
    }

    private func step(_ link: CADisplayLink) {
        host.displayCallback()
        let dt: Double
        if let last = lastTimestamp {
            dt = min(max(link.targetTimestamp - last, 0), 1.0 / 20)
        } else {
            dt = min(max(link.duration, 1.0 / 240), 1.0 / 30)
        }
        lastTimestamp = link.targetTimestamp
        _ = host.step(dt: dt, waits: false)
        // A recompile may have added or taken away a patch that needs the phone; one that
        // starts reports its values to the runtime, which then wants another frame. So the
        // runtime is asked after that, not what the step returned before it.
        syncDevice()
        followFocus()
        if !host.needsAnotherFrame { link.isPaused = true }
    }

    // MARK: Touches

    private func point(of touch: UITouch) -> Point2 {
        host.screenPoint(touch.location(in: self))
    }

    /// The pressure last sent for each finger down, so an unchanged one is not sent again.
    private var forces: [ObjectIdentifier: Double] = [:]

    /// Origami forwards UIKit's reading even on screens where it is always zero.
    private func sendForce(of touch: UITouch, id: Int) {
        let key = ObjectIdentifier(touch)
        let force = Double(touch.force)
        guard forces[key] != force else { return }
        forces[key] = force
        host.send(.touchForce(id: id, force))
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // The lowest number no finger has, so one finger is always finger 0.
            var id = 0
            while fingers.values.contains(id) { id += 1 }
            fingers[ObjectIdentifier(touch)] = id
            forces[ObjectIdentifier(touch)] = nil
            host.send(.touchBegan(id: id, point(of: touch)))
            sendForce(of: touch, id: id)
        }
    }

    /// UIKit also calls this when only the pressure changed: the point is sent again, the
    /// same, which moves nothing.
    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let id = fingers[ObjectIdentifier(touch)] else { continue }
            host.send(.touchChanged(id: id, point(of: touch)))
            sendForce(of: touch, id: id)
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let id = fingers.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            forces[ObjectIdentifier(touch)] = nil
            host.send(.touchEnded(id: id, point(of: touch)))
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let id = fingers.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            forces[ObjectIdentifier(touch)] = nil
            host.send(.touchCancelled(id: id))
        }
    }

    // MARK: The keyboard

    /// Whether the keyboard on screen is the typing one, as last told to UIKit.
    private var showsKeyboard = false
    /// What stands in for the keyboard while no text field has focus: nothing at all.
    private let noKeyboard = UIView(frame: .zero)

    /// The player stays first responder while it is showing, so a hardware keyboard's keys
    /// reach Keyboard patches (UIKit sends presses only up from the first responder). The
    /// on-screen keyboard is another matter: it comes up while a text field in the
    /// prototype has focus (a tap on it, as on the Mac) and goes when it loses it, by
    /// switching `inputView` between the system keyboard and an empty one. The caret is
    /// always at the end, as on the Mac, so there is no autocorrection to replace what was
    /// typed. Focus is taken back only when a field gains focus, never every frame, so a
    /// sheet's own text field above the player keeps it.
    private func followFocus() {
        let editing = host.runtime.isEditingText
        let spelling: UITextSpellCheckingType = host.runtime.keyboardSpellcheck ? .yes : .no
        guard editing != showsKeyboard || spelling != spellCheckingType else { return }
        let gainingFocus = editing && !showsKeyboard
        showsKeyboard = editing
        spellCheckingType = spelling
        if gainingFocus, !isFirstResponder, isShowing { becomeFirstResponder() }
        if isFirstResponder { reloadInputViews() }
    }

    public override var canBecomeFirstResponder: Bool { isShowing }

    /// Takes the keys back after something above the player had them (a sheet's text
    /// field), so a hardware keyboard reaches Keyboard patches again.
    func claimKeys() {
        if isShowing, !isFirstResponder { becomeFirstResponder() }
    }

    public override var inputView: UIView? { showsKeyboard ? nil : noKeyboard }

    public var hasText: Bool { true }

    public func insertText(_ text: String) {
        guard host.runtime.isEditingText else { return }
        if text.contains(where: \.isNewline) {
            let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            if !line.isEmpty { host.send(.text(line)) }
            host.send(.submit)
        } else {
            host.send(.text(text))
        }
    }

    public func deleteBackward() {
        guard host.runtime.isEditingText else { return }
        host.send(.deleteBackward)
    }

    public var autocorrectionType: UITextAutocorrectionType = .no
    public var autocapitalizationType: UITextAutocapitalizationType = .sentences
    public var spellCheckingType: UITextSpellCheckingType = .no
    public var smartQuotesType: UITextSmartQuotesType = .no
    public var smartDashesType: UITextSmartDashesType = .no
    public var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    public var inlinePredictionType: UITextInlinePredictionType = .no
    public var returnKeyType: UIReturnKeyType = .done

    // MARK: A hardware keyboard

    /// Keys pressed for Keyboard patches, which a text field with focus takes instead.
    private var pressedKeys: [UIKeyboardHIDUsage: String] = [:]

    private func keyName(_ key: UIKey) -> String? {
        switch key.keyCode {
        case .keyboardSpacebar: return " "
        case .keyboardReturnOrEnter: return "\r"
        case .keypadEnter: return "\u{03}"
        case .keyboardEscape: return "\u{1B}"
        case .keyboardUpArrow: return "\u{F700}"
        case .keyboardDownArrow: return "\u{F701}"
        case .keyboardLeftArrow: return "\u{F702}"
        case .keyboardRightArrow: return "\u{F703}"
        default:
            let characters = key.charactersIgnoringModifiers
            return characters.isEmpty ? nil : characters
        }
    }

    public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            // While a text field has focus, `insertText` has the keys.
            guard !host.runtime.isEditingText, let key = press.key, !key.modifierFlags.contains(.command),
                  let name = keyName(key) else {
                unhandled.insert(press)
                continue
            }
            if pressedKeys[key.keyCode] == nil {
                if !pressedKeys.values.contains(name) { host.send(.keyDown(name)) }
                pressedKeys[key.keyCode] = name
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses)
        super.pressesEnded(presses, with: event)
    }

    public override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses)
        super.pressesCancelled(presses, with: event)
    }

    private func release(_ presses: Set<UIPress>) {
        for press in presses {
            guard let key = press.key, let name = pressedKeys.removeValue(forKey: key.keyCode) else { continue }
            if !pressedKeys.values.contains(name) { host.send(.keyUp(name)) }
        }
    }
}

/// A prototype, playing, as a SwiftUI view.
struct PlayerSurface: UIViewRepresentable {
    let host: PrototypeHost
    let isActive: Bool
    /// When it changes, the player takes the keys back (`PlayerView.claimKeys`).
    var keyClaim = 0
    let onMenu: () -> Void

    final class Coordinator {
        var keyClaim = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView(host: host)
        view.onMenu = onMenu
        view.isActive = isActive
        context.coordinator.keyClaim = keyClaim
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.onMenu = onMenu
        view.isActive = isActive
        if context.coordinator.keyClaim != keyClaim {
            context.coordinator.keyClaim = keyClaim
            view.claimKeys()
        }
    }
}
#endif
