import Foundation

public typealias LayerID = UUID

/// What a layer is stored as. In the interface a layer is a view, and several kinds of view
/// are one stored kind with different settings: see `ViewType`.
public enum LayerKind: String, Codable, Sendable, CaseIterable {
    /// The root view: the device's screen.
    case screen
    /// A box that can hold other views. With `layout` set it is a stack or a grid.
    case view
    case ellipse
    case text
    case image
    /// A glyph from the system symbol set, such as a chevron or a tab icon.
    case symbol
    /// Shows the player's camera.
    case camera
    /// Plays a movie from the document's assets or the web.
    case video
    case lottie
    /// A box the person can type in.
    case textField
    /// A use of a component. Its content comes from the component's definition.
    case component

    public var displayName: String {
        switch self {
        case .screen: "Screen"
        case .view: "View"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .image: "Image"
        case .symbol: "Symbol"
        case .camera: "Camera"
        case .video: "Video"
        case .lottie: "Lottie"
        case .textField: "Text Field"
        case .component: "Component"
        }
    }

    public var canHaveChildren: Bool { self == .screen || self == .view }
    public var hasPlayhead: Bool { self == .video || self == .lottie }

    /// Names from before views were patches (document version 2). A rectangle was a box
    /// that could not hold anything; it is a view now.
    static let legacyNames: [String: LayerKind] = [
        "artboard": .screen, "group": .view, "rectangle": .view, "oval": .ellipse,
    ]

    public init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let kind = LayerKind(rawValue: name) ?? LayerKind.legacyNames[name] else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown layer kind \(name)"))
        }
        self = kind
    }
}

extension LayerProperty {
    /// Which case this is, as a number. A property is the key of every lookup layout and
    /// the runtime make, thousands a frame; hashing and comparing its name each time,
    /// which is what an enum with text for raw values does unless told otherwise, was a
    /// large share of a frame.
    @inline(__always) var ordinal: UInt8 { unsafeBitCast(self, to: UInt8.self) }

    public func hash(into hasher: inout Hasher) { hasher.combine(ordinal) }

    public static func == (a: LayerProperty, b: LayerProperty) -> Bool { a.ordinal == b.ordinal }
}

/// A configurable aspect of a layer. Every property can be set in the Inspector or driven
/// by a cable through a layer property patch.
///
/// Coordinate convention: logical points, origin at the parent's top-left, y down.
/// `anchor` is in unit coordinates (0,0 = top-left, the default) and names a point of the
/// layer's own bounds and the same point of its parent's; `position` is how far the first is
/// from the second (Origami's position anchor), so (1,1) with (-16,-16) sits 16 points in
/// from the parent's bottom-right corner. A child a stack or grid places counts from the
/// corner it is given. Scale and rotation pivot around the layer's center.
public enum LayerProperty: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case position
    case size
    case anchor
    case opacity
    case blendMode
    /// Scale along the view's own X axis, and along Y and Z until set independently.
    case scale
    /// On imported views each axis follows `scale` until set, or when a cable supplies
    /// Origami's auto marker -10000.
    case scaleY, scaleZ
    case rotation
    case rotationX, rotationY, positionZ, pivot, pivotZ
    case perspective, cameraOrigin, cameraRotation
    case fill
    /// A gradient painted where the fill would be, over it: a JSON object of `type`
    /// (linear or radial), `stops` (each a `position` and a `color`), `start`, `end` and
    /// `ratio`, as `LayerGradient` reads it. With two stops or more it replaces the fill;
    /// with one it is that stop's color, with none clear. Empty, the default, leaves the fill.
    case gradient
    // DRReflectiveLayer keeps its tint separately from the plain layer's fill.
    case reflectiveTint, reflectiveProps
    /// An imported Reflective Container's (`Layer.origamiReflective`) smooth-union blend
    /// radius for its merged glass, in points, and the Gaussian softening of that field
    /// (LayerPorts::ReflectiveContainerSmoothness 176 and GaussianRadius 178). Neither is
    /// below 0. The open-source renderer keeps both without drawing glass.
    case reflectiveSmoothness, reflectiveGaussianRadius
    /// How an imported Reflective Element joins its container's merged glass, by number:
    /// 0 Union, 1 Subtract (LayerPorts::ReflectiveElementOperation 179). Kept, not drawn.
    case reflectiveOperation
    /// What an imported Origami Clone Layer (`Layer.origamiClone`) mirrors: the ID of a
    /// view as text, Origami's Layer port (LayerPorts::CloneSourceLayer, tag 175). Empty,
    /// the default, is None and shows nothing.
    case cloneLayer
    case cornerRadius
    case strokeColor
    case strokeGradient
    case strokeWidth
    case strokeStart
    case strokeEnd
    case lineCap
    case lineJoin
    case smoothing
    case shapePath
    case fitShape
    case cornerMask
    /// Each corner's own radius, as top-left, top-right, bottom-left and bottom-right. When
    /// it holds four numbers they are drawn instead of the corner radius; the rounded corners
    /// still choose which of them are round. Empty, the default, leaves the corner radius.
    case cornerRadii
    case shadowColor
    case shadowOpacity
    case shadowRadius
    case shadowOffset
    /// How much what is behind a view is blurred where the view covers it, in points: what
    /// makes a translucent fill a material. 0 leaves it sharp.
    case backgroundBlur
    /// How saturated what is behind a view is made where the view covers it, after any
    /// Background Blur: 1 leaves its colors, 0 makes them gray, above 1 makes them richer.
    /// Origami's Blur Effect layer holds it to 0…4.
    case backgroundSaturation
    /// How finely what is behind a view is sampled before it is blurred and saturated,
    /// from 0 to 1: 1 is every pixel, 0.25 a quarter of them across, so it comes out
    /// coarser. Origami's Blur Effect layer hands it to the native backdrop as its scale.
    case backgroundBlurScale
    /// Filters the view's picture (its fill, drawing and the views in it) goes through, in
    /// order: Origami's Effects (layer port 39), each a JSON object `LayerEffect` reads.
    /// Empty, the default, draws the view as it is.
    case effects
    case text
    case fontSize
    case fontWeight
    /// The typeface: empty for the system's (SF Pro), one of the Apple families every
    /// device has (`FontBook.systemFamilies`), or a Google Fonts family, fetched when a
    /// document first uses it and then kept in its assets.
    case fontFamily
    /// Whether text is set in the italic of its typeface.
    case italic
    case textColor
    case textAlignment
    case textVerticalAlignment
    // An imported Origami text's own typography (Text Layer ports 180, 181, 182 and 186):
    // the whole text's, under any Text Styles. Native text does not read them.
    /// Extra space between characters, in points; -10000 is auto and sets none. A Text
    /// Styles range with no Character Spacing of its own (an empty text in its place)
    /// takes this one.
    case characterSpacing
    /// Each line's height, in points; 0 is auto, Origami's line height for the text's faces.
    /// It is every range's, whatever their Text Styles say.
    case lineHeight
    /// Extra space after each line break, in points; 0 adds none.
    case paragraphSpacing
    /// Origami's Transform, by number: 0 leaves the text as written, 1 uppercases it,
    /// 2 lowercases it and 3 capitalizes each word. It is every range's, in place of the
    /// Transform of its Text Styles; every import stores it, 0 included. Text imported
    /// before it was kept has none, and each range keeps its own.
    case textTransform
    case placeholderColor
    case cursorColor
    /// When an imported iOS Text Field shows its clear button: one of `clearButtonModes`.
    case clearButton
    /// Masks the imported iOS field's display and Text output, not the text being edited.
    case secureText
    /// The color behind an imported iOS Text Field's typed text: its second Background
    /// (tag 6), which the component binds to its Display Text's own Background.
    case textBackground
    case singleLine
    /// What a text field shows while it is empty.
    case placeholder
    case image
    case symbol
    // A video: what it plays and how. Where it is (its playhead) belongs to the runtime.
    /// An asset's file name or a web address.
    case video
    /// Fill or Fit: how a picture of another shape sits in the view.
    case contentMode
    case playing
    /// Whether a video starts over when it reaches its end.
    case loops
    case muted
    case volume
    /// How fast a video plays: 1 is as recorded, 2 twice as fast, -1 backwards.
    case playbackRate
    /// Where a video is, in seconds. Changing it makes the video jump there.
    case time
    case clips
    case enabled
    /// Whether the view is there at all. One that is not is not drawn, takes no room in a
    /// stack or grid, and cannot be touched: what `if` does to a view in code.
    case visible
    // Layout: what a container does with its children, then how a child takes part.
    /// Whether a view arranges its children: None, Stack or Grid. This is what makes a
    /// view a stack or a grid.
    case layout
    case axis
    case spacing
    /// The inset of a text field's text. Containers have a padding for each direction.
    case padding
    case paddingHorizontal
    case paddingVertical
    /// One side's padding. Until a side is given its own value it follows the horizontal
    /// or vertical padding (`follows`).
    case paddingTop
    case paddingBottom
    case paddingLeft
    case paddingRight
    case margin, textStyles, pageOffsetX, shimmer, shimmerWidth
    /// An imported Screen's content, as Origami's Sublayer Container Stack (port 41):
    /// 0 First On Top keeps the order the children have, anything else (1 Last On Top)
    /// draws and hits them in reverse. Layout keeps their order either way.
    case sublayerStacking
    /// An imported Screen's content, as Origami's Cap & Baseline (port 417): while it lays
    /// its children out, each imported text of Auto height takes the room from its first
    /// line's cap height to its last baseline, and is drawn whole around it.
    case capBaseline
    case alignment
    /// What a stack does with space its children leave along its axis.
    case distribution
    case columns
    /// Whether a stack scrolls when its content is longer than it is: a scroll view.
    case scrolls
    case pageSize
    case scrollDeceleration, scrollRubberBand, scrollPageProjection, scrollPagePadding
    case scrollSnapResponse, scrollSnapDamping, scrollBoundaryResponse, scrollBoundaryDamping
    case scrollJumpOffset, scrollJumpAnimated, scrollJump
    /// How far a scroll view's content has moved. Set by the runtime, never stored or shown.
    case contentOffset
    case widthMode
    case heightMode
    case absolute

    public var displayName: String {
        switch self {
        case .position: "Position"
        case .size: "Size"
        case .anchor: "Anchor"
        case .opacity: "Opacity"
        case .scale: "Scale"
        case .scaleY: "Scale Y"
        case .scaleZ: "Scale Z"
        case .rotation: "Rotation"
        case .rotationX: "Rotation X"
        case .rotationY: "Rotation Y"
        case .positionZ: "Position Z"
        case .pivot: "Pivot"
        case .pivotZ: "Pivot Z"
        case .perspective: "Perspective"
        case .cameraOrigin: "Camera Origin"
        case .cameraRotation: "Camera Rotation"
        case .blendMode: "Blend Mode"
        case .fill: "Fill"
        case .gradient: "Gradient"
        case .reflectiveTint: "Tint Color"
        case .reflectiveProps: "Props"
        case .reflectiveSmoothness: "Smoothness"
        case .reflectiveGaussianRadius: "Gaussian Radius"
        case .reflectiveOperation: "Operation"
        case .cloneLayer: "Layer"
        case .cornerRadius: "Corner Radius"
        case .strokeColor: "Stroke Color"
        case .strokeGradient: "Stroke Gradient"
        case .strokeWidth: "Stroke Width"
        case .strokeStart: "Stroke Start"
        case .strokeEnd: "Stroke End"
        case .lineCap: "Line Cap"
        case .lineJoin: "Line Join"
        case .smoothing: "Smoothing"
        case .shapePath: "Shape"
        case .shadowColor: "Shadow Color"
        case .shadowOpacity: "Shadow Opacity"
        case .shadowRadius: "Shadow Radius"
        case .shadowOffset: "Shadow Offset"
        case .backgroundBlur: "Background Blur"
        case .backgroundSaturation: "Background Saturation"
        case .backgroundBlurScale: "Background Blur Scale"
        case .effects: "Effects"
        case .text: "Text"
        case .fontSize: "Font Size"
        case .fontWeight: "Font Weight"
        case .fontFamily: "Font"
        case .italic: "Italic"
        case .textColor: "Text Color"
        case .textAlignment: "Text Alignment"
        case .textVerticalAlignment: "Vertical Alignment"
        case .characterSpacing: "Character Spacing"
        case .lineHeight: "Line Height"
        case .paragraphSpacing: "Paragraph Spacing"
        case .textTransform: "Text Transform"
        case .placeholderColor: "Placeholder Color"
        case .cursorColor: "Cursor Color"
        case .clearButton: "Clear Button"
        case .secureText: "Secure Text"
        case .textBackground: "Text Background"
        case .fitShape: "Fit Shape to Bounds"
        case .cornerMask: "Rounded Corners"
        case .cornerRadii: "Corner Radii"
        case .singleLine: "Single Line"
        case .placeholder: "Placeholder"
        case .image: "Image"
        case .symbol: "Symbol"
        case .video: "Video"
        case .contentMode: "Content Mode"
        case .playing: "Playing"
        case .loops: "Loop"
        case .muted: "Muted"
        case .volume: "Volume"
        case .playbackRate: "Playback Rate"
        case .time: "Time"
        case .clips: "Clip Content"
        case .enabled: "Enabled"
        case .visible: "Visible"
        case .layout: "Arrange Children"
        case .axis: "Axis"
        case .spacing: "Spacing"
        case .padding: "Padding"
        case .paddingHorizontal: "Horizontal Padding"
        case .paddingVertical: "Vertical Padding"
        case .paddingTop: "Top Padding"
        case .paddingBottom: "Bottom Padding"
        case .paddingLeft: "Left Padding"
        case .paddingRight: "Right Padding"
        case .margin: "Margin"
        case .textStyles: "Text Styles"
        case .pageOffsetX: "Screen X Offset"
        case .shimmer: "Shimmer Progress"
        case .shimmerWidth: "Shimmer Band Width"
        case .sublayerStacking: "Stack Order"
        // Not Origami's "Cap & Baseline", so a Group's port of that name, which Tango's
        // views do not follow, is never matched to it by name.
        case .capBaseline: "Cap Height & Baseline"
        case .alignment: "Alignment"
        case .distribution: "Distribution"
        case .columns: "Columns"
        case .scrolls: "Scrolls"
        case .pageSize: "Page Size"
        case .scrollDeceleration: "Deceleration per millisecond"
        case .scrollRubberBand: "Rubber band"
        case .scrollPageProjection: "Page projection"
        case .scrollPagePadding: "Page padding"
        case .scrollSnapResponse: "Snap response"
        case .scrollSnapDamping: "Snap damping"
        case .scrollBoundaryResponse: "Boundary response"
        case .scrollBoundaryDamping: "Boundary damping"
        case .scrollJumpOffset: "Jump offset"
        case .scrollJumpAnimated: "Animate jump"
        case .scrollJump: "Jump"
        case .contentOffset: "Content Offset"
        case .widthMode: "Width Sizing"
        case .heightMode: "Height Sizing"
        case .absolute: "Ignore Layout"
        }
    }

    /// The fixed choices of a text property, or empty when it is free text.
    public var options: [String] {
        switch self {
        case .layout: ["None", "Stack", "Grid", "Wrap"]
        case .axis: ["Vertical", "Horizontal"]
        case .alignment: ["Start", "Center", "End"]
        case .distribution: ["Start", "Center", "End", "Space Between", "Space Evenly"]
        case .textVerticalAlignment: ["Top", "Middle", "Bottom"]
        case .textAlignment: ["Left", "Center", "Right"]
        case .widthMode, .heightMode: ["Fixed", "Grow", "Auto", "Percent"]
        case .contentMode: ["Fill", "Fit", "Stretch"]
        case .clearButton: LayerProperty.clearButtonModes
        default: []
        }
    }

    /// The choices of Origami's iOS Text Field Clear Button (tag 28600), in the order of
    /// their numbers: 0 Never, 1 While Editing, 2 Unless Editing, 3 Always.
    public static let clearButtonModes = ["Never", "While Editing", "Unless Editing", "Always"]

    package var isGradient: Bool { self == .gradient || self == .strokeGradient }

    public var type: PortType {
        switch self {
        case .position, .anchor, .shadowOffset, .pivot: .point
        case .margin, .textStyles, .cornerRadii, .effects, .cameraOrigin, .cameraRotation: .array
        case .perspective, .reflectiveSmoothness, .reflectiveGaussianRadius, .reflectiveOperation: .number
        case .gradient, .strokeGradient, .reflectiveProps: .json
        case .reflectiveTint: .color
        case .pageOffsetX, .shimmer, .shimmerWidth, .cornerMask, .shadowOpacity, .sublayerStacking: .number
        case .fitShape, .smoothing, .capBaseline: .bool
        case .lineCap, .lineJoin, .blendMode: .number
        case .textVerticalAlignment: .text
        case .size: .size
        case .shapePath: .array
        case .opacity, .scale, .scaleY, .scaleZ, .rotation, .rotationX, .rotationY, .positionZ, .pivotZ, .cornerRadius, .strokeWidth, .strokeStart, .strokeEnd, .shadowRadius, .backgroundBlur,
             .backgroundSaturation, .backgroundBlurScale, .fontSize, .fontWeight,
             .characterSpacing, .lineHeight, .paragraphSpacing, .textTransform,
             .spacing, .padding, .paddingHorizontal, .paddingVertical, .paddingTop, .paddingBottom, .paddingLeft, .paddingRight,
             .columns, .pageSize, .contentOffset, .volume, .playbackRate, .time,
             .scrollDeceleration, .scrollRubberBand, .scrollPageProjection, .scrollPagePadding,
             .scrollSnapResponse, .scrollSnapDamping, .scrollBoundaryResponse, .scrollBoundaryDamping,
             .scrollJumpOffset: .number
        case .fill, .strokeColor, .shadowColor, .textColor, .placeholderColor, .cursorColor, .textBackground: .color
        case .text, .placeholder, .image, .symbol, .fontFamily, .video, .contentMode, .textAlignment, .layout, .axis, .alignment, .distribution,
             .widthMode, .heightMode, .clearButton, .cloneLayer: .text
        case .clips, .enabled, .visible, .absolute, .singleLine, .italic, .scrolls, .playing, .loops, .muted, .scrollJumpAnimated,
             .secureText: .bool
        case .scrollJump: .pulse
        }
    }

    public func defaultValue(for kind: LayerKind) -> Value {
        switch self {
        case .position: return .point(.zero)
        case .size:
            switch kind {
            case .screen: return .size(Size2(width: 390, height: 844))
            case .text: return .size(Size2(width: 200, height: 28))
            case .symbol: return .size(Size2(width: 24, height: 24))
            case .textField: return .size(Size2(width: 300, height: 44))
            case .video: return .size(Size2(width: 320, height: 180))
            default: return .size(Size2(width: 100, height: 100))
            }
        case .anchor: return .point(.zero)
        case .opacity, .shadowOpacity: return .number(1)
        case .scale, .scaleY, .scaleZ: return .number(1)
        case .rotation, .rotationX, .rotationY, .positionZ, .pivotZ: return .number(0)
        case .perspective: return .number(500)
        case .cameraOrigin, .cameraRotation: return .array([.number(0), .number(0), .number(0)])
        case .pivot: return .point(Point2(x: 0.5, y: 0.5))
        case .fill:
            switch kind {
            case .screen: return .color(.white)
            case .view, .text, .image, .component, .lottie: return .color(.clear)
            case .symbol: return .color(.black)
            case .textField: return .color(ColorValue(white: 0.93))
            case .video: return .color(.black)
            default: return .color(ColorValue(white: 0.85))
            }
        case .gradient, .strokeGradient, .reflectiveProps: return .object([:])
        case .reflectiveTint: return .color(ColorValue(white: 0.5, alpha: 0))
        case .reflectiveSmoothness: return .number(40)
        case .reflectiveGaussianRadius, .reflectiveOperation: return .number(0)
        case .cloneLayer: return .text("")
        case .cornerRadius: return .number(kind == .textField ? 10 : 0)
        case .strokeColor: return .color(.black)
        case .strokeWidth: return .number(0)
        case .strokeStart: return .number(0)
        case .strokeEnd: return .number(1)
        case .lineCap, .lineJoin, .blendMode: return .number(0)
        case .smoothing: return .bool(true)
        case .shapePath: return .array([])
        case .fitShape: return .bool(false)
        case .cornerMask: return .number(15)
        case .shadowColor: return .color(ColorValue(white: 0, alpha: 0.25))
        case .shadowRadius, .backgroundBlur: return .number(0)
        case .backgroundSaturation, .backgroundBlurScale: return .number(1)
        case .shadowOffset: return .point(Point2(x: 0, y: 2))
        case .text: return .text(kind == .textField ? "" : "Text")
        case .placeholder: return .text("Placeholder")
        case .placeholderColor: return .color(ColorValue(white: 1, alpha: 0.3))
        case .cursorColor: return .color(ColorValue(red: 0, green: 0.478, blue: 1))
        // Tango's own text fields have no clear button; an imported iOS Text Field stores its setting.
        case .clearButton: return .text("Never")
        case .secureText: return .bool(false)
        case .textBackground: return .color(.clear)
        case .textVerticalAlignment: return .text(kind == .textField ? "Middle" : "Top")
        case .characterSpacing: return .number(-10000)
        case .lineHeight, .paragraphSpacing, .textTransform: return .number(0)
        case .fontSize: return .number(17)
        case .fontWeight: return .number(400)
        case .fontFamily: return .text("")
        case .italic: return .bool(false)
        case .textColor: return .color(.black)
        case .textAlignment: return .text("Left")
        case .singleLine: return .bool(false)
        case .image: return .text("")
        case .symbol: return .text("star.fill")
        case .video: return .text("")
        case .contentMode: return .text("Fill")
        case .playing, .loops: return .bool(true)
        case .muted: return .bool(false)
        case .volume, .playbackRate: return .number(1)
        case .time: return .number(0)
        case .clips: return .bool(kind == .screen)
        case .enabled, .visible: return .bool(true)
        case .layout: return .text("None")
        case .axis: return .text("Vertical")
        case .spacing: return .number(0)
        case .padding: return .number(kind == .textField ? 12 : 0)
        case .margin, .textStyles, .cornerRadii, .effects: return .array([])
        case .pageOffsetX: return .number(0)
        case .shimmer: return .number(-1)
        case .shimmerWidth: return .number(0)
        case .sublayerStacking: return .number(0)
        case .capBaseline: return .bool(false)
        case .paddingHorizontal, .paddingVertical, .paddingTop, .paddingBottom, .paddingLeft, .paddingRight: return .number(0)
        case .alignment: return .text("Start")
        case .distribution: return .text("Start")
        case .columns: return .number(2)
        case .scrolls: return .bool(false)
        case .pageSize, .contentOffset, .scrollPagePadding, .scrollJumpOffset: return .number(0)
        case .scrollDeceleration: return .number(0.998)
        case .scrollRubberBand: return .number(0.55)
        case .scrollPageProjection: return .number(0.18)
        case .scrollSnapResponse: return .number(0.4)
        case .scrollBoundaryResponse: return .number(0.45)
        case .scrollSnapDamping, .scrollBoundaryDamping: return .number(1)
        case .scrollJumpAnimated: return .bool(false)
        case .scrollJump: return .pulse(false)
        case .widthMode, .heightMode: return .text("Fixed")
        case .absolute: return .bool(false)
        }
    }

    /// What a property follows until it has a value of its own: a side's padding its
    /// horizontal or vertical padding, Scale Y and Scale Z the Scale. nil for any other property.
    public var follows: LayerProperty? {
        switch self {
        case .paddingTop, .paddingBottom: .paddingVertical
        case .paddingLeft, .paddingRight: .paddingHorizontal
        case .scaleY, .scaleZ: .scale
        default: nil
        }
    }

    private static let geometry: [LayerProperty] = [
        .position, .size, .positionZ, .anchor, .pivot, .pivotZ, .opacity, .scale, .rotation, .rotationX, .rotationY,
    ]
    static let paddings: [LayerProperty] = [.paddingHorizontal, .paddingVertical, .paddingTop, .paddingBottom, .paddingLeft, .paddingRight]
    static let stackSettings: [LayerProperty] = [.axis, .spacing] + paddings + [.alignment, .distribution]
    static let gridSettings: [LayerProperty] = [.columns, .spacing] + paddings + [.alignment]
    static let scrollSettings: [LayerProperty] = [
        .pageSize, .scrollDeceleration, .scrollRubberBand, .scrollPageProjection, .scrollPagePadding,
        .scrollSnapResponse, .scrollSnapDamping, .scrollBoundaryResponse, .scrollBoundaryDamping,
        .scrollJumpOffset, .scrollJumpAnimated, .scrollJump,
    ]
    /// What an imported Clone Layer shows, in Inspector order: Origami's ports for it
    /// (special_layer_patches.cpp, CloneLayerPatch) and no fill, layout or scrolling, which
    /// it has none of. Enable is `visible`, Position Type `absolute`.
    static let cloneSettings: [LayerProperty] = geometry + [
        .cloneLayer, .blendMode, .effects, .cornerRadius, .smoothing, .cornerMask,
        .strokeColor, .strokeWidth, .strokeStart, .strokeEnd, .lineCap, .lineJoin,
        .shadowColor, .shadowOpacity, .shadowRadius, .shadowOffset, .enabled,
        .visible, .widthMode, .heightMode, .absolute,
    ]
    /// What an imported Reflective Container or Reflective Element shows, in Inspector order:
    /// Origami's ports for each (special_layer_patches.cpp, ReflectiveContainerLayerPatch and
    /// ReflectiveElementLayerPatch). Neither has a fill or a stroke. The container has no
    /// transform or corner radius, and its Background is the glass tint; the element has
    /// Operation and the standard transform. Both arrange children and take shadows and
    /// filters. Enable is `visible`, Position Type `absolute`, Stack `sublayerStacking`.
    static func reflectiveSettings(_ role: Layer.ReflectiveRole, arrangement: ViewType) -> [LayerProperty] {
        let children: [LayerProperty] = switch arrangement {
        case .stack, .scrollView: stackSettings
        case .grid: gridSettings
        default: []
        }
        let shared: [LayerProperty] = [.blendMode, .effects, .shadowColor, .shadowOpacity, .shadowRadius, .shadowOffset, .clips, .enabled, .layout]
            + children + [.sublayerStacking, .capBaseline, .visible, .widthMode, .heightMode, .absolute]
        switch role {
        case .container:
            return [.position, .size, .positionZ, .anchor, .opacity,
                    .reflectiveTint, .reflectiveSmoothness, .reflectiveGaussianRadius, .reflectiveProps] + shared
        case .element:
            return geometry + [.cornerRadius, .cornerMask, .reflectiveOperation] + shared
        }
    }

    /// The properties a type of view shows, in Inspector order. A stack, a grid and a
    /// scroll view are views with their own settings added.
    public static func properties(for type: ViewType) -> [LayerProperty] {
        let look: [LayerProperty] = [.fill, .gradient, .backgroundBlur, .backgroundSaturation, .backgroundBlurScale, .effects, .cornerRadius, .smoothing, .cornerMask, .strokeColor, .strokeWidth, .strokeGradient, .strokeStart, .strokeEnd, .lineCap, .lineJoin, .shapePath, .fitShape, .shadowColor, .shadowOpacity, .shadowRadius, .shadowOffset, .clips, .enabled]
        let child: [LayerProperty] = [.visible, .widthMode, .heightMode, .absolute]
        switch type {
        case .screen: return [.size, .fill, .gradient, .cornerRadius, .smoothing, .layout]
        case .view: return geometry + look + child
        case .stack: return geometry + look + stackSettings + child
        case .scrollView: return geometry + look + stackSettings + scrollSettings + child
        case .grid: return geometry + look + gridSettings + child
        case .shader: return geometry + look.filter { $0 != .strokeGradient } + child
        case .custom, .scene: return geometry + look + child
        case .ellipse: return properties(for: LayerKind.ellipse)
        case .text: return properties(for: LayerKind.text)
        case .image: return properties(for: LayerKind.image)
        case .symbol: return properties(for: LayerKind.symbol)
        case .textField: return properties(for: LayerKind.textField)
        case .camera: return properties(for: LayerKind.camera)
        case .video: return properties(for: LayerKind.video)
        case .lottie: return properties(for: LayerKind.lottie)
        case .component: return instanceOwned
        }
    }

    /// Every property a stored kind can hold, whichever type of view it is at the moment.
    public static func properties(for kind: LayerKind) -> [LayerProperty] {
        let shadow: [LayerProperty] = [.shadowColor, .shadowOpacity, .shadowRadius, .shadowOffset]
        let container: [LayerProperty] = [.layout, .axis, .columns, .spacing] + paddings + [.alignment, .distribution]
        let child: [LayerProperty] = [.visible, .widthMode, .heightMode, .absolute]
        switch kind {
        case .screen:
            return [.size, .fill, .gradient, .cornerRadius, .smoothing] + container
        case .view:
            return geometry + [.fill, .gradient, .backgroundBlur, .backgroundSaturation, .backgroundBlurScale, .effects, .cornerRadius, .smoothing, .strokeColor, .strokeWidth, .strokeGradient, .strokeStart, .strokeEnd, .lineCap, .lineJoin, .shapePath, .fitShape, .cornerMask] + shadow + [.clips, .enabled]
                + container + [.scrolls] + scrollSettings + child + [.cloneLayer, .perspective, .cameraOrigin, .cameraRotation]
        case .ellipse:
            return geometry + [.fill, .gradient, .effects, .strokeColor, .strokeWidth, .strokeGradient, .strokeStart, .strokeEnd, .lineCap, .lineJoin] + shadow + [.enabled] + child
        case .text:
            return geometry + [.text, .fontFamily, .fontSize, .fontWeight, .italic, .textColor, .textAlignment, .textVerticalAlignment, .singleLine, .effects, .enabled] + child
        case .image:
            return geometry + [.image, .effects, .cornerRadius, .smoothing] + shadow + [.enabled] + child
        case .symbol:
            return geometry + [.symbol, .fill, .fontWeight, .effects, .enabled] + child
        case .camera:
            return geometry + [.cornerRadius, .smoothing, .enabled] + child
        case .video:
            return geometry + [.video, .contentMode, .playing, .loops, .time, .playbackRate, .muted, .volume,
                               .fill, .effects, .cornerRadius, .smoothing, .enabled] + child
        case .lottie:
            return geometry + [.video, .contentMode, .playing, .loops, .time, .playbackRate,
                               .fill, .effects, .cornerRadius, .smoothing, .enabled] + child
        case .textField:
            return geometry + [.text, .placeholder, .placeholderColor, .cursorColor, .fontFamily, .fontSize, .fontWeight, .italic, .textColor, .textAlignment, .textVerticalAlignment,
                               .fill, .effects, .cornerRadius, .smoothing, .strokeColor, .strokeWidth, .padding, .enabled] + child
        case .component:
            return LayerProperty.instanceOwned
        }
    }

    /// The properties a component instance sets for itself. Everything else about how it
    /// looks comes from the component's definition.
    public static let instanceOwned: [LayerProperty] = geometry + [.enabled, .visible, .widthMode, .heightMode, .absolute]

}

/// What a view is to the person building with it. Several types are one stored kind with
/// different settings: a stack is a view that arranges its children along an axis, a grid
/// one that arranges them in columns.
public enum ViewType: String, Sendable, CaseIterable {
    case screen, view, stack, grid, scrollView, ellipse, text, image, symbol, textField, camera, video, lottie, component
    /// A view drawn through a Metal shader: stored as a view with `Layer.shader` set.
    case shader
    /// A view an extension draws: stored as a view with `Layer.custom` set. What it is
    /// called, and its inputs, come from the extension.
    case custom
    /// A view that shows things in three dimensions: stored as a view with `Layer.scene` set.
    case scene

    public var displayName: String {
        switch self {
        case .screen: "Screen"
        case .view: "View"
        case .stack: "Stack"
        case .grid: "Grid"
        case .scrollView: "Scroll View"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .image: "Image"
        case .symbol: "Symbol"
        case .textField: "Text Field"
        case .camera: "Camera"
        case .video: "Video"
        case .lottie: "Lottie"
        case .component: "Component"
        case .shader: "Shader"
        case .custom: "Extension View"
        case .scene: "Scene"
        }
    }

    /// The inputs a new patch of this type shows. The Inspector shows and hides the rest.
    public var preset: [String] {
        switch self {
        case .screen: ["fill"]
        case .view, .ellipse: ["x", "y", "width", "height", "fill"]
        case .stack, .grid: ["x", "y", "width", "height", "spacing"]
        case .scrollView: ["x", "y", "width", "height"]
        case .text: ["x", "y", "text"]
        case .image: ["x", "y", "width", "height", "image"]
        case .symbol: ["x", "y", "symbol"]
        case .textField: ["x", "y", "width", "text"]
        case .camera: ["x", "y", "width", "height"]
        case .video, .lottie: ["x", "y", "width", "height", "playing"]
        case .component: ["x", "y"]
        case .shader, .custom: ["x", "y", "width", "height"]
        case .scene: ["x", "y", "width", "height"] + SceneUse.presetPorts
        }
    }
}

/// One input of a view's patch: a property, or one half of its position or size. A view is
/// placed by four numbers (x, y, width, height); they are stored as `position` and `size`.
public struct ViewInput: Hashable, Sendable, Identifiable {
    public enum Part: String, Sendable, CaseIterable {
        case x, y, width, height

        public var property: LayerProperty { self == .x || self == .y ? .position : .size }
    }

    public let property: LayerProperty
    public let part: Part?
    fileprivate var offersTile = false

    public init(_ property: LayerProperty) {
        self.property = property
        self.part = nil
    }

    public init(_ part: Part) {
        self.property = part.property
        self.part = part
    }

    /// The input with this port id: "x", "y", "width", "height" or a property's name.
    public init?(id: String) {
        if let part = Part(rawValue: id) {
            self.init(part)
        } else if let property = LayerProperty(rawValue: id) {
            self.init(property)
        } else {
            return nil
        }
    }

    public var id: String { part?.rawValue ?? property.rawValue }

    public var name: String {
        switch part {
        case .x: "X"
        case .y: "Y"
        case .width: "Width"
        case .height: "Height"
        case nil: property.displayName
        }
    }

    public var type: PortType { part == nil ? property.type : .number }
    public var options: [String] {
        if offersTile { return property.options + ["Tile"] }
        return part == nil ? property.options : []
    }

    /// This input's share of a whole property value.
    public func value(from whole: Value) -> Value {
        switch part {
        case .x: .number(whole.pointValue.x)
        case .y: .number(whole.pointValue.y)
        case .width: .number(whole.sizeValue.width)
        case .height: .number(whole.sizeValue.height)
        case nil: whole
        }
    }

    /// The whole property value with this input's share replaced.
    public func setting(_ value: Value, in whole: Value) -> Value {
        let number = value.numberValue
        switch part {
        case .x: return .point(Point2(x: number, y: whole.pointValue.y))
        case .y: return .point(Point2(x: whole.pointValue.x, y: number))
        case .width: return .size(Size2(width: number, height: whole.sizeValue.height))
        case .height: return .size(Size2(width: whole.sizeValue.width, height: number))
        case nil: return value
        }
    }

    public func value(in layer: Layer) -> Value { value(from: layer.value(property)) }

    public func set(_ value: Value, on layer: inout Layer) {
        guard let coerced = value.coerced(to: type) else { return }
        layer.set(property, setting(coerced, in: layer.value(property)))
    }

    /// Every input a view's patch can have: the four numbers first, then each property.
    public static let all: [ViewInput] = Part.allCases.map(ViewInput.init)
        + LayerProperty.allCases.filter { $0 != .contentOffset }.map(ViewInput.init)
}

/// An output every view's patch has: where layout put the view on the last frame. x and y
/// are its position in the view it is in (what the x and y inputs set, so a stack's child
/// reports where it was placed), width and height its laid-out size. Like inputs, they
/// show on the patch only when chosen (`PatchNode.shownPorts`) or cabled. The ids differ
/// from the inputs' so one list of shown ports can hold both.
public enum ViewOutput: String, CaseIterable, Sendable, Identifiable {
    case x = "frameX"
    case y = "frameY"
    case width = "frameWidth"
    case height = "frameHeight"

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .x: "X"
        case .y: "Y"
        case .width: "Width"
        case .height: "Height"
        }
    }

    public var type: PortType { .number }

    /// The input with the same name, which sets what this output reports.
    public var input: ViewInput {
        switch self {
        case .x: ViewInput(.x)
        case .y: ViewInput(.y)
        case .width: ViewInput(.width)
        case .height: ViewInput(.height)
        }
    }

    public static let ids: Set<String> = Set(allCases.map(\.rawValue))

    /// The frame outputs a view's patch shows: the chosen ones and the cabled ones, in order.
    public static func shown(chosen: [String]?, cabled: Set<String>) -> [ViewOutput] {
        let chosen = Set(chosen ?? [])
        return allCases.filter { chosen.contains($0.id) || cabled.contains($0.id) }
    }
}

/// A node in the layer tree. Children later in the array draw on top of earlier ones.
public struct Layer: Codable, Identifiable, Hashable, Sendable {
    public var id: LayerID
    public var name: String
    public var kind: LayerKind
    /// Only values that differ from the kind's defaults are stored.
    public var properties: [LayerProperty: Value]
    public var children: [Layer]
    /// Set on layers of kind `.component`: which component, and this use's input values.
    public var component: ComponentUse?
    /// Set on a view drawn through a shader: the Metal source and the values of its inputs.
    public var shader: ShaderUse?
    /// Set on a view an extension draws: which of its views, and the values of its inputs.
    public var custom: CustomViewUse?
    /// Set on a scene view: the things in it, its camera and its light.
    public var scene: SceneUse?
    /// Set on a view directly in the root that is one of the prototype's screens: it
    /// fills the device, and only the one being shown is there while the prototype runs.
    /// A document with none has one screen, the root itself.
    public var page: Bool?
    /// Set on a screen that is already presented when the prototype starts, over the
    /// screens before it, as an Origami Screen whose Start State is on. Nothing moves at
    /// the start; Navigate Back takes it away the way its Navigate patch brings it. The
    /// first screen is where the stack starts, so it is never presented over another.
    public var startsPresented: Bool?
    /// In a mask group the first child supplies alpha for the remaining children.
    public var maskGroup: Bool?
    /// Set on layers imported from Origami: the renderer builds their transform the way
    /// Origami's does (perspective from the screen width, rotation X then Y then Z, scale,
    /// then Z translation) instead of Tango's affine approximation. Absent on native
    /// documents, which keep Tango's own transform.
    public var origamiTransform: Bool?
    /// Pixels per point of the imported screen's image assets, keyed by their Tango file names.
    package var origamiImageScales: [String: Double]?
    /// Original names when the archive stores the bytes under a numeric resource ID.
    package var origamiImageNames: [String: String]?
    /// An explicit corner style, absent on views that use Tango's continuous default.
    public var smoothCorners: Bool? {
        get { properties[.smoothing]?.boolValue }
        set { properties[.smoothing] = newValue.map(Value.bool) }
    }
    /// Set on layers imported from Origami's Rectangle: its fill is a rounded-rectangle
    /// path, so equal corners rasterize as a path rather than a layer's native corner mask.
    public var origamiRectangle: Bool?
    /// A Blur Effect's content is the backdrop, even when only its Effects change it.
    package var origamiBackdrop: Bool?
    /// Origami slides the Sublayer Container independently of its screen's X Offset.
    package var screenContent: Bool?
    /// The first enabled child supplies the instance's appearance and layout.
    package var origamiRootChoices: Bool?
    /// A missing face draws in the system font but keeps its own line metrics.
    package var origamiFallbackFace: String?
    package enum BorderPosition: Int, Codable, Sendable {
        case inside = 0, center, outside
    }
    package var origamiBorderPosition: BorderPosition?
    /// Origami fields keep focus until End Editing or another field takes it.
    package var origamiTextInput: Bool?
    /// Set on a view imported from Origami's Clone Layer (builtin 7026): instead of a fill
    /// and children it shows a live mirror of the view its `cloneLayer` names, one copy per
    /// copy of that view.
    public var origamiClone: Bool?
    /// What an imported Liquid Glass layer is in Origami's merged glass: a Reflective
    /// Container (builtin 7027) or one of its Reflective Elements (builtin 7028).
    public enum ReflectiveRole: String, Codable, Sendable {
        case container, element
    }
    /// Set on a view imported from Origami's Reflective Container or Reflective Element. A
    /// container draws only the children that are elements (RenderStateBuilder.cpp,
    /// shouldSkipReflectiveContainerChild): any other child stays in the document but is not
    /// drawn, laid out or touched. The open-source renderer draws neither as glass, so both
    /// show as plain views holding their content.
    public var origamiReflective: ReflectiveRole?
    /// Where this view came from when the screen was sketched from code: a note an agent
    /// writes, such as `ProfileHeader.swift:42`, and reads back when it carries changes home.
    public var source: String?

    /// The fill a new plain view is given so it can be seen. The stored default is clear,
    /// which is right for a stack, a grid and a component's root.
    public static let viewFill = ColorValue(white: 0.85)

    private enum CodingKeys: String, CodingKey { case id, name, kind, properties, children, component, shader, custom, scene, page, startsPresented, maskGroup, source, origamiTransform, origamiImageScales, origamiImageNames, origamiRectangle, origamiBackdrop, screenContent, origamiRootChoices, origamiFallbackFace, origamiBorderPosition, origamiTextInput, origamiClone, origamiReflective }
    private enum LegacyKeys: String, CodingKey { case smoothCorners }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(LayerID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decode(LayerKind.self, forKey: .kind)
        properties = try container.decode([LayerProperty: Value].self, forKey: .properties)
        children = try container.decodeIfPresent([Layer].self, forKey: .children) ?? []
        component = try container.decodeIfPresent(ComponentUse.self, forKey: .component)
        shader = try container.decodeIfPresent(ShaderUse.self, forKey: .shader)
        custom = try container.decodeIfPresent(CustomViewUse.self, forKey: .custom)
        scene = try container.decodeIfPresent(SceneUse.self, forKey: .scene)
        page = try container.decodeIfPresent(Bool.self, forKey: .page)
        startsPresented = try container.decodeIfPresent(Bool.self, forKey: .startsPresented)
        maskGroup = try container.decodeIfPresent(Bool.self, forKey: .maskGroup)
        origamiTransform = try container.decodeIfPresent(Bool.self, forKey: .origamiTransform)
        origamiImageScales = try container.decodeIfPresent([String: Double].self, forKey: .origamiImageScales)
        origamiImageNames = try container.decodeIfPresent([String: String].self, forKey: .origamiImageNames)
        if properties[.smoothing] == nil {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            properties[.smoothing] = try legacy.decodeIfPresent(Bool.self, forKey: .smoothCorners).map(Value.bool)
        }
        origamiRectangle = try container.decodeIfPresent(Bool.self, forKey: .origamiRectangle)
        origamiBackdrop = try container.decodeIfPresent(Bool.self, forKey: .origamiBackdrop)
        screenContent = try container.decodeIfPresent(Bool.self, forKey: .screenContent)
        origamiRootChoices = try container.decodeIfPresent(Bool.self, forKey: .origamiRootChoices)
        origamiFallbackFace = try container.decodeIfPresent(String.self, forKey: .origamiFallbackFace)
        origamiBorderPosition = try container.decodeIfPresent(BorderPosition.self, forKey: .origamiBorderPosition)
        origamiTextInput = try container.decodeIfPresent(Bool.self, forKey: .origamiTextInput)
        origamiClone = try container.decodeIfPresent(Bool.self, forKey: .origamiClone)
        origamiReflective = try container.decodeIfPresent(ReflectiveRole.self, forKey: .origamiReflective)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        // A version 2 rectangle was gray unless told otherwise.
        if try container.decode(String.self, forKey: .kind) == "rectangle", properties[.fill] == nil {
            properties[.fill] = .color(Layer.viewFill)
        }
        // Then the direction of a stack was the arrangement itself, and a container had one
        // padding for all four sides.
        if kind.canHaveChildren {
            if let layout = properties[.layout]?.textValue, layout == "Horizontal" || layout == "Vertical" {
                properties[.layout] = .text("Stack")
                properties[.axis] = layout == "Horizontal" ? .text(layout) : nil
            }
            if let padding = properties.removeValue(forKey: .padding) {
                properties[.paddingHorizontal] = padding
                properties[.paddingVertical] = padding
            }
        }
    }

    /// Keeps what is stored as it would be read back from a file, through the whole tree:
    /// a container's one `padding` (which reading turns into horizontal and vertical
    /// padding, as for version 2 files) is split the same way, and a number that is not
    /// finite, which JSON cannot write, is dropped so the property's default applies.
    /// `Document.normalize` runs it after every edit.
    public mutating func settleStoredValues() {
        if kind.canHaveChildren, let padding = properties.removeValue(forKey: .padding) {
            properties[.paddingHorizontal] = padding
            properties[.paddingVertical] = padding
        }
        for (property, value) in properties where !value.isFinite { properties[property] = nil }
        if let inputs = component?.inputs {
            for (key, value) in inputs where !value.isFinite { component?.inputs[key] = nil }
        }
        if let inputs = custom?.inputs {
            for (key, value) in inputs where !value.isFinite { custom?.inputs[key] = nil }
        }
        if let inputs = shader?.inputs {
            for (key, value) in inputs where !value.isFinite { shader?.inputs[key] = nil }
        }
        scene?.settleStoredValues()
        for index in children.indices { children[index].settleStoredValues() }
    }

    /// Keeps `page` and `startsPresented` only where they mean something: on a plain view
    /// directly in the root. `inRoot` says whether this layer is the root (a component's
    /// root never is).
    public mutating func settlePages(inRoot: Bool) {
        page = nil
        startsPresented = nil
        for index in children.indices {
            let kept = inRoot && children[index].isPage
            let presented = children[index].startsPresented == true ? true : nil
            children[index].settlePages(inRoot: false)
            if kept {
                children[index].page = true
                children[index].startsPresented = presented
            }
        }
    }

    public init(
        id: LayerID = LayerID(),
        name: String? = nil,
        kind: LayerKind,
        properties: [LayerProperty: Value] = [:],
        children: [Layer] = [],
        component: ComponentUse? = nil,
        shader: ShaderUse? = nil
    ) {
        self.id = id
        self.name = name ?? kind.displayName
        self.kind = kind
        self.properties = properties
        self.children = children
        self.component = component
        self.shader = shader
    }

    public func value(_ property: LayerProperty) -> Value {
        if let own = properties[property] { return own }
        // Custom paths predate the cap input and used round ends.
        if property == .lineCap, properties[.shapePath] != nil { return .number(1) }
        if let followed = property.follows { return value(followed) }
        return property.defaultValue(for: kind)
    }

    public mutating func set(_ property: LayerProperty, _ value: Value) {
        if let coerced = value.coerced(to: property.type) {
            // Pulses fire on live cables, never as saved literals.
            properties[property] = coerced.pulseValue ? .pulse(false) : coerced
        }
    }

    // MARK: As a view

    /// A new view of a type, set up the way that type starts out.
    public static func new(_ type: ViewType, name: String? = nil) -> Layer {
        let kind: LayerKind
        var properties: [LayerProperty: Value] = [:]
        switch type {
        case .screen: kind = .screen
        case .view:
            kind = .view
            properties[.fill] = .color(Layer.viewFill)
        case .stack:
            kind = .view
            properties[.layout] = .text("Stack")
        case .scrollView:
            kind = .view
            properties[.layout] = .text("Stack")
            properties[.scrolls] = .bool(true)
            properties[.clips] = .bool(true)
        case .grid:
            kind = .view
            properties[.layout] = .text("Grid")
        case .ellipse: kind = .ellipse
        case .text: kind = .text
        case .image: kind = .image
        case .symbol: kind = .symbol
        case .textField: kind = .textField
        case .camera: kind = .camera
        case .video: kind = .video
        case .lottie:
            kind = .lottie
            properties[.contentMode] = .text("Fit")
        case .component: kind = .component
        case .shader, .custom:
            kind = .view
            properties[.size] = .size(Size2(width: 200, height: 200))
        case .scene:
            kind = .view
            properties[.size] = .size(Size2(width: 240, height: 240))
        }
        var layer = Layer(name: name ?? type.displayName, kind: kind, properties: properties)
        if type == .shader { layer.shader = ShaderUse(source: ShaderUse.template) }
        if type == .scene { layer.scene = SceneUse.template }
        return layer
    }

    /// Whether this is one of the prototype's screens (see `page`).
    public var isPage: Bool { page == true && kind == .view }

    /// Whether this is an imported Clone Layer (`origamiClone`).
    public var isClone: Bool { origamiClone == true && kind == .view }

    /// The view an imported Clone Layer names in `cloneLayer`; nil for None, a name that is
    /// not an ID, and any other view.
    public var cloneSource: LayerID? {
        guard isClone else { return nil }
        return UUID(uuidString: value(.cloneLayer).textValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether an imported Reflective Container draws this child: a Reflective Element, or a
    /// mask group whose mask is one (what it masks goes with the mask, as Origami's masked
    /// layers do).
    public var joinsReflectiveContainer: Bool {
        origamiReflective == .element || (maskGroup == true && children.first?.origamiReflective == .element)
    }

    /// Whether this tree holds a Clone Layer, found without copying the tree.
    public var containsClone: Bool {
        isClone || children.contains(where: \.containsClone)
    }

    /// Points each Clone Layer in this tree whose view `map` gives a new ID at that view
    /// instead: a copy of a clone together with what it mirrors mirrors the copy. A view
    /// `map` does not know keeps its clones pointing where they were.
    public mutating func remapCloneSources(_ map: (LayerID) -> LayerID?) {
        if let source = cloneSource, let target = map(source) {
            properties[.cloneLayer] = .text(target.uuidString)
        }
        for index in children.indices { children[index].remapCloneSources(map) }
    }

    /// A new screen: a plain view that fills the device, white like the root.
    public static func newPage(name: String) -> Layer {
        var layer = Layer(name: name, kind: .view, properties: [.fill: .color(.white), .clips: .bool(true)])
        layer.page = true
        return layer
    }

    /// The inputs this view's patch shows until others are chosen. A screen fills the
    /// device, so where and how large it is are not shown.
    public var preset: [String] { isPage ? ViewType.screen.preset : type.preset }

    /// What this view is to the person: a Screen, the Device that holds screens, or its type.
    public var typeName: String {
        if isPage { return "Screen" }
        if kind == .screen, !pages.isEmpty { return "Device" }
        return type.displayName
    }

    /// The screens directly in this view, in order. The first is where a prototype starts.
    public var pages: [Layer] { children.filter(\.isPage) }

    public var type: ViewType {
        switch kind {
        case .screen: return .screen
        case .view: return shader != nil ? .shader : (custom != nil ? .custom : (scene != nil ? .scene : arrangement))
        case .ellipse: return .ellipse
        case .text: return .text
        case .image: return .image
        case .symbol: return .symbol
        case .camera: return .camera
        case .video: return .video
        case .lottie: return .lottie
        case .textField: return .textField
        case .component: return .component
        }
    }

    /// What this view does with its children: `.view` (nothing), `.stack`, `.scrollView`
    /// or `.grid`. For a plain view that is its type; a screen can arrange its children too.
    public var arrangement: ViewType {
        guard kind.canHaveChildren else { return .view }
        switch value(.layout).textValue {
        case "Stack", "Horizontal", "Vertical": return value(.scrolls).boolValue ? .scrollView : .stack
        case "Grid": return .grid
        case "Wrap": return .stack
        default: return .view
        }
    }

    /// The properties this view shows, in Inspector order.
    public var applicable: [LayerProperty] {
        let isOrigamiEmitter = scene?.objects.contains { $0.values[OrigamiParticleSettings.markerKey] != nil } == true
        var result = typeProperties(isOrigamiEmitter: isOrigamiEmitter)
        if origamiTransform == true, properties[.blendMode] != nil, !result.contains(.blendMode) {
            result.insert(.blendMode, at: result.firstIndex(of: .opacity).map { $0 + 1 } ?? 0)
        }
        // The outer view of an imported 3D Scene has the same axes as other layers.
        if origamiTransform == true, !isOrigamiEmitter, let scale = result.firstIndex(of: .scale) {
            result.insert(contentsOf: [.scaleY, .scaleZ], at: scale + 1)
        }
        // An imported Screen's content keeps its Stack and Cap & Baseline.
        if screenContent == true {
            result += [LayerProperty.sublayerStacking, .capBaseline].filter { properties[$0] != nil }
        }
        return result
    }

    private func typeProperties(isOrigamiEmitter: Bool) -> [LayerProperty] {
        // One of the prototype's screens fills the device: where it is and how large are not
        // its own, and nor is anything that only means something to a view inside another.
        if isPage {
            let settings: [LayerProperty] = switch arrangement {
            case .stack: LayerProperty.stackSettings
            case .scrollView: LayerProperty.stackSettings + LayerProperty.scrollSettings
            case .grid: LayerProperty.gridSettings
            default: []
            }
            return [.fill, .layout] + settings
        }
        // The device that holds screens only gives them its size, and shows its fill behind
        // them while they move.
        if kind == .screen, !pages.isEmpty { return [.size, .fill] }
        // A Clone Layer has its own frame, stroke, shadow and filters, and the view it mirrors.
        if isClone { return LayerProperty.cloneSettings }
        if kind == .view, let role = origamiReflective {
            return LayerProperty.reflectiveSettings(role, arrangement: arrangement)
        }
        // A screen, a shader view, a scene view and a view an extension draws can arrange what is in them too.
        guard kind == .screen || type == .shader || type == .custom || type == .scene else {
            var properties = LayerProperty.properties(for: type)
            if origamiTransform == true, kind == .view, self.properties[.perspective] != nil {
                if let first = properties.firstIndex(of: .fill), let last = properties.firstIndex(of: .clips) {
                    properties.replaceSubrange(first...last, with: [.perspective, .cameraOrigin, .cameraRotation, .sublayerStacking, .capBaseline, .effects])
                }
                return properties
            }
            if origamiTransform == true, self.properties[.reflectiveProps] != nil,
               let fill = properties.firstIndex(of: .fill) {
                properties.insert(contentsOf: [.reflectiveTint, .reflectiveProps], at: fill)
            }
            // Only an imported iOS Text Field, which stores its Clear Button, has a clear button,
            // and the component's Secure Text, Display Text Background and Character Spacing.
            if kind == .textField, self.properties[.clearButton] != nil, let cursor = properties.firstIndex(of: .cursorColor) {
                properties.insert(contentsOf: [.clearButton, .secureText], at: cursor + 1)
                if let color = properties.firstIndex(of: .textColor) { properties.insert(.textBackground, at: color + 1) }
                if let vertical = properties.firstIndex(of: .textVerticalAlignment) {
                    properties.insert(.characterSpacing, at: vertical + 1)
                }
            }
            if kind == .image, origamiTransform == true, let image = properties.firstIndex(of: .image) {
                properties.insert(.contentMode, at: image + 1)
            }
            // Only imported text sets itself with Origami's own typography.
            if kind == .text, origamiTransform == true, let vertical = properties.firstIndex(of: .textVerticalAlignment) {
                properties.insert(contentsOf: [.characterSpacing, .lineHeight, .paragraphSpacing, .textTransform], at: vertical + 1)
            }
            return properties
        }
        let settings: [LayerProperty]
        switch arrangement {
        case .stack: settings = LayerProperty.stackSettings
        case .scrollView: settings = LayerProperty.stackSettings + (kind == .screen ? [] : LayerProperty.scrollSettings)
        case .grid: settings = LayerProperty.gridSettings
        default: settings = []
        }
        guard kind == .screen else {
            var all = LayerProperty.properties(for: type)
            all.insert(contentsOf: [.layout] + settings, at: all.count - 3)
            // An imported emitter uses the view's Image as its sprite, even when empty.
            if isOrigamiEmitter, let fill = all.firstIndex(of: .fill) {
                all.insert(.image, at: fill)
            }
            return all
        }
        return LayerProperty.properties(for: ViewType.screen) + settings
    }

    package func input(for property: LayerProperty) -> ViewInput {
        var input = ViewInput(property)
        input.offersTile = property == .contentMode && kind == .image && origamiTransform == true
        return input
    }

    /// The inputs this view has, in Inspector order: position and size as four numbers.
    public var inputs: [ViewInput] {
        applicable.flatMap { property -> [ViewInput] in
            switch property {
            case .position: [ViewInput(.x), ViewInput(.y)]
            case .size: [ViewInput(.width), ViewInput(.height)]
            default: [input(for: property)]
            }
        }
    }

    /// The inputs this view's patch shows: the ones chosen for it (or its type's usual
    /// set), and every one with a cable, including a whole `position` or `size`.
    public func shownInputs(chosen: [String]?, cabled: Set<String>) -> [ViewInput] {
        let chosen = Set(chosen ?? preset)
        var result: [ViewInput] = []
        for input in inputs where chosen.contains(input.id) || cabled.contains(input.id) {
            result.append(input)
        }
        let listed = Set(result.map(\.id))
        for id in cabled.sorted() where !listed.contains(id) {
            if let input = ViewInput(id: id) { result.append(input) }
        }
        return result
    }

    // MARK: Tree queries

    public func find(_ id: LayerID) -> Layer? {
        if self.id == id { return self }
        for child in children {
            if let found = child.find(id) { return found }
        }
        return nil
    }

    public func contains(_ id: LayerID) -> Bool { find(id) != nil }

    /// The chain of layers from this one down to `id`, inclusive. Empty when not found.
    public func path(to id: LayerID) -> [Layer] {
        if self.id == id { return [self] }
        for child in children {
            let rest = child.path(to: id)
            if !rest.isEmpty { return [self] + rest }
        }
        return []
    }

    public func parent(of id: LayerID) -> Layer? {
        let chain = path(to: id)
        return chain.count >= 2 ? chain[chain.count - 2] : nil
    }

    /// This layer and all descendants, depth first, parents before children.
    public var flattened: [Layer] {
        var all: [Layer] = []
        flatten(into: &all)
        return all
    }

    /// Appends this layer and its descendants as `flattened` lists them, into one array
    /// rather than an array a level.
    private func flatten(into all: inout [Layer]) {
        all.append(self)
        for child in children { child.flatten(into: &all) }
    }

    // MARK: Tree edits

    /// Applies `change` to the layer with `id`. Returns false when it does not exist.
    @discardableResult
    public mutating func update(_ id: LayerID, _ change: (inout Layer) -> Void) -> Bool {
        if self.id == id {
            change(&self)
            return true
        }
        for index in children.indices {
            if children[index].update(id, change) { return true }
        }
        return false
    }

    /// Removes and returns the descendant with `id`.
    @discardableResult
    public mutating func remove(_ id: LayerID) -> Layer? {
        if let index = children.firstIndex(where: { $0.id == id }) {
            return children.remove(at: index)
        }
        for index in children.indices {
            if let removed = children[index].remove(id) { return removed }
        }
        return nil
    }

    /// Inserts `layer` into the container `parentID` at `index` (nil appends, i.e. on top).
    @discardableResult
    public mutating func insert(_ layer: Layer, into parentID: LayerID, at index: Int? = nil) -> Bool {
        var inserted = false
        _ = update(parentID) { parent in
            guard parent.kind.canHaveChildren else { return }
            let position = min(max(index ?? parent.children.count, 0), parent.children.count)
            parent.children.insert(layer, at: position)
            inserted = true
        }
        return inserted
    }
}
