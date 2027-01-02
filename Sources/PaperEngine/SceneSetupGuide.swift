import PaperModel
import simd

/// Origami's Setup guide, from `DRView3DLayer.mm`: red, green and blue arrows along a
/// node's X, Y and Z with a white ball where they meet (`DRSetupGuideNode`). It stands at
/// the node's world position, turned as the node is in the world but never scaled by it
/// (`_applyNodeDescriptorTransforms` copies `simdWorldPosition` and `simdWorldOrientation`
/// onto a guide kept under the scene's root), and is sized every frame so that an arrow
/// reaches `screenLength` points at the node's depth (`_updateSetupGuideScaleForRenderTargetSize`).
/// Its materials are constant colors that neither read nor write depth, at rendering order
/// 20000 (20010 for the ball), so it shows over everything the scene draws. A group shows
/// one while its Setup input is on and it and every group above it are visible: Origami
/// gives a disabled layer, and everything under it, no descriptor and so no guide. Only
/// the renderer draws it; nothing picks it.
public enum SceneSetupGuide {
    /// kSetupGuideShaftLength and kSetupGuideHeadLength: their sum is the arrow's reach,
    /// which the screen length is divided by.
    public static let shaftLength: Float = 8
    public static let headLength: Float = 1.8
    public static var length: Float { shaftLength + headLength }
    /// kSetupGuideScreenLength, in points (the reference multiplies it by contentsScale and
    /// divides by the drawable's pixels).
    public static let screenLength: Float = 56

    /// One piece of the guide in the guide's own space, in a flat color given as sRGB
    /// components (`DRSetupGuideMaterial`, SCNLightingModelConstant).
    public struct Piece: Sendable {
        public let mesh: SceneMesh
        public let transform: simd_float4x4
        public let color: SIMD3<Float>
    }

    /// In the order they are drawn: each arrow's shaft (a cylinder of radius 0.15, 12
    /// sides) and head (a cone of radius 0.6, 16 sides) turned from +Y onto its axis, X, Y
    /// then Z as `DRSetupGuideNode` adds them at rendering order 20000, then the ball
    /// (radius 0.65) at 20010, which comes after every guide's arrows.
    public static let pieces: [Piece] = {
        let shaft = SceneMesh.cylinder(top: 0.5, around: 12)
        let head = SceneMesh.cylinder(top: 0, around: 16)
        let ball = SceneMesh.capsule(radius: 0.5, height: 1, around: 20, rings: 5)
        let arrows: [(simd_quatf, SIMD3<Float>)] = [
            (simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 0, 1)), SIMD3(1, 0.15, 0.15)),
            (simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), SIMD3(0.15, 1, 0.25)),
            (simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0)), SIMD3(0.15, 0.45, 1)),
        ]
        var pieces: [Piece] = []
        for (turn, color) in arrows {
            let arrow = simd_float4x4(turn)
            pieces.append(Piece(mesh: shaft, transform: arrow * SceneMath.translation(SIMD3(0, shaftLength / 2, 0))
                * SceneMath.scale(SIMD3(0.3, shaftLength, 0.3)), color: color))
            pieces.append(Piece(mesh: head, transform: arrow * SceneMath.translation(SIMD3(0, shaftLength + headLength / 2, 0))
                * SceneMath.scale(SIMD3(1.2, headLength, 1.2)), color: color))
        }
        pieces.append(Piece(mesh: ball, transform: SceneMath.scale(1.3), color: SIMD3(1, 1, 1)))
        return pieces
    }()

    /// Where one guide stands in the scene.
    public struct Placed: Sendable, Equatable {
        /// The group it belongs to.
        public let id: String
        public let position: SIMD3<Float>
        public let orientation: simd_quatf
        /// Units of the scene per unit of the guide.
        public let scale: Float

        /// From the guide's own space to the scene's.
        public var transform: simd_float4x4 {
            SceneMath.translation(position) * simd_float4x4(orientation) * SceneMath.scale(scale)
        }
    }

    /// The guides a scene shows in a view of `size` points, in the order of its objects,
    /// which is the order Origami's descriptors flatten into. `space` is the scene's, when
    /// the caller already has it.
    public static func guides(in scene: SceneUse, size: Size2, space: SceneSpace? = nil) -> [Placed] {
        guard scene.objects.contains(where: { $0.shape == .group && $0.value("setup").boolValue }) else { return [] }
        let space = space ?? SceneSpace(scene)
        var groups: [String: SceneObject] = [:]
        for object in scene.objects where object.shape == .group { groups[object.id] = object }
        var result: [Placed] = []
        for object in scene.objects where object.shape == .group && object.value("setup").boolValue {
            // SceneSpace's own visibility also drops a chain that scales to nothing, which
            // hides what it holds but not the guide, as a SceneKit node scaled to zero keeps
            // its guide: walk the groups' Visible inputs alone.
            var shown = object.value("visible").boolValue, seen: Set<String> = [object.id], parent = object.parentID
            while shown, let id = parent, let group = groups[id], seen.insert(id).inserted {
                shown = group.value("visible").boolValue
                parent = group.parentID
            }
            guard shown, let world = space[object.id]?.world else { continue }
            let position = SIMD3(world.columns.3.x, world.columns.3.y, world.columns.3.z)
            guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { continue }
            result.append(Placed(id: object.id, position: position, orientation: orientation(of: world),
                                 scale: scale(at: position, in: scene, size: size)))
        }
        return result
    }

    /// The turn of a world transform, as SceneKit reads `simdWorldOrientation`: each axis
    /// divided by its length, the quaternion of what that leaves. An axis scaled to nothing
    /// gives no turn. A mirrored transform is a turn and a reflection: the turn is what is
    /// left with its X axis reversed, as the import reads a mirrored placement.
    static func orientation(of world: simd_float4x4) -> simd_quatf {
        var axes = [world.columns.0, world.columns.1, world.columns.2].map { SIMD3($0.x, $0.y, $0.z) }
        let lengths = axes.map { simd_length($0) }
        guard lengths.allSatisfy({ $0.isFinite && $0 > 1e-12 }) else { return simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)) }
        if simd_dot(simd_cross(axes[0], axes[1]), axes[2]) < 0 { axes[0] = -axes[0] }
        let turn = simd_quaternion(simd_float3x3(axes[0] / lengths[0], axes[1] / lengths[1], axes[2] / lengths[2]))
        let length = simd_length(turn.vector)
        guard length.isFinite, length > 1e-6 else { return simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)) }
        return simd_quatf(vector: turn.vector / length)
    }

    /// Units of the scene per unit of the guide for a guide at `point`, so that its arrows
    /// reach `screenLength` points. In perspective the visible extent at the point's depth
    /// (never nearer than 0.001) across the view; in orthographic the camera's
    /// orthographicScale, as the reference reads it, which is half that extent, so there
    /// an arrow reaches half as far. Clamped to 0.0001…1,000,000 as the reference does.
    public static func scale(at point: SIMD3<Float>, in scene: SceneUse, size: Size2) -> Float {
        let height = Float(size.height)
        guard size.width > 0, height > 0, height.isFinite, size.width.isFinite else { return 1 }
        let projection = SceneMath.projection(of: scene, aspect: Float(size.width / size.height))
        // The vertical half extent at unit depth, or in the scene's units when orthographic.
        let half = 1 / projection[1].y
        let visible: Float
        if scene.value("cameraOrthographic").boolValue {
            visible = half
        } else {
            let depth = max(-(SceneMath.view(of: scene) * SIMD4(point, 1)).z, 0.001)
            visible = 2 * depth * half
        }
        let scale = visible * screenLength / (height * length)
        guard scale.isFinite else { return 1 }
        return min(max(scale, 0.0001), 1_000_000)
    }
}
