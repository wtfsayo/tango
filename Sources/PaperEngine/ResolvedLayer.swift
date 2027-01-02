import CoreGraphics
import Foundation
import PaperModel

/// A layer with every property resolved to its final value for one frame: the layer's own
/// values, with graph-driven values on top.
public struct ResolvedLayer: Sendable, Hashable, Identifiable {
    /// A mirror an imported Clone Layer shows (`linkingClones`) gives each of its views an
    /// ID of its own, so the renderer draws it apart from the view it mirrors.
    public internal(set) var id: LayerID
    /// Which repetition this is when a loop repeats the layer (or a group it is in); 0 otherwise.
    public let instance: Int
    public let kind: LayerKind
    public let name: String
    /// Whether this is one of the prototype's screens: the root's layout makes it fill the device.
    public let isPage: Bool
    public let isMaskGroup: Bool
    /// Whether the layer's 3D transform follows Origami's renderer (see `Layer.origamiTransform`).
    public let origamiTransform: Bool
    package let origamiImageScales: [String: Double]?
    /// Whether rounded corners follow continuous curves: Origami's Smooth Corners setting
    /// when a document sets it, and Tango's own continuous corners otherwise.
    public var continuousCorners: Bool { value(.smoothing).boolValue }
    /// Origami stores both stroke enums as unsigned bytes after converting the input to an integer.
    package static func strokeCode(_ value: Value) -> UInt8 {
        UInt8(truncatingIfNeeded: OrigamiAnimation.integer(value.numberValue))
    }
    /// Whether the layer is an Origami Rectangle, whose fill is drawn as a corner path.
    public let origamiRectangle: Bool
    package let origamiBackdrop: Bool
    package let isScreenContent: Bool
    package let origamiFallbackFace: String?
    package let origamiBorderPosition: Layer.BorderPosition?
    /// Whether this is an imported Origami Clone Layer (`Layer.origamiClone`).
    public let isClone: Bool
    /// What this is in Origami's merged glass, when it was imported as a Reflective Container
    /// or Reflective Element (`Layer.origamiReflective`).
    public let reflectiveRole: Layer.ReflectiveRole?
    /// What an imported Clone Layer shows this frame, once `linkingClones` has been over the
    /// tree: the laid-out view its Layer names, at the clone's top-left corner. Empty for None,
    /// itself, a chain of clones that comes back to it, and a view that is not there.
    /// Only drawn: layout, hit testing and readers never see it.
    public internal(set) var cloneMirror: [ResolvedLayer] = []
    /// Set on every view of a mirror a Clone Layer shows, which shows the picture of a view
    /// that is elsewhere: it takes no camera, no sound and no touches of its own.
    public internal(set) var isMirrored = false
    public var overrides: [LayerProperty: Value]
    /// Layout writes points over the size input. Keep its fractions for a second
    /// placement (including a wrap's stretch pass) or a resize of this tree.
    var percentInput: Size2?
    private let stored: [LayerProperty: Value]
    package var isPerspectiveGroup: Bool { origamiTransform && kind == .view && stored[.perspective] != nil }
    private let origamiTextInput: Bool
    public var children: [ResolvedLayer]
    /// Set on the text field the person is typing in.
    public var isEditing = false
    /// Set on an imported iOS Text Field while a finger that came down on its clear button
    /// is held: the component's Interaction Down, which tints the glyph.
    public var isClearPressed = false
    /// Set by the runtime on an imported iOS Text Field being typed in: its Animated
    /// Cursor's opacity this frame. Without one the cursor is opaque.
    public var caretOpacity: Double?
    /// Set by the runtime on an imported iOS Text Field: the width of its Text Container as
    /// the component's Layer Info reports it this frame, from the last layout, and 0 when
    /// the field was not in it (`measureFields`). The field measures its text against it.
    /// Without one the field measures against the Text Container it has.
    public var fieldInfoWidth: Double?
    /// For a stack, after layout: how long its content is along its axis, padding included.
    public internal(set) var contentLength = 0.0
    /// After layout: the point in the parent that `position` counts from, the view's anchor
    /// on the parent's bounds (`anchor` times the parent's size). Zero for a view a stack,
    /// a grid or the screens place, and before layout.
    public internal(set) var anchorOffset = Point2.zero
    /// Set on a shader view: its source and what its inputs are this frame.
    public var shader: ResolvedShader?
    /// Set on a view an extension draws: which view, and what its inputs are this frame.
    public var custom: ResolvedCustom?
    /// Set on a scene view: the scene as it is this frame, with what cables bring.
    public var scene: SceneUse?
    /// What such a view drew this frame, once a `ViewPainter` has been over the tree.
    public var drawing: Drawing?
    /// Set on a video by the runtime: where it is this frame and whether it is moving.
    /// Without one (the Canvas) a video shows the frame its `time` names.
    public var playhead: Playhead?
    /// An asynchronous file's seek target and the frame its player displays can differ.
    package internal(set) var usesPlayerClock = false
    /// An imported Push screen keeps its backdrop when its spring settles.
    public var importedPush: ImportedPush?
    /// Set on an imported text whose Screen content lays it out with Cap & Baseline on
    /// (`markCapBaselineChildren`): layout measures it from cap height to baseline.
    package internal(set) var measuresCapBaseline = false

    // Camera streams and held frames are pictures, not seekable movie files.
    package static func isCameraFrame(_ source: String) -> Bool {
        source.hasPrefix("capture:stream:") || source.hasPrefix("ai:camera-sample:")
    }

    /// Calls `body` on every video in the tree, so the runtime can give each its playhead.
    mutating func eachVideo(_ body: (inout ResolvedLayer) -> Void) {
        if kind.hasPlayhead { body(&self) }
        for index in children.indices { children[index].eachVideo(body) }
    }

    /// Gives views drawn by extensions the values cables bring to their inputs
    /// (`driven`: by layer, then input id, one value per repetition).
    public mutating func setCustomInputs(_ driven: [LayerID: [String: [Value]]]) {
        if var own = custom {
            for (name, loop) in driven[id] ?? [:] where !loop.isEmpty {
                own.values[name] = loop[instance % loop.count]
            }
            custom = own
        }
        for index in children.indices { children[index].setCustomInputs(driven) }
    }

    /// Gives scene views the values cables bring to their inputs (`driven`: by layer, then
    /// port id, one value per repetition).
    public mutating func setSceneInputs(_ driven: [LayerID: [String: [Value]]]) {
        if var own = scene {
            for (port, loop) in driven[id] ?? [:] where !loop.isEmpty {
                if let key = SceneUse.key(port: port) { own.set(loop[instance % loop.count], for: key) }
            }
            scene = own
        }
        for index in children.indices { children[index].setSceneInputs(driven) }
    }

    /// Gives shader views the values cables bring to their inputs (`driven`: by layer, then
    /// input name, one value per repetition), and the time to those that read it.
    /// `code` is the source a cable brings, which replaces the view's own while it is not
    /// empty. Returns whether any shader in the tree reads the time.
    @discardableResult
    public mutating func setShaderInputs(_ driven: [LayerID: [String: [Value]]], code: [LayerID: [Value]] = [:], time: Double) -> Bool {
        var moving = false
        if var own = shader {
            if let loop = code[id], !loop.isEmpty, case let text = loop[instance % loop.count].textValue, !text.isEmpty {
                own.source = text
            }
            for (name, loop) in driven[id] ?? [:] where !loop.isEmpty {
                own.values[name] = loop[instance % loop.count]
            }
            if ShaderSource.interface(of: own.source).animates {
                own.time = time
                moving = true
            }
            shader = own
        }
        for index in children.indices where children[index].setShaderInputs(driven, code: code, time: time) { moving = true }
        return moving
    }

    /// Draws one screen over the others (and under whatever floats over every screen):
    /// the one arriving, or the one leaving when going back.
    mutating func bringPageToFront(_ page: LayerID) {
        guard let last = children.lastIndex(where: \.isPage) else { return }
        let moved = children.enumerated().filter { $0.element.id == page && $0.offset < last }
        guard !moved.isEmpty else { return }
        children.insert(contentsOf: moved.map(\.element), at: last + 1)
        for index in moved.map(\.offset).reversed() { children.remove(at: index) }
    }

    /// Draws these children over all the others, in the order they have.
    mutating func liftToTop(_ ids: [LayerID]) {
        let lifted = children.filter { ids.contains($0.id) }
        guard !lifted.isEmpty else { return }
        children.removeAll { ids.contains($0.id) }
        children.append(contentsOf: lifted)
    }

    /// Origami lays out loop copies in index order but paints the first copy on top.
    public var paintOrder: [ResolvedLayer] {
        var ordered = children
        var start = 0
        while start + 1 < children.count {
            var end = start + 1
            while end < children.count, children[end].id == children[start].id { end += 1 }
            if end - start > 1, children[start].origamiTransform {
                ordered[start..<end].reverse()
            }
            start = end
        }
        // An imported Screen's, 3D group's, Reflective Container's or Element's Stack (each has the
        // Sublayer Stacking port) set to Last On Top reverses the z-order it sends to
        // the render state, loop copies included, and not the order layout reads
        // (EvalLayerEnumerator.cpp, setReverseSublayerZIndex).
        if isScreenContent || isPerspectiveGroup || reflectiveRole != nil,
           OrigamiAnimation.integer(value(.sublayerStacking).numberValue) != 0 {
            ordered.reverse()
        }
        return ordered
    }

    /// Cursor Color (tag 15071) in ios.TextField.diamond, before source profile conversion.
    package static let origamiDefaultCursor = ColorValue(red: 10 / 255, green: 132 / 255, blue: 1)

    /// Older imports can have the component's Clear Button but no Cursor Color. Rendering,
    /// caret timing and hit testing must still agree that this is the component, not a raw input.
    package var origamiFieldCursor: ColorValue? {
        guard kind == .textField, origamiTransform else { return nil }
        if hasValue(.cursorColor) { return value(.cursorColor).colorValue }
        return stored[.clearButton] == nil ? nil : Self.origamiDefaultCursor
    }

    /// How a text field was marked as being typed in.
    public enum EditingMark: Sendable {
        case field
        /// An imported iOS Text Field, whose Animated Cursor took the opacity given.
        case animatedCaret
    }

    /// Marks the text field being typed in, giving an imported iOS Text Field's Animated
    /// Cursor `caretOpacity`. Returns nil when the field is not found.
    @discardableResult
    public mutating func markEditing(_ hit: Hit, caretOpacity: Double) -> EditingMark? {
        if id == hit.layer, instance == hit.instance {
            isEditing = true
            guard origamiFieldCursor != nil else { return .field }
            self.caretOpacity = caretOpacity
            return .animatedCaret
        }
        for index in children.indices {
            if let mark = children[index].markEditing(hit, caretOpacity: caretOpacity) { return mark }
        }
        return nil
    }

    /// Marks the imported text field whose clear button is held. Returns whether the field
    /// was found showing its clear button: a button that has gone lets go of its press.
    @discardableResult
    public mutating func markClearPressed(_ hit: Hit) -> Bool {
        if id == hit.layer, instance == hit.instance {
            isClearPressed = showsClearButton
            return isClearPressed
        }
        for index in children.indices where children[index].markClearPressed(hit) { return true }
        return false
    }

    /// The Clear Button choice a value names, as a number (`LayerProperty.clearButtonModes`):
    /// a choice's name, or its number as the component's Integer input and Option Picker take it.
    public static func clearButtonMode(_ value: Value) -> Int {
        let modes = LayerProperty.clearButtonModes
        let number: Double
        if case let .text(text) = value {
            if let named = modes.firstIndex(of: text) { return named }
            number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        } else {
            number = value.numberValue
        }
        return min(max(OrigamiAnimation.integer(number), 0), modes.count - 1)
    }

    /// The width of an imported iOS Text Field's Clear column, which holds its clear button
    /// at the trailing end of the field and takes that much from the text while it shows.
    public static let clearColumnWidth = 32.0

    /// Whether this imported iOS Text Field shows its clear button this frame: never, while
    /// it is being edited with text in it, unless that is so, or always.
    public var showsClearButton: Bool {
        guard hasValue(.clearButton), origamiFieldCursor != nil else { return false }
        let editingWithText = isEditing && !value(.text).textValue.isEmpty
        switch Self.clearButtonMode(value(.clearButton)) {
        case 1: return editingWithText
        case 2: return !editingWithText
        case 3: return true
        default: return false
        }
    }

    /// The width of this imported iOS Text Field's Text Container: the field's, less the
    /// Clear column while the clear button shows.
    public var fieldContainerWidth: Double {
        let width = size.width.isFinite ? size.width : 0
        return max(width - (showsClearButton ? Self.clearColumnWidth : 0), 0)
    }

    /// Gives every imported iOS Text Field the Text Container width its Layer Info reports
    /// this frame (`fieldInfoWidth`): the one in `last`, the last layout's, or 0 for a field
    /// that was not in it, as on the first frame. Returns this layout's widths, which the
    /// next frame reports, and whether any field reports a width other than the one it has.
    mutating func measureFields(from last: [Hit: Double]) -> (widths: [Hit: Double], changed: Bool) {
        var widths: [Hit: Double] = [:]
        var changed = false
        func walk(_ node: inout ResolvedLayer) {
            if node.origamiFieldCursor != nil {
                let hit = Hit(layer: node.id, instance: node.instance)
                let width = node.fieldContainerWidth
                let reported = last[hit] ?? 0
                node.fieldInfoWidth = reported
                widths[hit] = width
                if reported != width { changed = true }
            }
            for index in node.children.indices { walk(&node.children[index]) }
        }
        walk(&self)
        return (widths, changed)
    }

    // The stock component trims five joined strings of 100 bullets. Its Option Picker
    // feeds both Display Text and the published Text output, not the editing buffer.
    static func maskedText(_ typed: String) -> String {
        String(repeating: "•", count: typed.prefix(500).count)
    }

    public var fieldDisplayText: String {
        let typed = value(.text).textValue
        guard origamiFieldCursor != nil, value(.secureText).boolValue else { return typed }
        return Self.maskedText(typed)
    }

    /// Whether `point` (in this layer's parent coordinates) is on the Clear column of the
    /// text field `hit` names.
    func isOnClearButton(_ point: Point2, of hit: Hit) -> Bool {
        guard let field = locate(hit), field.layer.showsClearButton else { return false }
        let local = CGPoint(x: point.x, y: point.y).applying(field.local)
        let size = field.layer.size
        return local.x >= size.width - Self.clearColumnWidth && local.x <= size.width && local.y >= 0 && local.y <= size.height
    }

    /// The layer a hit names, and the transform from this layer's parent's coordinates into its own.
    private func locate(_ hit: Hit) -> (layer: ResolvedLayer, local: CGAffineTransform)? {
        let local = transformToParent.inverted()
        if id == hit.layer, instance == hit.instance { return (self, local) }
        for child in children {
            if let found = child.locate(hit) { return (found.layer, local.concatenating(found.local)) }
        }
        return nil
    }

    /// Native fields keep a cable's value. Imported fields sample that cable until editing
    /// or Set Text takes ownership of the displayed text.
    public mutating func setTyped(_ typed: [Hit: String]) {
        if kind == .textField, origamiTextInput || overrides[.text] == nil, let text = typed[Hit(layer: id, instance: instance)] {
            overrides[.text] = .text(text)
        }
        for index in children.indices { children[index].setTyped(typed) }
    }

    /// Gives each copy of a repeated scroll view where its own scrolling has taken its
    /// content (`offsets`: by layer, one per instance). Put on the tree rather than fed in
    /// as a loop, so it never decides how many copies there are.
    mutating func setContentOffsets(_ offsets: [LayerID: [Value]]) {
        if let loop = offsets[id], loop.indices.contains(instance) { overrides[.contentOffset] = loop[instance] }
        for index in children.indices { children[index].setContentOffsets(offsets) }
    }

    // EvalLayerEnumerator gives the first enabled root the component's identity.
    // Keep the other branches in the document, not in layout or hit testing.
    private static func activeRoot(_ layer: Layer, enabled: (Layer) -> Bool) -> Layer? {
        guard enabled(layer) else { return nil }
        guard layer.origamiRootChoices == true else { return layer }
        for child in layer.children {
            if let root = activeRoot(child, enabled: enabled) { return root }
        }
        return nil
    }

    public init(_ instanceLayer: Layer, overrides: [LayerID: [LayerProperty: Value]] = [:]) {
        let layer: Layer
        if instanceLayer.origamiRootChoices == true {
            layer = Self.activeRoot(instanceLayer) { child in
                (overrides[child.id]?[.visible] ?? child.value(.visible)).boolValue
            } ?? instanceLayer
        } else {
            layer = instanceLayer
        }
        id = instanceLayer.id
        instance = 0
        kind = layer.kind
        name = instanceLayer.name
        isPage = layer.isPage
        isMaskGroup = layer.maskGroup == true
        origamiTransform = layer.origamiTransform == true
        origamiImageScales = layer.origamiImageScales
        origamiRectangle = layer.origamiRectangle == true
        origamiBackdrop = layer.origamiBackdrop == true
        isScreenContent = layer.screenContent == true
        origamiFallbackFace = layer.origamiFallbackFace
        origamiBorderPosition = layer.origamiBorderPosition
        isClone = layer.isClone
        reflectiveRole = layer.kind == .view ? layer.origamiReflective : nil
        stored = layer.properties
        origamiTextInput = layer.origamiTextInput == true
        shader = layer.shader.map { ResolvedShader(source: $0.source, values: $0.inputs) }
        custom = layer.custom.map { ResolvedCustom(kind: $0.kind, values: $0.inputs) }
        scene = layer.scene
        self.overrides = overrides[layer.id] ?? [:]
        if layer.origamiRootChoices == true {
            self.overrides[.visible] = .bool(false)
            children = []
        } else {
            children = layer.children.map { ResolvedLayer($0, overrides: overrides) }.filter(\.isThere)
            keepReflectiveElements()
            if isScreenContent || isPerspectiveGroup || reflectiveRole != nil { markCapBaselineChildren() }
        }
    }

    /// A Reflective Container renders one merged glass from its Reflective Element children
    /// and never builds any other child (RenderStateBuilder.cpp,
    /// shouldSkipReflectiveContainerChild): such a child, and every copy of it, is left out
    /// of drawing, layout and touches, and stays in the document.
    private mutating func keepReflectiveElements() {
        guard reflectiveRole == .container else { return }
        children.removeAll { child in
            !(child.reflectiveRole == .element || (child.isMaskGroup && child.children.first?.reflectiveRole == .element))
        }
    }

    /// Origami's Cap & Baseline on a Screen's Sublayer Container, a 3D group or a Reflective
    /// Container or Element (each has the port) reaches the text layers it
    /// holds while its Layout is on (`parentUsesCapHeightBaseline_` in
    /// render_layer_configurator.cpp); each measures that way only at Auto height.
    private mutating func markCapBaselineChildren() {
        let on = value(.capBaseline).boolValue && arrangesChildren
        for index in children.indices where children[index].kind == .text && children[index].origamiTransform {
            children[index].measuresCapBaseline = on
        }
    }

    /// Resolves a tree whose properties may be driven by loops. A layer with a looped
    /// property appears once per loop value; everything inside a repeated group is repeated
    /// with it and reads its own loops at the group's index.
    /// `repeats` repeats a layer a number of times without driving any property: a
    /// component whose input receives a loop.
    public init(_ layer: Layer, loops: [LayerID: [LayerProperty: [Value]]], repeats: [LayerID: Int] = [:]) {
        self.init(layer, loops: loops, repeats: repeats, scopedRows: [:])
    }

    /// A child with its own loop inside a repeated parent reads a slice of the flat
    /// output per parent. Its descendants inherit the flat row, not the parent's index.
    init(_ layer: Layer, loops: [LayerID: [LayerProperty: [Value]]], repeats: [LayerID: Int],
         scopedRows: [LayerID: [Range<Int>]]) {
        self.init(layer, loops: loops, repeats: repeats, scopedRows: scopedRows, index: 0, inherited: false, isRoot: true)
    }

    private init(
        _ instanceLayer: Layer, loops: [LayerID: [LayerProperty: [Value]]], repeats: [LayerID: Int],
        scopedRows: [LayerID: [Range<Int>]], index: Int, inherited: Bool, isRoot: Bool
    ) {
        let layer: Layer
        if instanceLayer.origamiRootChoices == true {
            layer = Self.activeRoot(instanceLayer) { child in
                if repeats[child.id] == 0 || loops[child.id]?.values.contains(where: \.isEmpty) == true { return false }
                if let loop = loops[child.id]?[.visible] { return loop[index % loop.count].boolValue }
                return child.value(.visible).boolValue
            } ?? instanceLayer
        } else {
            layer = instanceLayer
        }
        id = instanceLayer.id
        instance = index
        kind = layer.kind
        name = instanceLayer.name
        isPage = layer.isPage
        isMaskGroup = layer.maskGroup == true
        origamiTransform = layer.origamiTransform == true
        origamiImageScales = layer.origamiImageScales
        origamiRectangle = layer.origamiRectangle == true
        origamiBackdrop = layer.origamiBackdrop == true
        isScreenContent = layer.screenContent == true
        origamiFallbackFace = layer.origamiFallbackFace
        origamiBorderPosition = layer.origamiBorderPosition
        isClone = layer.isClone
        reflectiveRole = layer.kind == .view ? layer.origamiReflective : nil
        stored = layer.properties
        origamiTextInput = layer.origamiTextInput == true
        shader = layer.shader.map { ResolvedShader(source: $0.source, values: $0.inputs) }
        custom = layer.custom.map { ResolvedCustom(kind: $0.kind, values: $0.inputs) }
        scene = layer.scene
        var values: [LayerProperty: Value] = [:]
        var repeated = inherited || (repeats[instanceLayer.id] ?? 1) > 1
        for (property, loop) in loops[layer.id] ?? [:] where !loop.isEmpty {
            values[property] = loop[index % loop.count]
            if loop.count > 1 { repeated = true }
        }
        overrides = values
        if layer.origamiRootChoices == true {
            overrides[.visible] = .bool(false)
            children = []
            return
        }
        let inside = repeated && !isRoot
        children = layer.children.flatMap { child in
            ResolvedLayer.instances(of: child, loops: loops, repeats: repeats, scopedRows: scopedRows, index: index, inherited: inside)
        }
        keepReflectiveElements()
        if isScreenContent || isPerspectiveGroup || reflectiveRole != nil { markCapBaselineChildren() }
    }

    private static func instances(
        of layer: Layer, loops: [LayerID: [LayerProperty: [Value]]], repeats: [LayerID: Int],
        scopedRows: [LayerID: [Range<Int>]], index: Int, inherited: Bool
    ) -> [ResolvedLayer] {
        if inherited {
            func copy(_ row: Int) -> ResolvedLayer {
                ResolvedLayer(layer, loops: loops, repeats: repeats, scopedRows: scopedRows, index: row, inherited: true, isRoot: false)
            }
            if !scopedRows.isEmpty, let scopes = scopedRows[layer.id] {
                guard scopes.indices.contains(index) else { return [] }
                return scopes[index].map(copy).filter(\.isThere)
            }
            return [copy(index)].filter(\.isThere)
        }
        // The longest loop decides how often the layer repeats; an empty loop removes it.
        // A Clone Layer repeats once per copy of the view it mirrors, which the runtime
        // puts in `repeats`, and reads every loop of its own one item per copy, wrapping
        // (CloneLayerPatch::loopedByLayerPortTag).
        let count: Int
        if layer.isClone {
            count = max(repeats[layer.id] ?? 1, 0)
        } else {
            let driven = loops[layer.id] ?? [:]
            var counts = driven.values.map(\.count)
            if let extra = repeats[layer.id] { counts.append(extra) }
            count = counts.contains(0) ? 0 : (counts.max() ?? 1)
        }
        return (0..<count).map {
            ResolvedLayer(layer, loops: loops, repeats: repeats, scopedRows: scopedRows, index: $0, inherited: false, isRoot: false)
        }.filter(\.isThere)
    }

    /// How many rows each layer's patches have: one per copy, counted to the last copy in
    /// the tree, so a copy left out (`visible` off) keeps its row and the copies after it
    /// keep theirs. Counted by appearances, it gave a tap on the copy after a hidden one
    /// no row to land in.
    public func instanceCounts() -> [LayerID: Int] {
        var counts: [LayerID: Int] = [:]
        func walk(_ layer: ResolvedLayer) {
            counts[layer.id] = max(counts[layer.id] ?? 0, min(layer.instance, 9_999) + 1)
            layer.children.forEach(walk)
        }
        walk(self)
        return counts
    }

    public func hasValue(_ property: LayerProperty) -> Bool {
        overrides[property] != nil || stored[property] != nil
    }

    public func value(_ property: LayerProperty) -> Value {
        if let own = overrides[property] ?? stored[property] {
            // ReflectiveConfiguratorHelper reads asMap(). Keep the original JSON on
            // the input, but only objects configure the layer (arrays inside are fine).
            if property == .reflectiveProps, origamiTransform { return .object(OrigamiJSON.object(own)) }
            // Smoothness and Gaussian Radius have TypeInfo::MinimumValue(0), which
            // castValueToType applies to every value, cabled ones included.
            if property == .reflectiveSmoothness || property == .reflectiveGaussianRadius {
                return .number(max(0, own.numberValue))
            }
            // Operation is an INTEGER port.
            if property == .reflectiveOperation { return .number(Double(OrigamiAnimation.integer(own.numberValue))) }
            return own
        }
        if property == .lineCap, hasValue(.shapePath) { return .number(1) }
        if let followed = property.follows { return value(followed) }
        return property.defaultValue(for: kind)
    }

    public var position: Point2 { kind == .screen ? .zero : value(.position).pointValue }
    public var size: Size2 { value(.size).sizeValue }
    public var anchor: Point2 { value(.anchor).pointValue }
    public var opacity: Double { value(.opacity).numberValue }
    public var scale: Double { kind == .screen ? 1 : value(.scale).numberValue }
    /// Unset axes follow X through `LayerProperty.follows`; Origami's auto marker on
    /// a cable does the same (`resolveVectorDependency`).
    private func axisScale(_ property: LayerProperty) -> Double {
        guard kind != .screen else { return 1 }
        let axis = value(property).numberValue
        return origamiTransform && OrigamiLayerScale.isAuto(axis) ? scale : axis
    }
    public var scaleY: Double { axisScale(.scaleY) }
    public var scaleZ: Double { origamiTransform ? axisScale(.scaleZ) : scale }
    /// The local axes shared by drawing, picking, touch conversion and Layer Info.
    public var scaleAxes: SIMD3<Double> { SIMD3(scale, scaleY, scaleZ) }
    public var rotation: Double { kind == .screen ? 0 : value(.rotation).numberValue }
    public var rotationX: Double { kind == .screen ? 0 : value(.rotationX).numberValue }
    public var rotationY: Double { kind == .screen ? 0 : value(.rotationY).numberValue }
    public var positionZ: Double { kind == .screen ? 0 : value(.positionZ).numberValue }
    public var pivot: Point2 { value(.pivot).pointValue }
    public var pivotZ: Double { value(.pivotZ).numberValue }
    public var isEnabled: Bool { value(.enabled).boolValue }
    /// A view whose `visible` is off is left out of the tree: not drawn, not laid out, not touched.
    var isThere: Bool { value(.visible).boolValue }
    public var clips: Bool { value(.clips).boolValue }

    /// The top-left corner in the parent's coordinates, before scale and rotation. The
    /// anchor names one point of the view and the same point of its parent (spec, "Coordinate conventions"); the
    /// position is how far the first is from the second (Origami's position anchor).
    public var origin: Point2 {
        let size = self.size
        let anchor = self.anchor
        let position = self.position
        return Point2(
            x: anchorOffset.x + position.x - anchor.x * size.width,
            y: anchorOffset.y + position.y - anchor.y * size.height
        )
    }

    /// The unrotated, unscaled frame in a parent of size `parent`, the anchor counted on
    /// it as layout counts it for a view the parent leaves where it is put.
    public func frame(in parent: Size2) -> CGRect {
        var placed = self
        placed.anchorOffset = Point2(x: anchor.x * parent.width, y: anchor.y * parent.height)
        return placed.frame
    }

    /// The position that puts the top-left corner of a view of `size` at `origin` in a
    /// parent of size `parent`, when the view's anchor is `anchor`. What `origin` undoes.
    public static func position(placing origin: Point2, size: Size2, anchor: Point2, in parent: Size2) -> Point2 {
        Point2(
            x: (origin.x + anchor.x * (size.width - parent.width)).clampedFinite,
            y: (origin.y + anchor.y * (size.height - parent.height)).clampedFinite
        )
    }

    /// The unrotated, unscaled frame in the parent's coordinates.
    public var frame: CGRect {
        let origin = self.origin
        let size = self.size
        return CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
    }

    /// Maps the layer's own coordinates (0,0 at its top-left) into its parent's coordinates.
    /// Orthographic projection of the 3D transform, also used for hit testing.
    public var transformToParent: CGAffineTransform {
        let x = rotationX * .pi / 180, y = rotationY * .pi / 180, z = rotation * .pi / 180
        let cx = cos(x), sx = sin(x), cy = cos(y), sy = sin(y), cz = cos(z), sz = sin(z)
        // Each of the view's own axes is scaled before it is rotated.
        let s = scaleAxes
        let a = s.x * (cy * cz + sy * sx * sz)
        let b = s.x * cx * sz
        let c = s.y * (-cy * sz + sy * sx * cz)
        let d = s.y * cx * cz
        let px = pivot.x * size.width, py = pivot.y * size.height
        let depthX = s.z * sy * cx * pivotZ
        let depthY = -s.z * sx * pivotZ
        return CGAffineTransform(a: a, b: b, c: c, d: d,
                                 tx: origin.x + px - a * px - c * py - depthX,
                                 ty: origin.y + py - b * px - d * py - depthY)
    }

    public func find(_ id: LayerID) -> ResolvedLayer? {
        if self.id == id { return self }
        for child in children {
            if let found = child.find(id) { return found }
        }
        return nil
    }

    /// Maps the coordinates of layer `id` into this layer's coordinates. nil when not found.
    public func transform(toRootFrom id: LayerID) -> CGAffineTransform? {
        if self.id == id { return .identity }
        for child in children {
            if let inner = child.transform(toRootFrom: id) {
                return inner.concatenating(child.transformToParent)
            }
        }
        return nil
    }

    // MARK: Hit testing

    public struct HitOptions: Sendable {
        /// Skip disabled and fully transparent layers (and everything inside them).
        public var interactiveOnly: Bool

        public init(interactiveOnly: Bool) {
            self.interactiveOnly = interactiveOnly
        }

        /// What a touch can reach in the running prototype.
        public static let touch = HitOptions(interactiveOnly: true)
        /// What a click on the Canvas can select.
        public static let editing = HitOptions(interactiveOnly: false)
    }

    /// The layers containing `point` (in this layer's parent coordinates), front to back.
    public func hitTest(_ point: Point2, options: HitOptions = .touch) -> [LayerID] {
        hits(at: point, options: options).map(\.layer)
    }

    /// A layer under a point, with which repetition of it was hit.
    public struct Hit: Sendable, Hashable {
        public let layer: LayerID
        public let instance: Int
    }

    /// Like `hitTest`, telling repeated layers apart.
    public func hits(at point: Point2, options: HitOptions = .touch) -> [Hit] {
        var result: [Hit] = []
        collectHits(CGPoint(x: point.x, y: point.y), options: options, into: &result)
        return result
    }

    func sceneView(_ hit: Hit) -> (layer: ResolvedLayer, local: CGAffineTransform)? {
        let local = transformToParent.inverted()
        if id == hit.layer, instance == hit.instance, scene != nil { return (self, local) }
        for child in children {
            if let result = child.sceneView(hit) { return (result.layer, local.concatenating(result.local)) }
        }
        return nil
    }

    func scenePick(_ hit: Hit, at point: Point2, models: [String: SceneSpace.Model]) -> (SceneUse, SceneSpace.Hit)? {
        guard let view = sceneView(hit), let scene = view.layer.scene?.applyingMaterials() else { return nil }
        let p = CGPoint(x: point.x, y: point.y).applying(view.local)
        return SceneSpace(scene).pick(Point2(x: p.x, y: p.y), size: view.layer.size, models: models).map { (scene, $0) }
    }

    private func collectHits(_ pointInParent: CGPoint, options: HitOptions, into result: inout [Hit],
                             camera: PerspectivePlane? = nil) {
        if options.interactiveOnly, !isEnabled || opacity <= 0 { return }
        let local: CGPoint
        var nextCamera: PerspectivePlane?
        var childPoint: CGPoint
        if let camera {
            let plane = projected(in: camera)
            guard let p = plane.local(pointInParent) else { return }
            local = p
            if isPerspectiveGroup { nextCamera = plane }
            childPoint = isPerspectiveGroup ? pointInParent : local
        } else if isPerspectiveGroup {
            local = CGPoint(x: pointInParent.x - origin.x, y: pointInParent.y - origin.y)
            nextCamera = cameraPlane
            childPoint = local
        } else {
            let transform = transformToParent
            guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { return }
            local = pointInParent.applying(transform.inverted())
            childPoint = local
        }
        let size = self.size
        let inside = local.x >= 0 && local.y >= 0 && local.x <= size.width && local.y <= size.height
        if clips, !inside { return }

        let paint = paintOrder
        if paint.contains(where: { $0.positionZ != 0 }) {
            for (_, child) in paint.enumerated().sorted(by: {
                $0.element.positionZ == $1.element.positionZ ? $0.offset > $1.offset : $0.element.positionZ > $1.element.positionZ
            }) {
                child.collectHits(childPoint, options: options, into: &result, camera: nextCamera)
            }
        } else {
            for child in paint.reversed() {
                child.collectHits(childPoint, options: options, into: &result, camera: nextCamera)
            }
        }
        if inside { result.append(Hit(layer: id, instance: instance)) }
    }
}

/// Progress and direction of an imported Origami Push, including its presented state.
public struct ImportedPush: Sendable, Hashable {
    package static let edgeWidth = 10.0
    package static let backdropAlpha = 0.1
    package static let edgeAlpha = 0.16563

    /// 0 fully dismissed, 1 fully presented.
    public var progress: Double
    /// Whether the screen is arriving; false while it is leaving or being dragged back.
    public var presenting: Bool
    /// The shadow and content enter layout separately, before either position rounds to Float.
    package var edge: Double?

    public init(progress: Double, presenting: Bool) {
        self.progress = progress
        self.presenting = presenting
    }
}

/// Where a video is in one frame. The runtime moves it; whoever draws the video follows it.
public struct Playhead: Sendable, Hashable {
    /// Seconds from the start of the video.
    public var time: Double
    /// Whether it is moving: playing, at a rate other than 0, and not stopped at an end.
    public var isPlaying: Bool

    public init(time: Double, isPlaying: Bool) {
        self.time = time
        self.isPlaying = isPlaying
    }
}

/// Which view an extension draws here, and the values of its inputs for one frame: what is
/// stored on the view, with what cables bring on top.
public struct ResolvedCustom: Sendable, Hashable {
    public var kind: String
    public var values: [String: Value]

    public init(kind: String, values: [String: Value] = [:]) {
        self.kind = kind
        self.values = values
    }
}

/// A shader view's source and the values of its inputs for one frame.
public struct ResolvedShader: Sendable, Hashable {
    public var source: String
    /// By input name: what is stored on the view, with what cables bring on top. An input
    /// that is not here has the value its source gives it.
    public var values: [String: Value]
    /// Seconds the prototype has run, for a shader that reads the time; 0 for one that does not.
    public var time = 0.0

    public init(source: String, values: [String: Value] = [:], time: Double = 0) {
        self.source = source
        self.values = values
        self.time = time
    }
}
