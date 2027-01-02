import Foundation
import PaperModel

/// Origami's Clone Layer (builtin 7026, `builtin.layer.clone`): a view that shows a live
/// mirror of another view in its own frame, while that view stays where it is.
///
/// In Origami the clone is a render layer whose `cloneSourceLayerPath` names its source
/// (CloneConfiguratorHelper); DRViewRenderer looks the source up again every frame and hands
/// it to a system portal layer, and shows nothing for no source, itself, a chain of clones
/// that comes back (`_cloneLayerReferenceIsCyclic`) or a source not rendered yet. The patch
/// is looped by its Layer port (CloneLayerPatch::loopedByLayerPortTag): one clone per copy
/// of the source, copy i mirroring source copy i (`_resolvedCloneSourcePathForRenderLayer`).
///
/// The portal itself is private to Apple's frameworks, and the open-source DRCloneLayer
/// draws nothing; where the mirror sits in the clone's frame is the portal's choice, which
/// the source does not show. Tango draws the source's laid-out views again, at the clone's
/// top-left corner at their own size, without the source's own position and transform.
public enum OrigamiClone {
    public static let builtin: UInt64 = 7026
    /// LayerPorts::CloneSourceLayer.
    public static let sourceTag: UInt64 = 175
    /// How many views the mirrors of one tree may draw and be made of, in all. Each clone
    /// copy's mirror is made once, but a mirror can hold other clones' mirrors: two clones
    /// of the level below on each level double what is drawn each level. Past this, a
    /// mirror that would go over shows nothing, so a frame's cost stays bounded.
    public static let mostMirroredViews = 20_000

    /// The view a clone's copy mirrors: the copy of its source with the clone's own copy
    /// number, or the source's only copy. Nil when neither is there.
    static func sourceCopy(_ copies: [Int: ResolvedLayer], instance: Int) -> ResolvedLayer? {
        if let matching = copies[instance] { return matching }
        return copies.count == 1 ? copies.first?.value : nil
    }

    /// The ID a view of a clone's mirror has: the same for the same clone copy and view
    /// every frame, so the renderer keeps what it made for it.
    static func mirrorID(of inner: LayerID, in clone: ResolvedLayer.Hit) -> LayerID {
        let copy = withUnsafeBytes(of: UInt64(truncatingIfNeeded: clone.instance).littleEndian) { Array($0) }
        let salt = UUID(uuid: (
            0x63, 0x6C, 0x6F, 0x6E, 0x65, 0x6D, 0x69, 0x72,
            copy[0], copy[1], copy[2], copy[3], copy[4], copy[5], copy[6], copy[7]
        ))
        return ComponentExpansion.derive(ComponentExpansion.derive(clone.layer, salt), inner)
    }
}

extension ResolvedLayer {
    /// The view this imported Clone Layer names in its Layer this frame; nil for None and a
    /// value that names no view, which clears the reference as a non-layer value does in
    /// Origami (CloneConfiguratorHelper::updateValue).
    public var cloneSource: LayerID? {
        guard isClone else { return nil }
        return UUID(uuidString: value(.cloneLayer).textValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether this tree holds an imported Clone Layer.
    public var containsClone: Bool {
        isClone || children.contains(where: \.containsClone)
    }

    /// The tree with every Clone Layer showing its mirror (`cloneMirror`), the clones inside
    /// a mirror included. A clone inside the view it mirrors shows nothing there, so no
    /// mirror holds itself. The tree itself, untouched, when it holds no clone.
    public func linkingClones() -> ResolvedLayer {
        guard containsClone else { return self }
        var linker = CloneLinker(self)
        var tree = self
        linker.attach(&tree)
        return tree
    }

    /// The mirror of this view a clone's copy `clone` shows: every view in it with an ID of
    /// its own, the view itself at the clone's top-left corner without its own placement.
    fileprivate func mirrored(for clone: Hit) -> ResolvedLayer {
        var copy = self
        copy.anchorOffset = .zero
        copy.overrides[.position] = .point(.zero)
        copy.overrides[.anchor] = .point(.zero)
        copy.overrides[.positionZ] = .number(0)
        copy.overrides[.scale] = .number(1)
        copy.overrides[.scaleY] = .number(1)
        copy.overrides[.scaleZ] = .number(1)
        copy.overrides[.rotation] = .number(0)
        copy.overrides[.rotationX] = .number(0)
        copy.overrides[.rotationY] = .number(0)
        copy.relabel(for: clone)
        return copy
    }

    private mutating func relabel(for clone: Hit) {
        id = OrigamiClone.mirrorID(of: id, in: clone)
        isMirrored = true
        // The mirror of a video shows its pictures; the sound stays with the video.
        if kind.hasPlayhead { overrides[.muted] = .bool(true) }
        for index in children.indices { children[index].relabel(for: clone) }
        for index in cloneMirror.indices { cloneMirror[index].relabel(for: clone) }
    }
}

/// Finds what each clone of a laid-out tree mirrors, once per clone copy.
private struct CloneLinker {
    /// The copies of every view a clone names, by copy number.
    private var copies: [LayerID: [Int: ResolvedLayer]] = [:]
    /// How many views each of those copies holds, itself included, before any mirror.
    private var plainSizes: [ResolvedLayer.Hit: Int] = [:]
    /// Each clone copy's mirror and how many views it draws, once found; nil when it
    /// shows nothing.
    private var linked: [ResolvedLayer.Hit: (mirror: ResolvedLayer, size: Int)?] = [:]
    /// The clone copies whose mirrors are being made: one met again inside its own mirror
    /// shows nothing there.
    private var linking: Set<ResolvedLayer.Hit> = []
    /// Views gone through, copied or drawn for mirrors so far (`OrigamiClone.mostMirroredViews`).
    /// Counted before the work is done, so the work never passes it.
    private var spent = 0

    init(_ root: ResolvedLayer) {
        var wanted: Set<LayerID> = []
        func clones(_ layer: ResolvedLayer) {
            if let source = layer.cloneSource { wanted.insert(source) }
            layer.children.forEach(clones)
        }
        clones(root)
        guard !wanted.isEmpty else { return }
        var found: [LayerID: [Int: ResolvedLayer]] = [:]
        var sizes: [ResolvedLayer.Hit: Int] = [:]
        func collect(_ layer: ResolvedLayer) -> Int {
            var size = 1
            for child in layer.children { size += collect(child) }
            if wanted.contains(layer.id), found[layer.id]?[layer.instance] == nil {
                found[layer.id, default: [:]][layer.instance] = layer
                sizes[ResolvedLayer.Hit(layer: layer.id, instance: layer.instance)] = size
            }
            return size
        }
        _ = collect(root)
        copies = found
        plainSizes = sizes
    }

    /// Gives every clone in `layer` its mirror, while the budget lasts. Returns how many
    /// views `layer` draws with them.
    @discardableResult
    mutating func attach(_ layer: inout ResolvedLayer) -> Int {
        var size = 1
        if layer.isClone {
            if let found = mirror(of: layer), spend(found.size) {
                layer.cloneMirror = [found.mirror]
                size += found.size
            } else {
                layer.cloneMirror = []
            }
        }
        for index in layer.children.indices { size += attach(&layer.children[index]) }
        return size
    }

    /// Takes `views` from what is left, or nothing when they do not fit.
    private mutating func spend(_ views: Int) -> Bool {
        guard views <= OrigamiClone.mostMirroredViews - spent else { return false }
        spent += views
        return true
    }

    /// Whether following clone to clone from `clone` comes back to a view already passed.
    /// A chain that ends at a view that is not a clone, or at one that names nothing, does
    /// not (`_cloneLayerReferenceIsCyclic`).
    private func isCyclic(_ clone: ResolvedLayer) -> Bool {
        var visited: Set<LayerID> = [clone.id]
        var next = clone.cloneSource
        while let source = next {
            guard visited.insert(source).inserted else { return true }
            guard let copies = copies[source],
                  let layer = OrigamiClone.sourceCopy(copies, instance: clone.instance), layer.isClone else { return false }
            next = layer.cloneSource
        }
        return false
    }

    private mutating func mirror(of clone: ResolvedLayer) -> (mirror: ResolvedLayer, size: Int)? {
        let hit = ResolvedLayer.Hit(layer: clone.id, instance: clone.instance)
        if let known = linked[hit] { return known }
        guard !linking.contains(hit) else { return nil }
        guard let sourceID = clone.cloneSource, sourceID != clone.id, !isCyclic(clone),
              let sources = copies[sourceID], var source = OrigamiClone.sourceCopy(sources, instance: clone.instance),
              // Going through the source's views to find the clones in it.
              spend(plainSizes[ResolvedLayer.Hit(layer: source.id, instance: source.instance)] ?? 1) else {
            linked[hit] = .some(nil)
            return nil
        }
        linking.insert(hit)
        // Clones inside the mirror (the source itself, when it is a clone) show what they mirror.
        let size = attach(&source)
        linking.remove(hit)
        // Copying every view of the mirror under its own ID.
        guard spend(size) else {
            linked[hit] = .some(nil)
            return nil
        }
        let mirror = (mirror: source.mirrored(for: hit), size: size)
        linked[hit] = mirror
        return mirror
    }
}
