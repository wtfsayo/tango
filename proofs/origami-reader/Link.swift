import Foundation
@testable import PaperEditor
@main struct Link {
    static func main() {
        for n in 0...64 {
            let reader = OrigamiFlatbuffer(data: Data(repeating: 0xff, count: n + 3).dropFirst(3))
            for off in -2..<(n + 3) {
                for w in -2...10 {
                    print((try? reader.uint(off, w)) != nil ? 1 : 0)
                }
            }
        }
    }
}
