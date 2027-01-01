import Foundation
@testable import PaperEditor
@main struct Link {
    static func main() throws {
        for n in 0...64 {
            let reader = OrigamiFlatbuffer(data: Data(repeating: 0xff, count: n + 3).dropFirst(3))
            for off in -2..<(n + 3) {
                for w in -2...10 {
                    print((try? reader.uint(off, w)) != nil ? 1 : 0)
                }
            }
        }
        for v: Int32 in [.min, -1, 0, 124, 125, 130, 132, 133, .max] {
            for r: Int32 in 0..<136 {
                do {
                    try OrigamiFlatbuffer.checkVersion(v, compatibility: r)
                    print("ok")
                } catch OrigamiImport.Error.formatTooOld {
                    print("old")
                } catch OrigamiImport.Error.formatTooNew {
                    print("new")
                }
            }
        }
    }
}
