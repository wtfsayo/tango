nonisolated extension OrigamiGraph {
    // MomentumScrollingPatch.h declares tags out of display order and leaves the output unnamed.
    static func momentumScrollingPort(tag: UInt64, input: Bool) -> String? {
        guard input else { return tag == 100 ? "value" : nil }
        switch tag {
        case 1: return "sample"
        case 2: return "value"
        case 3: return "start"
        case 4: return "end"
        case 5: return "scrollingFriction"
        case 6: return "rubberBandFriction"
        case 7: return "tension"
        case 8: return "stick"
        default: return nil
        }
    }
}
