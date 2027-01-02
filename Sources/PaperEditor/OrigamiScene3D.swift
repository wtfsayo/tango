import Foundation
import ModelIO
import simd
import PaperModel
import PaperEngine

/// Origami's 3D Scene (builtin 14000, `builtin.layer.view3d`), 3D Model (14001,
/// `builtin.layer.model3d`) and 3D Group (14002, `builtin.layer.group3d`), from
/// `Engine/builtins/view_3d_layer.cpp` and the SceneKit renderer that draws them
/// (`Renderer/CoreAnimation/DRView3DLayer.mm`). The scene becomes a Tango scene view: its
/// 3D Models and 3D Groups become the scene's model and group objects, placed so that every
/// model lands where Origami's SceneKit node puts it, and its camera becomes Tango's orbit
/// camera looking from the same point in the same direction, rolled as Origami's is. Cables into a model's or a
/// group's inputs, and into the camera, drive the scene view's ports through ordinary patches.
///
/// Tango fits a model file into one unit (`SceneMesh.fitting`); Origami shows it at the
/// file's own size and origin. Every model object the import makes keeps its file's own
/// units (`SceneObject.fileUnits`), so whichever file it shows, the one it was imported with
/// or another chosen or cabled later, stands where SceneKit puts it.
nonisolated struct OrigamiScene3D {
    /// What the wiring pass needs of each 3D Scene's camera.
    struct View {
        var distance: Double
        /// The 2D layers found inside it, which Origami never draws.
        var hidden: [Layer] = []
    }

    /// Where the hierarchy is while it walks a 3D Scene: the scene, the Tango group the next
    /// object goes into, and what the Origami groups above it leave to apply.
    struct Context {
        var view: UInt64
        var parent: String?
        /// The product of the stored opacities, for the model's uncabled value.
        var opacity: Double
        /// The source group, even when its transform takes several Tango objects.
        var group: UInt64?
    }

    /// The scene objects one 3D Model or 3D Group became, by the inputs they take.
    struct Placed {
        var view: UInt64
        /// Takes Enable: the outermost object.
        var top: String
        /// Take Position, Rotation X, Rotation Y and Z, and Scale X, Y and Z.
        var position: String
        var pitch: String
        var turn: String
        var scale: String
        /// The model object, for a 3D Model.
        var model: String?
        var parentGroup: UInt64?
        var opacityFactor: Double
        var opacity: Double
        /// Whether a cable moves it, so its Position, Rotation and Scale are groups' inputs.
        var live: Bool
        /// Seconds of rigid motion in its file; zero when it has none or it wasn't read.
        var duration: Double
        /// With a cabled setup stage, the groups between the node and the model that take
        /// Orientation's pitch, its turn, Up Axis, and Offset with Scale Factor.
        var setupPitch: String? = nil
        var setupTurn: String? = nil
        var setupUp: String? = nil
        var setupOffset: String? = nil
        /// The group that stands where the SceneKit node does, moved, turned and scaled but
        /// without the setup stage: Setup shows its guide (`SceneSetupGuide`).
        var guide: String
    }

    var views: [UInt64: View] = [:]
    var placed: [UInt64: Placed] = [:]
    var order: [UInt64] = []
    var stack: [Context] = []
    /// What each 3D Model holder patch (`builtin.model3d`) holds: an asset name.
    var holders: [UInt64: String] = [:]
    /// Each carried file's timeline, read once however many models show it.
    var motions: [String: OrigamiModelMotion] = [:]
    var unreadable: Set<String> = []
}

/// A model file's rigid timeline, as `SceneModels` samples it.
nonisolated struct OrigamiModelMotion: Equatable {
    var duration: Double
    var unsupportedMotion = false

    /// The extensions `SceneModels` reads.
    static let readable: Set<String> = ["usdz", "usd", "usda", "usdc", "obj"]

    /// Reads a model's timeline the way `SceneModels.load` samples it: seconds of rigid
    /// motion when any mesh's global transform moves, nil when there are no meshes to read.
    static func measure(_ data: Data, fileExtension: String) -> OrigamiModelMotion? {
        let ext = fileExtension.lowercased()
        guard readable.contains(ext), !data.isEmpty, data.count <= 256 * 1024 * 1024,
              MDLAsset.canImportFileExtension(ext) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-origami-model-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("model.\(ext)")
        guard (try? data.write(to: url)) != nil else { return nil }
        let asset = MDLAsset(url: url, vertexDescriptor: nil, bufferAllocator: nil)
        let meshes = (asset.childObjects(of: MDLMesh.self) as? [MDLMesh]) ?? []
        // What `SceneModels` draws: a mesh with points and triangles.
        guard meshes.contains(where: { mesh in
            mesh.vertexCount > 0 && (mesh.submeshes ?? []).contains { ($0 as? MDLSubmesh)?.geometryType == .triangles }
        }) else { return nil }
        // A USD time range alone doesn't mean there's a rigid track. In particular,
        // a skeletal animation need not move any mesh's global transform.
        let duration = asset.endTime - asset.startTime
        let intervals = SceneTrack.intervals(duration: duration, meshCount: meshes.count)
        let moves = intervals > 0 && meshes.contains { mesh in
            let rest = MDLTransform.globalTransform(with: mesh, atTime: asset.startTime)
            return (1...intervals).contains { index in
                let time = asset.startTime + duration * (Double(index) / Double(intervals))
                let pose = MDLTransform.globalTransform(with: mesh, atTime: time)
                let determinant = pose.determinant
                return determinant.isFinite && determinant != 0 && pose != rest
            }
        }
        return OrigamiModelMotion(duration: moves ? duration : 0, unsupportedMotion: duration > 0 && !moves)
    }
}

/// The transforms of `DRView3DLayer.mm`, in SceneKit's Y-up space, which is also Tango's.
nonisolated enum OrigamiScene3DMath {
    static let axisX = SIMD3<Double>(1, 0, 0), axisY = SIMD3<Double>(0, 1, 0), axisZ = SIMD3<Double>(0, 0, 1)

    static func turn(_ degrees: Double, _ axis: SIMD3<Double>) -> simd_double4x4 {
        simd_double4x4(simd_quatd(angle: degrees * .pi / 180, axis: axis))
    }

    static func move(_ by: SIMD3<Double>) -> simd_double4x4 {
        var matrix = matrix_identity_double4x4
        matrix.columns.3 = SIMD4(by, 1)
        return matrix
    }

    static func stretch(_ by: SIMD3<Double>) -> simd_double4x4 { simd_double4x4(diagonal: SIMD4(by, 1)) }

    /// DRQuaternionForRotation: pitch, yaw, roll composed X·Y·Z; Origami is Y-down, so the
    /// reflection negates pitch and roll, not yaw.
    static func rotation(_ degrees: SIMD3<Double>) -> simd_double4x4 {
        turn(-degrees.x, axisX) * turn(degrees.y, axisY) * turn(-degrees.z, axisZ)
    }

    /// DRQuaternionForModelOriginOrientation, indexed {+X, -X, +Y, -Y, +Z, -Z}, as degrees
    /// round X and round Z, of which at most one turns; anything else is +Y, no turn.
    static func upAxisTurn(_ index: Int) -> (x: Double, z: Double) {
        switch index {
        case 0: (0, 90)
        case 1: (0, -90)
        case 3: (0, 180)
        case 4: (-90, 0)
        case 5: (90, 0)
        default: (0, 0)
        }
    }

    static func upAxis(_ index: Int) -> simd_double4x4 {
        let degrees = upAxisTurn(index)
        return turn(degrees.x, axisX) * turn(degrees.z, axisZ)
    }

    /// DRApplyNodeDescriptorToNode: Position with Y negated, Rotation, per-axis Scale.
    static func node(position: SIMD3<Double>, rotation degrees: SIMD3<Double>, scale: SIMD3<Double>) -> simd_double4x4 {
        move(SIMD3(position.x, -position.y, position.z)) * rotation(degrees) * stretch(scale)
    }

    /// DRApplyModelDescriptorToNode's contents node: turned (Orientation after Up Axis),
    /// moved by Offset (Y negated) and scaled by Scale Factor.
    static func contents(offset: SIMD3<Double>, orientation: SIMD3<Double>, scaleFactor: Double, upAxis index: Int) -> simd_double4x4 {
        rotation(orientation) * upAxis(index) * move(SIMD3(offset.x, -offset.y, offset.z)) * stretch(SIMD3(repeating: scaleFactor))
    }

    /// A placement as Tango's scene objects take it (`SceneMath.placement`): moved, turned
    /// round Y, X then Z (so R = Ry·Rx·Rz), scaled along each axis, a negative scale
    /// mirroring as the objects the import makes do (`SceneObject.mirrors`). `exact` is
    /// false when the matrix skews, which no such placement can.
    struct Placement: Equatable {
        var position: SIMD3<Double>
        var rotation: SIMD3<Double>
        var scale: SIMD3<Double>
        var exact: Bool
    }

    static func isUniform(_ scale: SIMD3<Double>) -> Bool {
        let top = max(scale.x, scale.y, scale.z), bottom = min(scale.x, scale.y, scale.z)
        return top - bottom <= 1e-9 * max(1, abs(top))
    }

    /// `signs` says which axes a mirror is expected on, the signs of the Scale (and Scale
    /// Factor) that made `m`, so the turn read back is the node's own; any mirror left over
    /// goes on X.
    static func placement(_ m: simd_double4x4, signs: SIMD3<Double> = .one) -> Placement {
        var columns = [m.columns.0, m.columns.1, m.columns.2].map { SIMD3($0.x, $0.y, $0.z) }
        var flipped = (0..<3).map { signs[$0] < 0 }
        for axis in 0..<3 where flipped[axis] { columns[axis] = -columns[axis] }
        if simd_dot(simd_cross(columns[0], columns[1]), columns[2]) < 0 {
            columns[0] = -columns[0]
            flipped[0].toggle()
        }
        let scale = columns.map { simd_length($0) }
        let axes = (0..<3).map { scale[$0] > 1e-12 ? columns[$0] / scale[$0] : SIMD3<Double>.zero }
        // A collapsed axis (scale 0) leaves its direction free: any right-handed frame will do.
        let x = simd_length(axes[0]) > 0.5 ? axes[0] : axisX
        var y = axes[1] - simd_dot(axes[1], x) * x
        if simd_length(y) < 1e-9 { y = simd_cross(axes[2], x) }
        if simd_length(y) < 1e-9 { y = simd_cross(abs(x.z) < 0.9 ? axisZ : axisX, x) }
        y = simd_normalize(y)
        let z = simd_cross(x, y)
        let skewed = abs(simd_dot(axes[0], axes[1])) > 1e-6 || abs(simd_dot(axes[0], axes[2])) > 1e-6
            || abs(simd_dot(axes[1], axes[2])) > 1e-6
        // R = Ry(a)·Rx(b)·Rz(c): row 1 is (cb·sc, cb·cc, -sb), column 2 is (sa·cb, -sb, ca·cb).
        let sb = min(1, max(-1, -z.y))
        let b = asin(sb), a: Double, c: Double
        if (1 - sb * sb).squareRoot() > 1e-9 {
            a = atan2(z.x, z.z)
            c = atan2(x.y, y.y)
        } else {
            a = atan2(sb * y.x, x.x)
            c = 0
        }
        let degrees = SIMD3(b, a, c) * (180 / .pi)
        let signed = (0..<3).map { flipped[$0] ? -scale[$0] : scale[$0] }
        return Placement(position: clean(SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)), rotation: clean(degrees),
                         scale: clean(SIMD3(signed[0], signed[1], signed[2])), exact: !skewed)
    }

    /// The signs of a Scale, for `placement(_:signs:)`.
    static func signs(_ scale: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(scale.x < 0 ? -1 : 1, scale.y < 0 ? -1 : 1, scale.z < 0 ? -1 : 1)
    }

    /// Rounding left by the matrix products, so a value Origami leaves at zero stays unstored.
    static func clean(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(clean(v.x), clean(v.y), clean(v.z)) }

    static func clean(_ value: Double) -> Double {
        abs(value) < 1e-9 ? 0 : (value * 1e9).rounded() / 1e9
    }

    /// Tango's orbit camera for Origami's free camera: the target is the point `distance`
    /// ahead along the view, so Tango's eye stands where Origami's does, and Camera Roll
    /// turns its level right onto Origami's. Origami's camera angles are raw SceneKit space
    /// (DRQuaternionForCameraRotation: X·Y·Z, not negated).
    struct Camera {
        var values: [String: Value]
        var distance: Double
        var pitchClamped: Bool
        var fieldClamped: Bool
    }

    static func cameraQuaternion(_ degrees: SIMD3<Double>) -> simd_quatd {
        simd_quatd(angle: degrees.x * .pi / 180, axis: axisX) * simd_quatd(angle: degrees.y * .pi / 180, axis: axisY)
            * simd_quatd(angle: degrees.z * .pi / 180, axis: axisZ)
    }

    static func camera(position: SIMD3<Double>, rotation: SIMD3<Double>, fieldOfView: Double,
                       orthographic: Bool, size: Size2, liveProjection: Bool) -> Camera {
        let q = cameraQuaternion(rotation)
        let forward = q.act(SIMD3(0, 0, -1)), right = q.act(axisX)
        let along = simd_dot(-position, forward), reach = simd_length(position)
        var distance = min(max(along > 0.05 ? along : reach > 0.05 ? reach : 100, 0.05), 1000)
        let long = max(size.width, size.height), short = min(size.width, size.height)
        let ratio = long > 0 && short > 0 && long.isFinite ? short / long : 1
        var field: Double
        var fieldClamped = false
        if liveProjection {
            // Keep the source units on the editable port until both mode and aspect are known.
            field = fieldOfView
        } else if orthographic {
            // SceneKit's orthographicScale is half the visible extent along the projection
            // direction, the longer side; Tango's half extent is tan(field/2)·distance across
            // the shorter side.
            let half = max(fieldOfView.isFinite ? fieldOfView : 60, 0.001) * ratio
            field = 2 * atan(half / distance) * 180 / .pi
            if field < 5 || field > 150 {
                let wanted = min(max(field, 5), 150)
                distance = min(max(half / tan(wanted * .pi / 360), 0.05), 1000)
                field = min(max(2 * atan(half / distance) * 180 / .pi, 5), 150)
                fieldClamped = abs(2 * atan(half / distance) * 180 / .pi - field) > 1e-6
            }
        } else {
            let angle = min(max(fieldOfView.isFinite ? fieldOfView : 60, 1), 179)
            field = 2 * atan(tan(angle * .pi / 360) * ratio) * 180 / .pi
            if field < 5 || field > 150 {
                fieldClamped = true
                field = min(max(field, 5), 150)
            }
        }
        let target = position + forward * distance
        let horizontal = (forward.x * forward.x + forward.z * forward.z).squareRoot()
        let yaw = horizontal > 1e-9 ? atan2(-forward.x, -forward.z) : atan2(-right.z, right.x)
        let pitch = asin(min(1, max(-1, -forward.y))) * 180 / .pi
        // SceneMath.cameraBasis: the level right turns toward the level up by the roll.
        let level = SIMD3(cos(yaw), 0, -sin(yaw)), up = q.act(axisY)
        let roll = atan2(-simd_dot(level, up), simd_dot(level, right)) * 180 / .pi
        var values: [String: Value] = [
            "cameraYaw": .number(clean(yaw * 180 / .pi)), "cameraPitch": .number(clean(pitch)),
            "cameraDistance": .number(clean(distance)),
            "cameraTargetX": .number(clean(target.x)), "cameraTargetY": .number(clean(target.y)),
            "cameraTargetZ": .number(clean(target.z)),
            "fieldOfView": .number(liveProjection ? field : clean(field)), "cameraOrthographic": .bool(orthographic),
            // Origami adds no light of its own: the environment is the only light.
            "lightIntensity": .number(0),
        ]
        if clean(roll) != 0 { values["cameraRoll"] = .number(clean(roll)) }
        return Camera(values: values, distance: distance,
                      pitchClamped: !orthographic && abs(pitch) > 89, fieldClamped: fieldClamped)
    }
}

nonisolated extension OrigamiGraph.SourcePort {
    /// The 3D Scene's Camera, Image Based Lighting and Clipping ports (LayerPorts 14201–14214),
    /// which act inside the scene, not on the view.
    var isScene3DSpecific: Bool { OrigamiGraph.view3DSceneTags.contains(tag) }
}

nonisolated extension OrigamiGraph {
    static let view3DBuiltin: UInt64 = 14000
    static let model3DBuiltin: UInt64 = 14001
    static let group3DBuiltin: UInt64 = 14002
    static let view3DSceneTags: Set<UInt64> = [14201, 14202, 14203, 14204, 14209, 14210, 14211, 14212, 14213, 14214]

    /// LayerPorts (layer_ports.h) the 3D layers read.
    private enum Tag {
        static let enable: UInt64 = 1, position: UInt64 = 2, rotation: UInt64 = 4, opacity: UInt64 = 7, scale: UInt64 = 13
        static let play: UInt64 = 141, scrub: UInt64 = 142, scrubTime: UInt64 = 143, rate: UInt64 = 144, loop: UInt64 = 145
        static let lighting: UInt64 = 14201, image: UInt64 = 14202, intensity: UInt64 = 14203, background: UInt64 = 14204
        static let fieldOfView: UInt64 = 14209, near: UInt64 = 14210, far: UInt64 = 14211, projection: UInt64 = 14212
        static let cameraPosition: UInt64 = 14213, cameraRotation: UInt64 = 14214
        static let offset: UInt64 = 14254, orientation: UInt64 = 14255, scaleFactor: UInt64 = 14256, upAxis: UInt64 = 14257
        static let setup: UInt64 = 14258, animation: UInt64 = 14259, model: UInt64 = 15086
    }

    func isModel3D(_ source: SourcePatch) -> Bool {
        source.builtin == Self.model3DBuiltin || (source.builtin == 0 && source.prototype == "builtin.layer.model3d")
    }

    func isScene3DNode(_ source: SourcePatch) -> Bool {
        isModel3D(source) || source.builtin == Self.group3DBuiltin || (source.builtin == 0 && source.prototype == "builtin.layer.group3d")
    }

    /// The hidden Splitter an Origami model file is dragged in as (DEBuiltinLibrary.mm, _builtinModel3DMain).
    func isModel3DHolder(_ source: SourcePatch) -> Bool { source.prototype == "builtin.model3d" }

    func handlesScene3D(_ source: SourcePatch) -> Bool { isScene3DNode(source) || isModel3DHolder(source) }

    private func scene3DName(_ source: SourcePatch) -> String {
        if !source.name.isEmpty { return source.name }
        return isModel3D(source) ? "3D Model" : source.builtin == Self.view3DBuiltin ? "3D Scene" : "3D Group"
    }

    private func scene3DPort(_ source: SourcePatch, _ tag: UInt64) -> SourcePort? { source.inputs.first { $0.tag == tag } }

    private func scene3DCabled(_ id: UInt64) -> Set<UInt64> { Set(connections.lazy.filter { $0.2 == id }.map { $0.3 }) }

    private func scene3DLiteral(_ port: SourcePort?) -> Value? { port.flatMap { values[$0.id] ?? $0.defaultValue } }

    private func scene3DNumber(_ port: SourcePort?, _ fallback: Double) -> Double {
        guard let number = scene3DLiteral(port)?.coerced(to: .number)?.numberValue, number.isFinite else { return fallback }
        return number
    }

    private func scene3DBool(_ port: SourcePort?, _ fallback: Bool) -> Bool {
        scene3DLiteral(port)?.coerced(to: .bool)?.boolValue ?? fallback
    }

    /// A VEC3 literal: the FloatVec3F a value table stores inline (ValueF field 3), else a
    /// value the import already holds.
    func scene3DVector(_ port: SourcePort?) throws -> SIMD3<Double>? {
        guard let port else { return nil }
        if let raw = valueTables[port.id] ?? port.defaultTable, try buffer.scalar(raw, 0, 1) == 2 {
            guard let vector = try buffer.field(raw, 3) else { return .zero }
            return SIMD3(try buffer.double(vector), try buffer.double(vector + 8), try buffer.double(vector + 16))
        }
        switch values[port.id] ?? port.defaultValue {
        case let .array(items)? where items.count >= 3:
            return SIMD3(items[0].numberValue, items[1].numberValue, items[2].numberValue)
        case let .point(point)?: return SIMD3(point.x, point.y, 0)
        default: return nil
        }
    }

    /// A MODEL_3D literal (Value::Model3D, its ID in ValueF.intVal): "" for none, nil for an
    /// ID the archive has no file for.
    func scene3DModelName(_ port: SourcePort?) throws -> String? {
        guard let port else { return "" }
        if let raw = valueTables[port.id] ?? port.defaultTable {
            let type = try buffer.scalar(raw, 0, 1)
            guard type == 29 || type == 6 else { return "" }
            let id = try buffer.scalar(raw, 7, 8)
            return id == 0 ? "" : resourceNames[id]
        }
        if case let .text(name)? = values[port.id] ?? port.defaultValue { return name }
        return ""
    }

    // MARK: Preparing

    /// Model holders become text Values naming their asset; each 3D Scene view gets its scene,
    /// camera and light before the hierarchy adds its objects.
    mutating func prepareScene3D() throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if isModel3DHolder(source) {
                let name = try scene3DModelName(source.inputs.first) ?? ""
                scene3D.holders[id] = name
                let node = PatchNode(kind: "value", position: source.position ?? .zero,
                                     name: source.name.isEmpty ? nil : source.name,
                                     inputs: ["value": .text(name)], valueType: .text)
                var mapped: [UInt64: String] = [:]
                if let input = source.inputs.first { mapped[input.id] = "value" }
                if let output = source.outputs.first { mapped[output.id] = "value" }
                ports[id] = mapped
                nodes[id] = node
                continue
            }
            guard source.builtin == Self.view3DBuiltin, var layer = layers[id] else { continue }
            let name = layer.name
            let cabled = scene3DCabled(id)
            func port(_ tag: UInt64) -> SourcePort? { scene3DPort(source, tag) }
            var position = try scene3DVector(port(Tag.cameraPosition)) ?? SIMD3(0, 0, 100)
            var rotation = try scene3DVector(port(Tag.cameraRotation)) ?? .zero
            // DRView3DLayer: a non-finite camera value falls back to its default.
            position = SIMD3(position.x.isFinite ? position.x : 0, position.y.isFinite ? position.y : 0, position.z.isFinite ? position.z : 100)
            rotation = SIMD3(rotation.x.isFinite ? rotation.x : 0, rotation.y.isFinite ? rotation.y : 0, rotation.z.isFinite ? rotation.z : 0)
            let projection = scene3DNumber(port(Tag.projection), 0)
            let orthographic = min(max(projection.rounded(.towardZero), 0), 1) == 1
            func isCabled(_ tag: UInt64) -> Bool { port(tag).map { cabled.contains($0.id) } ?? false }
            let liveProjection = isCabled(Tag.fieldOfView) || isCabled(Tag.projection)
            let size = layer.value(.size).sizeValue
            if !liveProjection && !(size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite) {
                warnings.append("“\(name)” has no fixed size, so its field of view was converted for a square view.")
            }
            let camera = OrigamiScene3DMath.camera(position: position, rotation: rotation,
                                                   fieldOfView: scene3DNumber(port(Tag.fieldOfView), 60),
                                                   orthographic: orthographic, size: size, liveProjection: liveProjection)
            if camera.pitchClamped {
                warnings.append("The camera of 3D Scene “\(name)” looks straight up or down; Tango tilts a perspective camera at most 89°.")
            }
            if camera.fieldClamped {
                warnings.append("The field of view of 3D Scene “\(name)” is outside what Tango shows (5°–150°) and was clamped.")
            }
            var values = camera.values
            let lighting = scene3DBool(port(Tag.lighting), true)
            let intensity = min(max(scene3DNumber(port(Tag.intensity), 1), 0), 100_000)
            values["environmentIntensity"] = .number(lighting ? intensity : 0)
            values["backdrop"] = .bool(lighting && scene3DBool(port(Tag.background), false))
            if case let .text(image)? = scene3DLiteral(port(Tag.image)), !image.isEmpty {
                // Keep the stored image underneath a cable, just like any other view input.
                values["environment"] = .text(image)
            }
            // Clipping (view_3d_layer.cpp, both 0.0): DRView3DLayer's zNear and zFar, which
            // Camera Near and Camera Far read the same way (`SceneMath.clipRange`). Tango's eye
            // stands where Origami's does, so the same distances along the view clip the same
            // things; a non-finite literal is 0, as DRFiniteOrDefault reads it.
            for (tag, input) in [(Tag.near, "cameraNear"), (Tag.far, "cameraFar")] {
                let distance = scene3DNumber(port(tag), 0)
                if distance != 0 { values[input] = .number(distance) }
            }
            layer.scene = SceneUse(objects: [], values: values)
            if liveProjection { layer.scene?.longSideProjection = true }
            layers[id] = layer
            scene3D.views[id] = OrigamiScene3D.View(distance: camera.distance)
        }
    }

    // MARK: Hierarchy

    /// Keeps 2D layers Origami doesn't draw, hidden, so nothing the file holds is lost.
    private mutating func scene3DHidden(_ children: [Layer], name: String, warning: String) -> [Layer] {
        guard !children.isEmpty else { return [] }
        warnings.append(warning)
        var holder = Layer(name: "\(name) hidden layers", kind: .view)
        holder.set(.visible, .bool(false))
        holder.children = children
        return [holder]
    }

    /// The layers under a 3D Scene: its 3D Models and 3D Groups become the scene's objects
    /// while the walk is inside it; the 2D layers it only holds are kept hidden. nil for any
    /// other layer.
    mutating func scene3DContents(_ table: Int, id: UInt64, depth: Int, ids: [UInt64: UInt64]?) throws -> [Layer]? {
        guard patches[id]?.builtin == Self.view3DBuiltin, scene3D.views[id] != nil, layers[id]?.scene != nil else { return nil }
        scene3D.stack.append(OrigamiScene3D.Context(view: id, parent: nil, opacity: 1))
        let flat: [Layer]
        do {
            flat = try hierarchyChildren(table, depth: depth, ids: ids)
        } catch {
            scene3D.stack.removeLast()
            throw error
        }
        scene3D.stack.removeLast()
        let hidden = flat + (scene3D.views[id]?.hidden ?? [])
        scene3D.views[id]?.hidden = []
        let name = layers[id]?.name ?? ""
        return scene3DHidden(hidden, name: name,
                             warning: "Layers inside the 3D Scene “\(name)” were kept hidden. A 3D Scene draws only 3D Models and 3D Groups.")
    }

    /// A 3D Model or 3D Group in the layer hierarchy: an object of the scene it is in, or,
    /// outside one, nothing, as Origami draws it. nil for any other layer.
    mutating func scene3DHierarchy(_ table: Int, id: UInt64, depth: Int, ids: [UInt64: UInt64]?) throws -> [Layer]? {
        guard let source = patches[id], isScene3DNode(source) else { return nil }
        let name = scene3DName(source)
        let masked = try hierarchyChildren(table, depth: depth + 1, ids: ids, masked: true)
        guard let context = scene3D.stack.last else {
            warnings.append("“\(name)” is not inside a 3D Scene. Origami draws nothing for it there, so it was left out.")
            let inner = try hierarchyChildren(table, depth: depth + 1, ids: ids)
            return scene3DHidden(inner + masked, name: name,
                                 warning: "Layers inside “\(name)” were kept hidden. Origami doesn’t draw them outside a 3D Scene.")
        }
        let inner = try placeScene3DNode(source, id: id, context: context)
        let saved = scene3D.stack
        // A 3D Model holds no layers; anything under one is outside the scene's objects.
        if isModel3D(source) { scene3D.stack = [] } else { scene3D.stack.append(inner) }
        let children: [Layer]
        do {
            children = try hierarchyChildren(table, depth: depth + 1, ids: ids)
        } catch {
            scene3D.stack = saved
            throw error
        }
        scene3D.stack = saved
        scene3D.views[context.view]?.hidden += children + masked
        return []
    }

    // A suffix would be another base-36 digit: model 3's contents could capture object 120.
    private func scene3DID(_ id: UInt64, _ role: String = "o") -> String { role + String(id, radix: 36) }

    private static func store(_ values: inout [String: Value], _ key: String, _ value: Double, _ standard: Double) {
        if abs(value - standard) > 1e-9 { values[key] = .number(value) }
    }

    private static func storeTurn(_ values: inout [String: Value], _ degrees: SIMD3<Double>) {
        store(&values, "rotationX", degrees.x, 0)
        store(&values, "rotationY", degrees.y, 0)
        store(&values, "rotationZ", degrees.z, 0)
    }

    private static func storeMove(_ values: inout [String: Value], _ position: SIMD3<Double>) {
        store(&values, "x", position.x, 0)
        store(&values, "y", position.y, 0)
        store(&values, "z", position.z, 0)
    }

    /// A uniform scale under Scale, as Tango's own objects keep it; any other per axis,
    /// negative where it mirrors.
    private static func storeScale(_ values: inout [String: Value], _ scale: SIMD3<Double>) {
        if OrigamiScene3DMath.isUniform(scale) {
            store(&values, "scale", scale.x, 1)
        } else {
            store(&values, "scaleX", scale.x, 1)
            store(&values, "scaleY", scale.y, 1)
            store(&values, "scaleZ", scale.z, 1)
        }
    }

    /// A model object's placement.
    private mutating func modelValues(_ placement: OrigamiScene3DMath.Placement, name: String) -> [String: Value] {
        var values: [String: Value] = [:]
        Self.storeMove(&values, placement.position)
        Self.storeTurn(&values, placement.rotation)
        Self.storeScale(&values, placement.scale)
        if simd_reduce_max(simd_abs(placement.scale)) > 10_000 {
            warnings.append("“\(name)” is scaled past what a Tango scene object holds (10,000) and shows smaller.")
        }
        if !placement.exact {
            warnings.append("“\(name)” combines a non-uniform scale with a turn that a Tango scene object can’t skew; its shape was approximated.")
        }
        return values
    }

    /// The file a model shows and its timeline. Its size and origin need no reading: the
    /// object keeps whichever file's own units.
    private mutating func modelFile(_ source: SourcePatch, id: UInt64, name: String, cabled: Set<UInt64>)
        throws -> (asset: String?, motion: OrigamiModelMotion?)
    {
        let port = scene3DPort(source, Tag.model)
        var asset: String?
        if let port, cabled.contains(port.id) {
            // Another patch's file arrives at run time; only a holder's is known now.
            let sources = connections.filter { $0.2 == id && $0.3 == port.id }.map { $0.0 }
            guard let holder = sources.first, let held = scene3D.holders[holder] else { return (nil, nil) }
            asset = held
        } else {
            asset = try scene3DModelName(port)
            if asset == nil { warnings.append("The model file of “\(name)” is not in the archive.") }
        }
        guard let asset, !asset.isEmpty else { return (nil, nil) }
        let ext = (asset as NSString).pathExtension.lowercased()
        if ext == "dae" {
            warnings.append("“\(name)” uses a Collada (.dae) model, which Tango’s scenes can’t draw. Convert it to USDZ and choose it in the Inspector.")
            return (asset, nil)
        }
        if let known = scene3D.motions[asset] { return (asset, known) }
        if !scene3D.unreadable.contains(asset), let data = assets[asset],
           let motion = OrigamiModelMotion.measure(data, fileExtension: ext) {
            scene3D.motions[asset] = motion
            return (asset, motion)
        }
        scene3D.unreadable.insert(asset)
        warnings.append("The model of “\(name)” couldn’t be read here, so nothing of it may show.")
        return (asset, nil)
    }

    /// Adds the objects one 3D Model or 3D Group becomes to its scene and returns where its
    /// children go. Literal transforms fold into one object each, or a group and its contents
    /// when an uneven Scale holds a file turned off its axes; a cabled Position, Rotation or
    /// Scale keeps Origami's order with groups whose inputs the cables drive, each axis of
    /// Scale on its own.
    private mutating func placeScene3DNode(_ source: SourcePatch, id: UInt64, context: OrigamiScene3D.Context) throws -> OrigamiScene3D.Context {
        typealias M = OrigamiScene3DMath
        let name = scene3DName(source)
        let cabled = scene3DCabled(id)
        func port(_ tag: UInt64) -> SourcePort? { scene3DPort(source, tag) }
        func isCabled(_ tag: UInt64) -> Bool { port(tag).map { cabled.contains($0.id) } ?? false }
        let model = isModel3D(source)

        // DRApplyNodeDescriptorToNode: non-finite Position and Rotation are 0, Scale 1; the
        // Scale port's Auto (-10000) on Y and Z follows X.
        func finite(_ v: SIMD3<Double>?, _ fallback: Double) -> SIMD3<Double> {
            let v = v ?? SIMD3(repeating: fallback)
            return SIMD3(v.x.isFinite ? v.x : fallback, v.y.isFinite ? v.y : fallback, v.z.isFinite ? v.z : fallback)
        }
        let position = try finite(scene3DVector(port(Tag.position)), 0)
        let rotation = try finite(scene3DVector(port(Tag.rotation)), 0)
        var scale = try finite(scene3DVector(port(Tag.scale)), 1)
        if scale.y == -10_000 { scale.y = scale.x }
        if scale.z == -10_000 { scale.z = scale.x }
        let opacity = min(max(scene3DNumber(port(Tag.opacity), 1), 0), 1)
        let enabled = scene3DBool(port(Tag.enable), true)
        let setupOn = scene3DBool(port(Tag.setup), false)
        // The guide stands at the node, so a model that shows or may show one keeps its
        // node as a group of its own, with the file's contents inside.
        let setupWanted = setupOn || isCabled(Tag.setup)

        var contents = matrix_identity_double4x4
        var asset: String?
        var duration = 0.0
        // DRApplyModelDescriptorToNode reapplies the setup stage on every update, so a
        // cabled Offset, Orientation, Scale Factor or Up Axis keeps it as groups it drives.
        let setupLive = model && [Tag.offset, Tag.orientation, Tag.scaleFactor, Tag.upAxis].contains(where: isCabled)
        var offset = SIMD3<Double>.zero, orientation = SIMD3<Double>.zero, factor = 1.0, up = 2
        if model {
            offset = try finite(scene3DVector(port(Tag.offset)), 0)
            orientation = try finite(scene3DVector(port(Tag.orientation)), 0)
            factor = scene3DNumber(port(Tag.scaleFactor), 1)
            // floatToInteger, as the engine stores the layer's Integer.
            up = OrigamiAnimation.integer(scene3DNumber(port(Tag.upAxis), 2))
            contents = M.contents(offset: offset, orientation: orientation, scaleFactor: factor, upAxis: up)
            let file = try modelFile(source, id: id, name: name, cabled: cabled)
            asset = file.asset
            if let motion = file.motion {
                duration = motion.duration
                if motion.unsupportedMotion {
                    warnings.append("“\(name)” has a timeline but no rigid motion Tango can sample. Tango doesn’t animate bones or deform meshes.")
                }
            }
            if scene3DNumber(port(Tag.animation), 0) != 0 || isCabled(Tag.animation) {
                warnings.append("“\(name)” plays its file’s whole timeline; Tango doesn’t pick animation clips by Animation Index.")
            }
        }

        // DRApplyNodeDescriptorToNode and DRApplyModelDescriptorToNode keep the sign of
        // Scale and Scale Factor: a negative one mirrors.
        let scaleSigns = M.signs(scale), factorSigns = M.signs(SIMD3(repeating: factor))
        let view = context.view
        let live = isCabled(Tag.position) || isCabled(Tag.rotation) || isCabled(Tag.scale)
        let base = scene3DID(id)
        var objects: [SceneObject] = []
        var record = OrigamiScene3D.Placed(view: view, top: base, position: base, pitch: base, turn: base, scale: base,
                                           model: nil, parentGroup: context.group, opacityFactor: context.opacity,
                                           opacity: opacity, live: live, duration: duration, guide: base)
        var next = OrigamiScene3D.Context(view: view, parent: base, opacity: context.opacity * opacity, group: id)

        /// The model object, in its file's own units whichever file it shows.
        func contentsObject(_ objectID: String, named label: String, parent: String?, _ values: [String: Value]) -> SceneObject {
            SceneObject(id: objectID, name: label, shape: .model, model: asset, parentID: parent, values: values, fileUnits: true)
        }

        /// The setup stage under the node's innermost object: a group for each part a cable
        /// drives, literals folded into their neighbours, then the model in the file's units.
        func setupStage(under node: String) {
            var parent = node
            func group(_ suffix: String, _ label: String, _ values: [String: Value]) -> String {
                let groupID = scene3DID(id, suffix)
                objects.append(SceneObject(id: groupID, name: "\(name) \(label)", shape: .group, parentID: parent, values: values))
                parent = groupID
                return groupID
            }
            func turned(_ matrix: simd_double4x4) -> [String: Value]? {
                var values: [String: Value] = [:]
                Self.storeTurn(&values, M.placement(matrix).rotation)
                return values.isEmpty ? nil : values
            }
            let upTurn = M.upAxisTurn(up)
            var upValues: [String: Value] = [:]
            Self.store(&upValues, "rotationX", upTurn.x, 0)
            Self.store(&upValues, "rotationZ", upTurn.z, 0)
            if isCabled(Tag.orientation) {
                var pitch: [String: Value] = [:], turn: [String: Value] = [:]
                Self.store(&pitch, "rotationX", -orientation.x, 0)
                Self.store(&turn, "rotationY", orientation.y, 0)
                Self.store(&turn, "rotationZ", -orientation.z, 0)
                record.setupPitch = group("r", "Orientation", pitch)
                record.setupTurn = group("q", "Orientation Turn", turn)
                if isCabled(Tag.upAxis) || !upValues.isEmpty { record.setupUp = group("u", "Up Axis", upValues) }
            } else if isCabled(Tag.upAxis) {
                if let values = turned(M.rotation(orientation)) { _ = group("r", "Orientation", values) }
                record.setupUp = group("u", "Up Axis", upValues)
            } else if let values = turned(M.rotation(orientation) * M.upAxis(up)) {
                _ = group("r", "Orientation", values)
            }
            let flipped = SIMD3(offset.x, -offset.y, offset.z)
            var file = matrix_identity_double4x4
            if isCabled(Tag.offset) || isCabled(Tag.scaleFactor) {
                var values: [String: Value] = [:]
                Self.storeMove(&values, flipped)
                Self.store(&values, "scale", factor, 1)
                record.setupOffset = group("f", "Offset", values)
            } else {
                file = M.move(flipped) * M.stretch(SIMD3(repeating: factor))
            }
            let contentsID = scene3DID(id, "c")
            var values = modelValues(M.placement(file, signs: factorSigns), name: name)
            Self.store(&values, "opacity", context.opacity * opacity, 1)
            objects.append(contentsObject(contentsID, named: "\(name) Contents", parent: parent, values))
            record.model = contentsID
        }

        if !live && setupLive {
            // The node alone, as SceneKit holds it; the setup stage goes inside.
            let holder = M.placement(M.node(position: position, rotation: rotation, scale: scale), signs: scaleSigns)
            var values: [String: Value] = [:]
            Self.storeMove(&values, holder.position)
            Self.storeTurn(&values, holder.rotation)
            Self.storeScale(&values, holder.scale)
            objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: values))
            setupStage(under: base)
        } else if !live {
            let node = M.node(position: position, rotation: rotation, scale: scale)
            let holder = M.placement(node, signs: scaleSigns)
            if model {
                let placement = M.placement(node * contents, signs: scaleSigns * factorSigns)
                if (!placement.exact && holder.exact) || setupWanted {
                    // A non-uniform Scale round a file turned off its axes would skew one
                    // object, and a Setup guide stands at the node, not at the file: a group
                    // holds the node and the model its contents, as in SceneKit.
                    var values: [String: Value] = [:]
                    Self.storeMove(&values, holder.position)
                    Self.storeTurn(&values, holder.rotation)
                    Self.storeScale(&values, holder.scale)
                    objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: values))
                    let contentsID = scene3DID(id, "c")
                    var inner = modelValues(M.placement(contents, signs: factorSigns), name: name)
                    Self.store(&inner, "opacity", context.opacity * opacity, 1)
                    objects.append(contentsObject(contentsID, named: "\(name) Contents", parent: base, inner))
                    record.model = contentsID
                } else {
                    var values = modelValues(placement, name: name)
                    Self.store(&values, "opacity", context.opacity * opacity, 1)
                    objects.append(contentsObject(base, named: name, parent: context.parent, values))
                    record.model = base
                }
            } else {
                // Moved, turned and scaled along its own axes: a group holds every such node.
                var values: [String: Value] = [:]
                Self.storeMove(&values, holder.position)
                Self.storeTurn(&values, holder.rotation)
                Self.storeScale(&values, holder.scale)
                objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: values))
            }
        } else {
            // The group that moves, then, with a cabled Rotation, a second one that keeps
            // Origami's X·Y·Z order: Tango turns an object round Y outermost. The innermost
            // one scales along each axis, from the literal or from the Scale cable.
            let flipped = SIMD3(position.x, -position.y, position.z)
            var outer: [String: Value] = [:]
            Self.storeMove(&outer, flipped)
            var innermost = base
            let split = isCabled(Tag.rotation)
            if split {
                Self.store(&outer, "rotationX", -rotation.x, 0)
                let turnID = scene3DID(id, "t")
                var inner: [String: Value] = [:]
                Self.store(&inner, "rotationY", rotation.y, 0)
                Self.store(&inner, "rotationZ", -rotation.z, 0)
                Self.storeScale(&inner, scale)
                objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: outer))
                objects.append(SceneObject(id: turnID, name: "\(name) Turn", shape: .group, parentID: base, values: inner))
                innermost = turnID
                record.turn = turnID
                record.scale = turnID
                record.guide = turnID
            } else {
                Self.storeTurn(&outer, M.placement(M.rotation(rotation)).rotation)
                Self.storeScale(&outer, scale)
                objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: outer))
            }
            next.parent = innermost
            if setupLive {
                setupStage(under: innermost)
            } else if model {
                let contentsID = scene3DID(id, "c")
                let placement = M.placement(contents, signs: factorSigns)
                var values = modelValues(placement, name: name)
                Self.store(&values, "opacity", context.opacity * opacity, 1)
                objects.append(contentsObject(contentsID, named: "\(name) Contents", parent: innermost, values))
                record.model = contentsID
            }
        }
        // Each object stands for a SceneKit node or part of one, whose Scale (and the
        // contents' Scale Factor), stored or cabled, mirrors where it is negative.
        for index in objects.indices { objects[index].mirrors = true }
        if !enabled, let index = objects.firstIndex(where: { $0.id == record.top }) {
            objects[index].values["visible"] = .bool(false)
        }
        if setupOn, let index = objects.firstIndex(where: { $0.id == record.guide }) {
            // Kept under a cable too, as any stored input is.
            objects[index].values["setup"] = .bool(true)
        }
        layers[view]?.scene?.objects += objects
        scene3D.placed[id] = record
        scene3D.order.append(id)
        return next
    }

    // MARK: Wiring

    private func scene3DPortRef(_ view: UInt64, _ object: String?, _ input: String) -> PortRef? {
        guard let node = nodes[view] else { return nil }
        return PortRef(node: node.id, port: object.map { SceneUse.portID(object: $0, input) } ?? SceneUse.portID(input))
    }

    private mutating func scene3DAdapter(_ kind: String, at origin: Point2, _ index: inout Int, name: String? = nil,
                                         inputs: [String: Value] = [:], valueType: PortType? = nil,
                                         inputCount: Int? = nil) -> PatchNode {
        let node = PatchNode(kind: kind, position: Point2(x: origin.x - 320, y: origin.y + Double(index) * 96),
                             name: name, inputs: inputs, valueType: valueType, inputCount: inputCount)
        index += 1
        generated.append(node)
        return node
    }

    private static func vector(_ v: SIMD3<Double>) -> Value { .array([.number(v.x), .number(v.y), .number(v.z)]) }

    /// Cables into the 3D layers' inputs drive the scene view's ports: vectors split into the
    /// objects' numbers, with Origami's Y-down flip; the camera through Transform and Look At.
    mutating func connectScene3D(cables: inout [Connection]) throws {
        for id in patchOrder where scene3D.views[id] != nil {
            // The view's patch has the scene's ports once it knows the objects.
            nodes[id]?.scene = layers[id]?.scene?.entries
            connectScene3DCamera(id, cables: &cables)
        }
        // Parents precede children. Share each live group's cumulative opacity among
        // its descendants; literal-only paths stay folded into the scene as before.
        var groupOpacities: [UInt64: PortRef] = [:]
        for id in scene3D.order {
            guard let source = patches[id], let record = scene3D.placed[id] else { continue }
            connectScene3DNode(source, id: id, record: record, groupOpacities: &groupOpacities, cables: &cables)
        }
    }

    private mutating func connectScene3DCamera(_ id: UInt64, cables: inout [Connection]) {
        guard let source = patches[id], let view = scene3D.views[id], let node = nodes[id] else { return }
        let cabled = scene3DCabled(id)
        func port(_ tag: UInt64) -> SourcePort? { scene3DPort(source, tag) }
        func cabledPort(_ tag: UInt64) -> SourcePort? { port(tag).flatMap { cabled.contains($0.id) ? $0 : nil } }
        var index = 0
        let origin = node.position
        func scenePort(_ input: String) -> PortRef { PortRef(node: node.id, port: SceneUse.portID(input)) }

        let positionPort = cabledPort(Tag.cameraPosition), rotationPort = cabledPort(Tag.cameraRotation)
        if positionPort != nil || rotationPort != nil {
            let position = try? scene3DVector(port(Tag.cameraPosition))
            let rotation = try? scene3DVector(port(Tag.cameraRotation))
            // The target stays `distance` ahead: Transform turns (0, 0, -distance) by yaw,
            // then by pitch, and moves it to the camera; Look At reads the orbit back.
            let hub = scene3DAdapter("add3D", at: origin, &index,
                                     inputs: ["a": Self.vector(position ?? SIMD3(0, 0, 100)), "b": Self.vector(.zero)])
            let split = scene3DAdapter("split3D", at: origin, &index, inputs: ["vector": Self.vector(rotation ?? .zero)])
            let yaw = scene3DAdapter("vector3D", at: origin, &index)
            let pitch = scene3DAdapter("vector3D", at: origin, &index)
            let ahead = scene3DAdapter("transform3D", at: origin, &index, inputs: ["point": Self.vector(SIMD3(0, 0, -view.distance))])
            let target = scene3DAdapter("transform3D", at: origin, &index)
            let look = scene3DAdapter("lookAt", at: origin, &index)
            if let positionPort { routedInputs[id, default: [:]][positionPort.id] = PortRef(node: hub.id, port: "a") }
            if let rotationPort {
                routedInputs[id, default: [:]][rotationPort.id] = PortRef(node: split.id, port: "vector")
                // The roll `OrigamiScene3DMath.camera` finds, from the angles alone: with
                // R = Rx(X)·Ry(Y)·Rz(Z), the level right and up carry Origami's right at
                // cos X·cos Z − sin X·sin Y·sin Z and cos X·sin Z + sin X·sin Y·cos Z, so the
                // roll is Z plus the angle of (cos X, sin X·sin Y).
                let sinX = scene3DAdapter("origamiSine", at: origin, &index)
                let sinY = scene3DAdapter("origamiSine", at: origin, &index)
                let cosX = scene3DAdapter("origamiCosine", at: origin, &index)
                let lean = scene3DAdapter("multiply", at: origin, &index)
                let angle = scene3DAdapter("origamiArctangent", at: origin, &index)
                let roll = scene3DAdapter("add", at: origin, &index)
                cables += [
                    Connection(from: .init(node: split.id, port: "x"), to: .init(node: sinX.id, port: "angle")),
                    Connection(from: .init(node: split.id, port: "y"), to: .init(node: sinY.id, port: "angle")),
                    Connection(from: .init(node: split.id, port: "x"), to: .init(node: cosX.id, port: "angle")),
                    Connection(from: .init(node: sinX.id, port: "sine"), to: .init(node: lean.id, port: "a")),
                    Connection(from: .init(node: sinY.id, port: "sine"), to: .init(node: lean.id, port: "b")),
                    Connection(from: .init(node: lean.id, port: "result"), to: .init(node: angle.id, port: "y")),
                    Connection(from: .init(node: cosX.id, port: "cosine"), to: .init(node: angle.id, port: "x")),
                    Connection(from: .init(node: angle.id, port: "angle"), to: .init(node: roll.id, port: "a")),
                    Connection(from: .init(node: split.id, port: "z"), to: .init(node: roll.id, port: "b")),
                    Connection(from: .init(node: roll.id, port: "result"), to: scenePort("cameraRoll")),
                ]
            }
            cables += [
                Connection(from: .init(node: split.id, port: "y"), to: .init(node: yaw.id, port: "y")),
                Connection(from: .init(node: split.id, port: "x"), to: .init(node: pitch.id, port: "x")),
                Connection(from: .init(node: yaw.id, port: "vector"), to: .init(node: ahead.id, port: "rotation")),
                Connection(from: .init(node: ahead.id, port: "position"), to: .init(node: target.id, port: "point")),
                Connection(from: .init(node: pitch.id, port: "vector"), to: .init(node: target.id, port: "rotation")),
                Connection(from: .init(node: hub.id, port: "result"), to: .init(node: target.id, port: "translation")),
                Connection(from: .init(node: hub.id, port: "result"), to: .init(node: look.id, port: "from")),
                Connection(from: .init(node: target.id, port: "position"), to: .init(node: look.id, port: "target")),
                Connection(from: .init(node: look.id, port: "yaw"), to: scenePort("cameraYaw")),
                Connection(from: .init(node: look.id, port: "pitch"), to: scenePort("cameraPitch")),
                Connection(from: .init(node: look.id, port: "distance"), to: scenePort("cameraDistance")),
                Connection(from: .init(node: target.id, port: "x"), to: scenePort("cameraTargetX")),
                Connection(from: .init(node: target.id, port: "y"), to: scenePort("cameraTargetY")),
                Connection(from: .init(node: target.id, port: "z"), to: scenePort("cameraTargetZ")),
            ]
        }
        if let field = cabledPort(Tag.fieldOfView) {
            routedInputs[id, default: [:]][field.id] = scenePort("fieldOfView")
        }
        for (tag, input) in [(Tag.near, "cameraNear"), (Tag.far, "cameraFar")] {
            if let clip = cabledPort(tag) { routedInputs[id, default: [:]][clip.id] = scenePort(input) }
        }
        if let projection = cabledPort(Tag.projection) {
            // Origami truncates and clamps the projection index; a negative or fractional
            // value below one is still perspective, unlike a number coerced to Bool.
            let mode = scene3DAdapter("greaterEqual", at: origin, &index, inputs: ["b": .number(1)])
            routedInputs[id, default: [:]][projection.id] = PortRef(node: mode.id, port: "a")
            cables.append(Connection(from: .init(node: mode.id, port: "result"), to: scenePort("cameraOrthographic")))
        }
        if let image = cabledPort(Tag.image) {
            routedInputs[id, default: [:]][image.id] = scenePort("environment")
        }
        let lighting = cabledPort(Tag.lighting), intensity = cabledPort(Tag.intensity), background = cabledPort(Tag.background)
        if lighting != nil || intensity != nil || background != nil {
            // The environment lights and shows only while Image Based Lighting is on.
            let on = scene3DAdapter("value", at: origin, &index,
                                    inputs: ["value": .bool(scene3DBool(port(Tag.lighting), true))], valueType: .bool)
            if let lighting { routedInputs[id, default: [:]][lighting.id] = PortRef(node: on.id, port: "value") }
            let product = scene3DAdapter("multiply", at: origin, &index,
                                         inputs: ["a": .number(min(max(scene3DNumber(port(Tag.intensity), 1), 0), 100_000))])
            if let intensity { routedInputs[id, default: [:]][intensity.id] = PortRef(node: product.id, port: "a") }
            let both = scene3DAdapter("and", at: origin, &index, inputs: ["a": .bool(scene3DBool(port(Tag.background), false))])
            if let background { routedInputs[id, default: [:]][background.id] = PortRef(node: both.id, port: "a") }
            cables += [
                Connection(from: .init(node: on.id, port: "value"), to: .init(node: product.id, port: "b")),
                Connection(from: .init(node: on.id, port: "value"), to: .init(node: both.id, port: "b")),
                Connection(from: .init(node: product.id, port: "result"), to: scenePort("environmentIntensity")),
                Connection(from: .init(node: both.id, port: "result"), to: scenePort("backdrop")),
            ]
        }
    }

    private mutating func connectScene3DNode(_ source: SourcePatch, id: UInt64, record: OrigamiScene3D.Placed,
                                             groupOpacities: inout [UInt64: PortRef], cables: inout [Connection]) {
        let name = scene3DName(source)
        let cabled = scene3DCabled(id)
        let view = record.view
        guard nodes[view] != nil else { return }
        let origin = source.position ?? nodes[view]?.position ?? .zero
        var index = 0
        func cabledPort(_ tag: UInt64) -> SourcePort? {
            scene3DPort(source, tag).flatMap { cabled.contains($0.id) ? $0 : nil }
        }
        func port(_ tag: UInt64) -> SourcePort? { scene3DPort(source, tag) }
        func target(_ object: String?, _ input: String) -> PortRef? { scene3DPortRef(view, object, input) }
        func route(_ port: SourcePort, _ to: PortRef?) { if let to { routedInputs[id, default: [:]][port.id] = to } }
        func negated(_ from: PortRef, into to: PortRef?) {
            guard let to else { return }
            let flip = scene3DAdapter("multiply", at: origin, &index, inputs: ["b": .number(-1)])
            cables.append(Connection(from: from, to: PortRef(node: flip.id, port: "a")))
            cables.append(Connection(from: PortRef(node: flip.id, port: "result"), to: to))
        }

        /// Origami's Y-down Position or Offset onto an object's x, y and z.
        func moveCable(_ port: SourcePort, _ object: String) {
            let split = scene3DAdapter("split3D", at: origin, &index)
            route(port, PortRef(node: split.id, port: "vector"))
            if let x = target(object, "x") { cables.append(Connection(from: .init(node: split.id, port: "x"), to: x)) }
            negated(.init(node: split.id, port: "y"), into: target(object, "y"))
            if let z = target(object, "z") { cables.append(Connection(from: .init(node: split.id, port: "z"), to: z)) }
        }
        /// DRQuaternionForRotation's X·Y·Z onto a pitch group and the turn group inside it.
        func turnCable(_ port: SourcePort, pitch: String, turn: String) {
            let split = scene3DAdapter("split3D", at: origin, &index)
            route(port, PortRef(node: split.id, port: "vector"))
            negated(.init(node: split.id, port: "x"), into: target(pitch, "rotationX"))
            if let y = target(turn, "rotationY") { cables.append(Connection(from: .init(node: split.id, port: "y"), to: y)) }
            negated(.init(node: split.id, port: "z"), into: target(turn, "rotationZ"))
        }

        if let enable = cabledPort(Tag.enable) { route(enable, target(record.top, "visible")) }
        if let setup = cabledPort(Tag.setup) { route(setup, target(record.guide, "setup")) }
        if record.live {
            if let position = cabledPort(Tag.position) { moveCable(position, record.position) }
            if let rotation = cabledPort(Tag.rotation) { turnCable(rotation, pitch: record.pitch, turn: record.turn) }
            if let scale = cabledPort(Tag.scale) {
                let axes = ["scaleX", "scaleY", "scaleZ"].map { target(record.scale, $0) }
                let source = connections.first { $0.2 == id && $0.3 == scale.id }
                    .flatMap { link in patches[link.0]?.outputs.first { $0.id == link.1 } }
                if let type = source?.type, [0, 5, 6].contains(type) {
                    // A FLOAT, BOOLEAN or INTEGER read as a VEC3 is the same on every axis.
                    let each = scene3DAdapter("value", at: origin, &index, inputs: ["value": .number(1)], valueType: .number)
                    route(scale, PortRef(node: each.id, port: "value"))
                    for to in axes.compactMap({ $0 }) {
                        cables.append(Connection(from: .init(node: each.id, port: "value"), to: to))
                    }
                } else {
                    let split = scene3DAdapter("split3D", at: origin, &index)
                    route(scale, PortRef(node: split.id, port: "vector"))
                    let x = PortRef(node: split.id, port: "x")
                    if let to = axes[0] { cables.append(Connection(from: x, to: to)) }
                    for (axis, to) in zip(["y", "z"], axes.dropFirst()) {
                        guard let to else { continue }
                        // resolveVectorDependency: the Scale port's Auto (-10000) on Y and Z
                        // follows X in whatever reaches it.
                        let own = PortRef(node: split.id, port: axis)
                        let auto = scene3DAdapter("equal", at: origin, &index, inputs: ["b": .number(-10_000)])
                        let pick = scene3DAdapter("if", at: origin, &index, valueType: .number)
                        cables += [
                            Connection(from: own, to: .init(node: auto.id, port: "a")),
                            Connection(from: .init(node: auto.id, port: "result"), to: .init(node: pick.id, port: "condition")),
                            Connection(from: x, to: .init(node: pick.id, port: "then")),
                            Connection(from: own, to: .init(node: pick.id, port: "else")),
                            Connection(from: .init(node: pick.id, port: "value"), to: to),
                        ]
                    }
                }
            }
        }
        let inherited = record.parentGroup.flatMap { groupOpacities[$0] }
        let opacity = cabledPort(Tag.opacity)
        if let model = record.model, inherited == nil, record.opacityFactor == 1, let opacity {
            route(opacity, target(model, "opacity"))
        } else if inherited != nil || opacity != nil {
            // SceneKit clamps each node before multiplication. A cable replaces the
            // local stored value, not the product of the stored ancestors.
            var output: PortRef?
            if let opacity {
                let clamp = scene3DAdapter("clamp", at: origin, &index, inputs: ["value": .number(record.opacity)])
                route(opacity, PortRef(node: clamp.id, port: "value"))
                output = PortRef(node: clamp.id, port: "result")
            }
            if inherited != nil || record.opacityFactor != 1 {
                let product = scene3DAdapter("multiply", at: origin, &index,
                                             inputs: ["a": .number(record.opacity), "b": .number(record.opacityFactor)])
                if let output { cables.append(Connection(from: output, to: .init(node: product.id, port: "a"))) }
                if let inherited { cables.append(Connection(from: inherited, to: .init(node: product.id, port: "b"))) }
                output = PortRef(node: product.id, port: "result")
            }
            if let model = record.model, let output, let to = target(model, "opacity") {
                cables.append(Connection(from: output, to: to))
            } else {
                groupOpacities[id] = output
            }
        }
        guard let model = record.model else { return }
        if let file = cabledPort(Tag.model) { route(file, target(model, "model")) }
        if let offset = cabledPort(Tag.offset), let group = record.setupOffset { moveCable(offset, group) }
        if let factor = cabledPort(Tag.scaleFactor), let group = record.setupOffset { route(factor, target(group, "scale")) }
        if let orientation = cabledPort(Tag.orientation), let pitch = record.setupPitch, let turn = record.setupTurn {
            turnCable(orientation, pitch: pitch, turn: turn)
        }
        if let upAxis = cabledPort(Tag.upAxis), let group = record.setupUp {
            // Convert before shifting so values in (-1, 0) still select +X. The two end
            // slots catch out-of-range indices when Option Picker clamps them to either end.
            let axis = scene3DAdapter("origamiValueIndex", at: origin, &index, name: "\(name) Up Axis",
                                      inputs: ["value": .number(scene3DNumber(port(Tag.upAxis), 2))])
            route(upAxis, .init(node: axis.id, port: "value"))
            let option = scene3DAdapter("add", at: origin, &index, inputs: ["b": .number(1)])
            cables.append(Connection(from: .init(node: axis.id, port: "value"), to: .init(node: option.id, port: "a")))
            let turns = (-1...6).map { OrigamiScene3DMath.upAxisTurn($0) }
            for (input, degrees) in [("rotationX", turns.map { $0.x }), ("rotationZ", turns.map { $0.z })] {
                var slots: [String: Value] = [:]
                for (slot, degree) in degrees.enumerated() { slots["value\(slot)"] = .number(degree) }
                let picker = scene3DAdapter("origamiOptionPicker", at: origin, &index, inputs: slots, valueType: .number,
                                            inputCount: degrees.count)
                cables.append(Connection(from: .init(node: option.id, port: "result"), to: .init(node: picker.id, port: "option")))
                if let to = target(group, input) { cables.append(Connection(from: .init(node: picker.id, port: "value"), to: to)) }
            }
        }
        guard record.duration > 0, let progress = target(model, "animationProgress") else {
            if [Tag.play, Tag.loop, Tag.rate, Tag.scrub, Tag.scrubTime].contains(where: { cabledPort($0) != nil })
                || scene3DBool(port(Tag.scrub), false) {
                warnings.append("“\(name)” has no playable rigid timeline. Its animation controls weren’t connected.")
            }
            return
        }
        // Each instance owns its playhead, even when the renderer shares the file.
        let clock = scene3DAdapter("modelAnimation", at: origin, &index, inputs: [
            "play": .bool(scene3DBool(port(Tag.play), true)), "duration": .number(record.duration),
            "speed": .number(scene3DNumber(port(Tag.rate), 1)), "loop": .bool(scene3DBool(port(Tag.loop), true)),
            "scrub": .bool(scene3DBool(port(Tag.scrub), false)), "scrubTime": .number(scene3DNumber(port(Tag.scrubTime), 0)),
        ])
        cables.append(Connection(from: .init(node: clock.id, port: "progress"), to: progress))
        for (tag, input) in [(Tag.play, "play"), (Tag.loop, "loop"), (Tag.rate, "speed"),
                             (Tag.scrub, "scrub"), (Tag.scrubTime, "scrubTime")] {
            if let source = cabledPort(tag) { route(source, PortRef(node: clock.id, port: input)) }
        }
    }
}
