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
/// camera looking from the same point in the same direction. Cables into a model's or a
/// group's inputs, and into the camera, drive the scene view's ports through ordinary patches.
///
/// Tango fits every model file into one unit (`SceneMesh.fitting`); Origami shows it at the
/// file's own size. The import measures each carried model the way `SceneModels` does and
/// undoes that fit in the object's placement.
nonisolated struct OrigamiScene3D {
    /// What the wiring pass needs of each 3D Scene's camera.
    struct View {
        var distance: Double
        var orthographic: Bool
        var square: Bool
        /// The 2D layers found inside it, which Origami never draws.
        var hidden: [Layer] = []
    }

    /// Where the hierarchy is while it walks a 3D Scene: the scene, the Tango group the next
    /// object goes into, and what the Origami groups above it leave to apply.
    struct Context {
        var view: UInt64
        var parent: String?
        /// A literal non-uniform group scale no Tango group holds, in the parent's frame.
        var pending: SIMD3<Double>
        /// The product of the literal opacities of the groups above.
        var opacity: Double
    }

    /// The scene objects one 3D Model or 3D Group became, by the inputs they take.
    struct Placed {
        var view: UInt64
        /// Takes Enable: the outermost object.
        var top: String
        /// Take Position, Rotation X, Rotation Y and Z, and a uniform Scale.
        var position: String
        var pitch: String
        var turn: String
        var scale: String
        /// The model object, for a 3D Model.
        var model: String?
        var opacityFactor: Double
        /// Whether a cable moves it, so its Position, Rotation and Scale are groups' inputs.
        var live: Bool
        /// Seconds of rigid motion in its file; zero when it has none or it wasn't read.
        var duration: Double
    }

    var views: [UInt64: View] = [:]
    var placed: [UInt64: Placed] = [:]
    var order: [UInt64] = []
    var stack: [Context] = []
    /// What each 3D Model holder patch (`builtin.model3d`) holds: an asset name.
    var holders: [UInt64: String] = [:]
    var extents: [String: OrigamiModelExtent] = [:]
    var unreadable: Set<String> = []
}

/// A model file's bounds at its first pose, as `SceneModels` fits it, and its timeline.
nonisolated struct OrigamiModelExtent: Equatable {
    var low: SIMD3<Double>
    var high: SIMD3<Double>
    var duration: Double
    var unsupportedMotion = false

    /// The inverse of `SceneMesh.fitting`: from Tango's fitted unit back to the file's units.
    var unfitting: simd_double4x4 {
        let size = high - low
        let longest = max(size.x, size.y, size.z)
        guard longest.isFinite, longest > 0 else { return matrix_identity_double4x4 }
        return OrigamiScene3DMath.move((low + high) / 2) * OrigamiScene3DMath.stretch(SIMD3(repeating: longest))
    }

    /// The extensions `SceneModels` reads.
    static let readable: Set<String> = ["usdz", "usd", "usda", "usdc", "obj"]

    /// Measures a model the way `SceneModels.load` fits it: the points each triangle
    /// submesh uses, boxed per part and carried through its transform at the start time.
    static func measure(_ data: Data, fileExtension: String) -> OrigamiModelExtent? {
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
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        for mesh in meshes {
            let count = mesh.vertexCount
            guard count > 0, let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3)
            else { continue }
            let transform = MDLTransform.globalTransform(with: mesh, atTime: asset.startTime)
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] where submesh.geometryType == .triangles {
                let indexCount = submesh.indexCount - submesh.indexCount % 3
                let indices = submesh.indexBuffer(asIndexType: .uint32)
                guard indexCount > 0, indices.length >= indexCount * 4 else { continue }
                let map = indices.map()
                var partLow = SIMD3<Float>(repeating: .infinity), partHigh = SIMD3<Float>(repeating: -.infinity)
                let sound: Bool = withExtendedLifetime(map) {
                    let numbers = UnsafeBufferPointer(start: map.bytes.assumingMemoryBound(to: UInt32.self), count: indexCount)
                    for index in numbers {
                        guard Int(index) < count else { return false }
                        let p = positions.dataStart.advanced(by: Int(index) * positions.stride).assumingMemoryBound(to: Float.self)
                        let point = SIMD3(p[0], p[1], p[2])
                        guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return false }
                        partLow = simd_min(partLow, point)
                        partHigh = simd_max(partHigh, point)
                    }
                    return true
                }
                guard sound, partLow.x.isFinite else { continue }
                for corner in 0..<8 {
                    let point = SIMD4(corner & 1 == 0 ? partLow.x : partHigh.x, corner & 2 == 0 ? partLow.y : partHigh.y,
                                      corner & 4 == 0 ? partLow.z : partHigh.z, 1)
                    let placed = transform * point
                    low = simd_min(low, SIMD3(placed.x, placed.y, placed.z))
                    high = simd_max(high, SIMD3(placed.x, placed.y, placed.z))
                }
            }
        }
        guard low.x.isFinite, low.y.isFinite, low.z.isFinite, high.x.isFinite, high.y.isFinite, high.z.isFinite else { return nil }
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
        return OrigamiModelExtent(low: SIMD3<Double>(low), high: SIMD3<Double>(high),
                                  duration: moves ? duration : 0, unsupportedMotion: duration > 0 && !moves)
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

    /// DRQuaternionForModelOriginOrientation, indexed {+X, -X, +Y, -Y, +Z, -Z}; anything
    /// else is +Y, no turn.
    static func upAxis(_ index: Int) -> simd_double4x4 {
        switch index {
        case 0: turn(90, axisZ)
        case 1: turn(90, -axisZ)
        case 3: turn(180, axisZ)
        case 4: turn(90, -axisX)
        case 5: turn(90, axisX)
        default: matrix_identity_double4x4
        }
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
    /// round Y, X then Z (so R = Ry·Rx·Rz), scaled along each axis. `exact` is false when the
    /// matrix skews or mirrors, which no such placement can.
    struct Placement: Equatable {
        var position: SIMD3<Double>
        var rotation: SIMD3<Double>
        var scale: SIMD3<Double>
        var exact: Bool
        var mirrored: Bool

        var isUniform: Bool {
            let top = max(scale.x, scale.y, scale.z), bottom = min(scale.x, scale.y, scale.z)
            return top - bottom <= 1e-9 * max(1, top)
        }
    }

    static func placement(_ m: simd_double4x4) -> Placement {
        var columns = [m.columns.0, m.columns.1, m.columns.2].map { SIMD3($0.x, $0.y, $0.z) }
        let scale = columns.map { simd_length($0) }
        let mirrored = simd_dot(simd_cross(columns[0], columns[1]), columns[2]) < 0
        if mirrored { columns[0] = -columns[0] }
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
        return Placement(position: clean(SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)), rotation: clean(degrees),
                         scale: clean(SIMD3(scale[0], scale[1], scale[2])), exact: !skewed && !mirrored, mirrored: mirrored)
    }

    /// Rounding left by the matrix products, so a value Origami leaves at zero stays unstored.
    static func clean(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(clean(v.x), clean(v.y), clean(v.z)) }

    static func clean(_ value: Double) -> Double {
        abs(value) < 1e-9 ? 0 : (value * 1e9).rounded() / 1e9
    }

    /// Tango's orbit camera for Origami's free camera: the target is the point `distance`
    /// ahead along the view, so Tango's eye stands where Origami's does. Origami's camera
    /// angles are raw SceneKit space (DRQuaternionForCameraRotation: X·Y·Z, not negated).
    struct Camera {
        var values: [String: Value]
        var distance: Double
        /// The turn round the view that Tango's level camera leaves out, in degrees.
        var roll: Double
        var pitchClamped: Bool
        var fieldClamped: Bool
    }

    static func cameraQuaternion(_ degrees: SIMD3<Double>) -> simd_quatd {
        simd_quatd(angle: degrees.x * .pi / 180, axis: axisX) * simd_quatd(angle: degrees.y * .pi / 180, axis: axisY)
            * simd_quatd(angle: degrees.z * .pi / 180, axis: axisZ)
    }

    static func camera(position: SIMD3<Double>, rotation: SIMD3<Double>, fieldOfView: Double,
                       orthographic: Bool, size: Size2) -> Camera {
        let q = cameraQuaternion(rotation)
        let forward = q.act(SIMD3(0, 0, -1)), right = q.act(axisX)
        let along = simd_dot(-position, forward), reach = simd_length(position)
        var distance = min(max(along > 0.05 ? along : reach > 0.05 ? reach : 100, 0.05), 1000)
        let long = max(size.width, size.height), short = min(size.width, size.height)
        let ratio = long > 0 && short > 0 && long.isFinite ? short / long : 1
        var field: Double
        var fieldClamped = false
        if orthographic {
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
        let level = SIMD3(cos(yaw), 0, -sin(yaw))
        let roll = atan2(simd_dot(simd_cross(level, right), forward), simd_dot(level, right)) * 180 / .pi
        let values: [String: Value] = [
            "cameraYaw": .number(clean(yaw * 180 / .pi)), "cameraPitch": .number(clean(pitch)),
            "cameraDistance": .number(clean(distance)),
            "cameraTargetX": .number(clean(target.x)), "cameraTargetY": .number(clean(target.y)),
            "cameraTargetZ": .number(clean(target.z)),
            "fieldOfView": .number(clean(field)), "cameraOrthographic": .bool(orthographic),
            // Origami adds no light of its own: the environment is the only light.
            "lightIntensity": .number(0),
        ]
        return Camera(values: values, distance: distance, roll: clean(roll),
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
            var size = layer.value(.size).sizeValue
            if !(size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite) {
                warnings.append("“\(name)” has no fixed size, so its field of view was converted for a square view.")
                size = Size2(width: 1, height: 1)
            }
            let camera = OrigamiScene3DMath.camera(position: position, rotation: rotation,
                                                   fieldOfView: scene3DNumber(port(Tag.fieldOfView), 60),
                                                   orthographic: orthographic, size: size)
            if abs(camera.roll) > 0.01 && !cabled.contains(port(Tag.cameraRotation)?.id ?? 0) {
                warnings.append("The camera of 3D Scene “\(name)” is rolled \(camera.roll)°; Tango keeps scene cameras level, so it shows unrolled.")
            }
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
                if image.lowercased().hasSuffix(".hdr") {
                    values["environment"] = .text(image)
                } else {
                    warnings.append("The environment image of 3D Scene “\(name)” isn’t a Radiance .hdr file, so the scene stays lit by the Studio environment.")
                }
            }
            let near = port(Tag.near), far = port(Tag.far)
            if scene3DNumber(near, 0) != 0 || scene3DNumber(far, 0) != 0 || cabled.contains(near?.id ?? 0) || cabled.contains(far?.id ?? 0) {
                warnings.append("Tango clips scenes from 0.05 to 2,000 units from the camera; the Near and Far of “\(name)” were not applied.")
            }
            layer.scene = SceneUse(objects: [], values: values)
            layers[id] = layer
            scene3D.views[id] = OrigamiScene3D.View(distance: camera.distance, orthographic: orthographic,
                                                    square: abs(size.width - size.height) < 1e-9)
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
        scene3D.stack.append(OrigamiScene3D.Context(view: id, parent: nil, pending: SIMD3(repeating: 1), opacity: 1))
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

    private func scene3DID(_ id: UInt64, _ suffix: String = "") -> String { "o" + String(id, radix: 36) + suffix }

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

    /// A model object's placement: uniform scales under Scale, others per axis.
    private mutating func modelValues(_ placement: OrigamiScene3DMath.Placement, name: String) -> [String: Value] {
        var values: [String: Value] = [:]
        Self.storeMove(&values, placement.position)
        Self.storeTurn(&values, placement.rotation)
        if placement.isUniform {
            Self.store(&values, "scale", placement.scale.x, 1)
        } else {
            Self.store(&values, "scaleX", placement.scale.x, 1)
            Self.store(&values, "scaleY", placement.scale.y, 1)
            Self.store(&values, "scaleZ", placement.scale.z, 1)
        }
        if max(placement.scale.x, placement.scale.y, placement.scale.z) > 10_000 {
            warnings.append("“\(name)” is scaled past what a Tango scene object holds (10,000) and shows smaller.")
        }
        if placement.mirrored {
            warnings.append("“\(name)” has a negative scale. Tango doesn’t mirror scene objects, so it shows unmirrored.")
        } else if !placement.exact {
            warnings.append("“\(name)” combines a non-uniform scale with a turn that a Tango scene object can’t skew; its shape was approximated.")
        }
        return values
    }

    /// The file a model shows and how to undo Tango's fit of it, with its timeline.
    private mutating func modelFile(_ source: SourcePatch, id: UInt64, name: String, cabled: Set<UInt64>)
        throws -> (asset: String?, extent: OrigamiModelExtent?)
    {
        let port = scene3DPort(source, Tag.model)
        var asset: String?
        if let port, cabled.contains(port.id) {
            let sources = connections.filter { $0.2 == id && $0.3 == port.id }.map { $0.0 }
            if let holder = sources.first, let held = scene3D.holders[holder] {
                asset = held
            } else {
                warnings.append("The model of “\(name)” comes from a cable, so it shows fitted to one unit instead of at its own size.")
                return (nil, nil)
            }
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
        if let known = scene3D.extents[asset] { return (asset, known) }
        if !scene3D.unreadable.contains(asset), let data = assets[asset],
           let extent = OrigamiModelExtent.measure(data, fileExtension: ext) {
            scene3D.extents[asset] = extent
            return (asset, extent)
        }
        scene3D.unreadable.insert(asset)
        warnings.append("The model of “\(name)” couldn’t be read here, so it shows fitted to one unit instead of at its own size.")
        return (asset, nil)
    }

    /// Adds the objects one 3D Model or 3D Group becomes to its scene and returns where its
    /// children go. Literal transforms fold into one object each; a cabled Position, Rotation
    /// or Scale keeps Origami's order with groups whose inputs the cables drive.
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
        if scene3DBool(port(Tag.setup), false) || isCabled(Tag.setup) {
            warnings.append("The Setup axis guide of “\(name)” isn’t drawn in Tango.")
        }

        var contents = matrix_identity_double4x4
        var asset: String?
        var duration = 0.0
        if model {
            let offset = try finite(scene3DVector(port(Tag.offset)), 0)
            let orientation = try finite(scene3DVector(port(Tag.orientation)), 0)
            let factor = scene3DNumber(port(Tag.scaleFactor), 1)
            let up = Int(exactly: scene3DNumber(port(Tag.upAxis), 2).rounded(.towardZero)) ?? 2
            contents = M.contents(offset: offset, orientation: orientation, scaleFactor: factor, upAxis: up)
            let file = try modelFile(source, id: id, name: name, cabled: cabled)
            asset = file.asset
            if let extent = file.extent {
                contents = contents * extent.unfitting
                duration = extent.duration
                if extent.unsupportedMotion {
                    warnings.append("“\(name)” has a timeline but no rigid motion Tango can sample. Tango doesn’t animate bones or deform meshes.")
                }
            }
            if scene3DNumber(port(Tag.animation), 0) != 0 || isCabled(Tag.animation) {
                warnings.append("“\(name)” plays its file’s whole timeline; Tango doesn’t pick animation clips by Animation Index.")
            }
        }

        let view = context.view
        let live = isCabled(Tag.position) || isCabled(Tag.rotation) || isCabled(Tag.scale)
        let base = scene3DID(id)
        var objects: [SceneObject] = []
        var record = OrigamiScene3D.Placed(view: view, top: base, position: base, pitch: base, turn: base, scale: base,
                                           model: nil, opacityFactor: context.opacity, live: live, duration: duration)
        var next = OrigamiScene3D.Context(view: view, parent: base, pending: SIMD3(repeating: 1), opacity: context.opacity * opacity)
        let pending = M.stretch(context.pending)

        if !live {
            if model {
                let placement = M.placement(pending * M.node(position: position, rotation: rotation, scale: scale) * contents)
                var values = modelValues(placement, name: name)
                Self.store(&values, "opacity", context.opacity * opacity, 1)
                objects.append(SceneObject(id: base, name: name, shape: .model, model: asset, parentID: context.parent, values: values))
                record.model = base
            } else {
                let placement = M.placement(pending * M.node(position: position, rotation: rotation, scale: scale))
                var values: [String: Value] = [:]
                Self.storeMove(&values, placement.position)
                Self.storeTurn(&values, placement.rotation)
                if placement.isUniform {
                    Self.store(&values, "scale", placement.scale.x, 1)
                } else {
                    next.pending = placement.scale
                }
                if placement.mirrored {
                    warnings.append("“\(name)” has a negative scale. Tango doesn’t mirror scene objects, so it shows unmirrored.")
                } else if !placement.exact {
                    warnings.append("“\(name)” combines a non-uniform scale with a turn that a Tango scene group can’t skew; its shape was approximated.")
                }
                objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: values))
            }
        } else {
            if context.pending != SIMD3(repeating: 1) {
                warnings.append("“\(name)” is cabled inside a 3D Group with a non-uniform scale; that scale isn’t applied to it.")
            }
            // The group that moves, then, with a cabled Rotation, a second one that keeps
            // Origami's X·Y·Z order: Tango turns an object round Y outermost.
            let flipped = SIMD3(position.x, -position.y, position.z)
            var outer: [String: Value] = [:]
            Self.storeMove(&outer, flipped)
            var innermost = base
            let split = isCabled(Tag.rotation)
            var sigma = scale.x
            var innerPending = SIMD3<Double>(repeating: 1)
            if isCabled(Tag.scale) {
                warnings.append("The cabled Scale of “\(name)” drives all three axes from its X.")
            } else if !(abs(scale.x - scale.y) <= 1e-9 && abs(scale.x - scale.z) <= 1e-9) {
                sigma = 1
                innerPending = scale
            }
            if sigma < 0 {
                warnings.append("“\(name)” has a negative scale. Tango doesn’t mirror scene objects, so it shows unmirrored.")
                sigma = abs(sigma)
            }
            if split {
                Self.store(&outer, "rotationX", -rotation.x, 0)
                let turnID = scene3DID(id, "t")
                var inner: [String: Value] = [:]
                Self.store(&inner, "rotationY", rotation.y, 0)
                Self.store(&inner, "rotationZ", -rotation.z, 0)
                Self.store(&inner, "scale", sigma, 1)
                objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: outer))
                objects.append(SceneObject(id: turnID, name: "\(name) Turn", shape: .group, parentID: base, values: inner))
                innermost = turnID
                record.turn = turnID
                record.scale = turnID
            } else {
                Self.storeTurn(&outer, M.placement(M.rotation(rotation)).rotation)
                Self.store(&outer, "scale", sigma, 1)
                objects.append(SceneObject(id: base, name: name, shape: .group, parentID: context.parent, values: outer))
            }
            next.parent = innermost
            next.pending = innerPending
            if model {
                let contentsID = scene3DID(id, "c")
                let placement = M.placement(M.stretch(innerPending) * contents)
                var values = modelValues(placement, name: name)
                Self.store(&values, "opacity", context.opacity * opacity, 1)
                objects.append(SceneObject(id: contentsID, name: "\(name) Contents", shape: .model, model: asset,
                                           parentID: innermost, values: values))
                record.model = contentsID
            }
        }
        if !enabled, let index = objects.firstIndex(where: { $0.id == record.top }) {
            objects[index].values["visible"] = .bool(false)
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

    private mutating func scene3DAdapter(_ kind: String, at origin: Point2, _ index: inout Int,
                                         inputs: [String: Value] = [:], valueType: PortType? = nil) -> PatchNode {
        let node = PatchNode(kind: kind, position: Point2(x: origin.x - 320, y: origin.y + Double(index) * 96),
                             inputs: inputs, valueType: valueType)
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
        for id in scene3D.order {
            guard let source = patches[id], let record = scene3D.placed[id] else { continue }
            connectScene3DNode(source, id: id, record: record, cables: &cables)
        }
    }

    private mutating func connectScene3DCamera(_ id: UInt64, cables: inout [Connection]) {
        guard let source = patches[id], let view = scene3D.views[id], let node = nodes[id] else { return }
        let name = layers[id]?.name ?? scene3DName(source)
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
                warnings.append("The cabled camera Rotation of 3D Scene “\(name)” turns pitch and yaw only; Tango keeps scene cameras level.")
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
            if view.square && !view.orthographic {
                routedInputs[id, default: [:]][field.id] = scenePort("fieldOfView")
            } else {
                warnings.append("The cabled Field of View of 3D Scene “\(name)” was not connected: Tango measures it across the shorter side, so it only matches in a square perspective view.")
            }
        }
        if let projection = cabledPort(Tag.projection) {
            routedInputs[id, default: [:]][projection.id] = scenePort("cameraOrthographic")
            warnings.append("The field of view of 3D Scene “\(name)” was converted for its \(view.orthographic ? "orthographic" : "perspective") camera; a cabled Projection frames the other mode differently.")
        }
        if cabledPort(Tag.image) != nil {
            warnings.append("The cabled environment Image of 3D Scene “\(name)” was not connected.")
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

    private mutating func connectScene3DNode(_ source: SourcePatch, id: UInt64, record: OrigamiScene3D.Placed, cables: inout [Connection]) {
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

        if let enable = cabledPort(Tag.enable) { route(enable, target(record.top, "visible")) }
        if record.live {
            if let position = cabledPort(Tag.position) {
                let split = scene3DAdapter("split3D", at: origin, &index)
                route(position, PortRef(node: split.id, port: "vector"))
                if let x = target(record.position, "x") { cables.append(Connection(from: .init(node: split.id, port: "x"), to: x)) }
                negated(.init(node: split.id, port: "y"), into: target(record.position, "y"))
                if let z = target(record.position, "z") { cables.append(Connection(from: .init(node: split.id, port: "z"), to: z)) }
            }
            if let rotation = cabledPort(Tag.rotation) {
                let split = scene3DAdapter("split3D", at: origin, &index)
                route(rotation, PortRef(node: split.id, port: "vector"))
                negated(.init(node: split.id, port: "x"), into: target(record.pitch, "rotationX"))
                if let y = target(record.turn, "rotationY") { cables.append(Connection(from: .init(node: split.id, port: "y"), to: y)) }
                negated(.init(node: split.id, port: "z"), into: target(record.turn, "rotationZ"))
            }
            if let scale = cabledPort(Tag.scale) {
                let split = scene3DAdapter("split3D", at: origin, &index)
                route(scale, PortRef(node: split.id, port: "vector"))
                if let uniform = target(record.scale, "scale") {
                    cables.append(Connection(from: .init(node: split.id, port: "x"), to: uniform))
                }
            }
        }
        if let opacity = cabledPort(Tag.opacity) {
            if let model = record.model {
                if abs(record.opacityFactor - 1) < 1e-12 {
                    route(opacity, target(model, "opacity"))
                } else if let to = target(model, "opacity") {
                    let product = scene3DAdapter("multiply", at: origin, &index, inputs: ["b": .number(record.opacityFactor)])
                    route(opacity, PortRef(node: product.id, port: "a"))
                    cables.append(Connection(from: .init(node: product.id, port: "result"), to: to))
                }
            } else {
                warnings.append("The cabled Opacity of 3D Group “\(name)” was not connected: Tango’s scene groups have no opacity.")
            }
        }
        guard let model = record.model else { return }
        if let file = cabledPort(Tag.model) { route(file, target(model, "model")) }
        if [Tag.setup, Tag.offset, Tag.orientation, Tag.scaleFactor, Tag.upAxis].contains(where: { cabledPort($0) != nil }) {
            warnings.append("Setup inputs of “\(name)” were applied once at import; their cables were not connected.")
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
