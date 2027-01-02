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
        func check(_ body: String, helpers: String = "") {
            do {
                var program = try OrigamiShaderProgram(helpers + "half4 main(float2 p) { \(body) }")
                _ = try program.translate()
                print(1)
            } catch {
                print(0)
            }
        }
        for depth in 0...18 {
            for arms in [0, 1, 15, 16, 17, 109, 110, 111, 126, 127, 128, 129] {
                let open = String(repeating: "if (true) {", count: depth)
                let chain = String(repeating: "if (false) return half4(0); else ", count: arms)
                let close = String(repeating: "} else return half4(1);", count: depth)
                check(open + chain + "return half4(1);" + close)
            }
        }
        func branch(_ count: Int) -> String {
            let locals = (0..<count).map { "float v\($0) = 1;" }.joined()
            return "{ \(locals) return half4(1); }"
        }
        let sizes = [0, 1, 63, 64, 126, 127, 128]
        for left in sizes {
            for right in sizes {
                check("if (true) \(branch(left)) else \(branch(right))")
                let a = String(repeating: "v = 1;", count: left)
                let b = String(repeating: "v = 0;", count: right)
                check("float v = 0; if (true) { \(a) } else { \(b) } return half4(v);")
            }
        }
        for n in [0, 1, 63, 64, 65, 128] {
            let locals = (0..<n).map { "float v\($0) = 1;" }.joined()
            for m in [1, 190, 191, 192, 254, 255, 256] {
                let sum = String(repeating: "1 + ", count: m - 1) + "1"
                check("return half4(f());", helpers: "float f() { \(locals) return \(sum); }")
            }
        }
        for layer in [false, true] {
            for size in [1, 3, 4, 7, 8, 15, 16, 31, 255] {
                var file = OrigamiComponentGraph.Prefix()
                let root = file.table(5, at: 0)
                file.set(root, 1, 132)
                let component = file.table(12, at: file.slot(root, 4))
                file.set(component, 1, layer ? 7000 : 0)
                file.set(component, 11, 2)
                let field = file.slot(component, 2)
                file.data.append(Data(count: size))
                let target = file.data.count
                file.link(field, target)
                file.data.append(contentsOf: [UInt8(size), 0, 0, 0])
                file.data.append(Data(repeating: 65, count: size))
                file.data.append(0)
                let wrapped = try OrigamiComponentGraph.instantiate(file.data)
                let result = OrigamiFlatbuffer(data: wrapped)
                let document = try result.reference(0)
                let graph = try result.table(document, 4)!
                let instance = try result.vector(graph, 9).first!
                let definition = try result.vector(document, 14).first!
                let container = try result.table(definition, 0)!
                let original = try result.table(container, 0)!
                let base = wrapped.count - file.data.count
                precondition(original == base + component.object)
                let direct = try result.table(instance, 2)!
                let nested = try result.table(original, 2)!
                precondition(direct == nested && nested == base + target)
                print(try result.scalar(instance, 1, 2) == 7000,
                      direct - base - field, try result.string(original, 2)!.count)
            }
        }
    }
}
