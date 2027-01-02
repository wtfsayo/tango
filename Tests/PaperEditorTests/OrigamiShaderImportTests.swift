import Foundation
import Testing
import PaperModel
import PaperEngine
import PaperRender
@testable import PaperEditor

@Suite struct OrigamiShaderImportTests {
    private static let source = """
    uniform float time;
    layout(color) uniform half4 tint;
    uniform float opacity;
    half4 main(float2 fragCoord) {
        float2 uv = fragCoord / iResolution.xy;
        float pulse = 0.5 + 0.5 * sin(time);
        return half4(mix(tint.rgb, float3(uv, pulse), opacity), 1);
    }
    """

    @Test func shaderAndTimeCableSurviveEditingAndReopening() throws {
        let (package, warnings) = try OrigamiImport.load(Self.file(), sourceProfile: .sRGB)
        #expect(!warnings.contains { $0.contains("Sky") || $0.contains("omitted") }, "\(warnings)")
        let store = DocumentStore(package: package)
        let layer = try #require(store.document.screen.children.first)
        let shader = try #require(layer.shader)
        #expect(layer.type == .shader)
        #expect(shader.origamiSource == Self.source)
        #expect(!shader.source.contains("unsafeCache"))
        #expect(layer.value(.opacity) == .number(1))
        #expect(shader.inputs["opacity"] == .number(0.75))
        #expect(shader.inputs["tint"] == .color(.init(red: 0.75, green: 0.25, blue: 0.5)))
        let node = try #require(store.viewNode(for: layer.id))
        let ports = store.visiblePorts(for: node)
        #expect(ports.input("shader.tint")?.type == .color)
        #expect(ports.input("shader.opacity")?.type == .number)
        #expect(store.document.graph.connections.map(\.to) == [.init(node: node.id, port: "shader.time")])
        store.setLiteral(.number(0.25), node: node.id, port: "shader.opacity")
        let color = store.addPatch("makeColor")
        store.setLiteral(.number(1), node: color, port: "green")
        #expect(store.connect(from: .init(node: color, port: "color"), to: .init(node: node.id, port: "shader.tint")))
        let edited = shader.source.replacingOccurrences(of: "sin(", with: "cos(")
        store.setShader(edited, of: layer.id)
        let saved = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(saved.layer(layer.id)?.shader?.origamiSource == Self.source)
        let runtime = Runtime(document: saved)
        runtime.tick(dt: 0)
        runtime.advance(seconds: 0.25)
        let frame = try #require(runtime.resolvedLayer(layer.id)?.shader)
        #expect(frame.source == edited)
        #expect(frame.values["opacity"] == .number(0.25))
        #expect(frame.values["tint"] == .color(.init(red: 0, green: 1, blue: 0)))
        #expect((frame.values["time"]?.numberValue ?? 0) > 0.2)
        #expect(ShaderCompiler.error(in: frame.source) == nil)
    }

    @Test func conditionalColorsFollowReopenedCableAndEditedThreshold() throws {
        let source = """
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            float x = p.x / iResolution.x;
            bool early = (time + 0.125 < opacity * 2);
            float blue = x <= 0.5 ? 1 : 0;
            return early ? tint : blue != 0 ? half4(0, 0, blue, 1) : half4(1, 0, 0, 1);
        }
        """
        try checkTimedColors(source)
    }

    @Test func earlyReturnsRespectLogicalPrecedenceAndReopenedTimeCable() throws {
        let source = """
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            float x = p.x / iResolution.x;
            bool left = x < 0.5;
            if (!(time >= opacity) || left && false) { return tint; }
            if (!false && left) return half4(0, 0, 1, 1);
            return true && !left ? half4(1, 0, 0, 1) : half4(0);
        }
        """
        try checkTimedColors(source)
    }

    @Test func nestedColorBranchesUseScopedLocalsAndReopenedInputs() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            const float x = p.x / iResolution.x;
            if (time < opacity) {
                half4 color = tint;
                return color;
            } else if (x < 0.5) {
                const bool visible = time >= opacity;
                if (visible) {
                    const float3 color = float3(0, 0, 1);
                    return half4(color, 1);
                } else return half4(0);
            } else {
                float color = 1;
                if (x < 0.5) return tint;
                return half4(color, 0, 0, 1);
            }
        }
        """)
    }

    @Test func mutableBranchesFollowReopenedTimeCableAndEditedUniforms() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            half4 color = half4(0);
            bool early = false;
            early = time < opacity;
            if (early) {
                const half4 selected = tint;
                color = selected;
            } else {
                float selected = p.x;
                selected = selected / iResolution.x;
                if (selected < 0.5) color = half4(0, 0, 1, 1);
                else { color = half4(1, 0, 0, 1); }
            }
            return color;
        }
        """)
    }

    @Test func compoundAndSwizzleWritesFollowReopenedCableAndEditedUniforms() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            half4 color = half4(0);
            color.a = 1;
            if (time < opacity) {
                color.gr = tint.rg;
                color.xy = color.yx;
            } else {
                float x = p.x;
                x /= iResolution.x;
                float2 pair = color.aa;
                pair *= opacity;
                color.br += pair * 4;
                if (x < 0.5) color.r -= 1;
                else color.b -= 1;
            }
            return color;
        }
        """)
    }

    @Test func periodicAndAngularMathFollowReopenedCableAndEditedUniforms() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            float phase = mod(mod(time - opacity, 1), 1);
            float2 pair = mod(float2(-opacity, opacity), float2(1, -1));
            float2 wrapped = mod(pair, 0.5);
            float2 angles = degrees(atan(wrapped, pair));
            float2 unit = sin(radians(angles)) / inversesqrt(float2(10));
            if (distance(unit, float2(1)) > 0.01) return half4(0);
            if (phase > inversesqrt(4)) return tint;
            float x = p.x - iResolution.x * 0.5;
            float angle = degrees(atan(1, x));
            return angle > 90 ? half4(0, 0, sin(radians(90)), 1) : half4(1, 0, 0, 1);
        }
        """)
    }

    @Test func lightingFollowsReopenedTimeCableAndEditedUniforms() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            float side = normalize(p.x - iResolution.x * 0.5);
            float3 blue = float3(0, 0, 1);
            float3 red = cross(tint.rgb, blue);
            float3 ray = side * red;
            float2 bent = refract(ray.xy, tint.xy, opacity);
            if (distance(bent.x, side * opacity) > 0.001 || bent.y > -0.96) return half4(0);
            float4 tangent = float4(ray, 0);
            if (length(refract(tangent, float4(tint.rgb, 0), 2)) > 0.001) return half4(0);
            if (time < opacity) return half4(faceforward(tint.rgb, -red, red), 1);
            float3 bounce = reflect(ray, red);
            return half4(bounce.x > 0 ? blue : red, 1);
        }
        """)
    }

    @Test func scalarLightingUsesSignedProductsAndFacingAfterReopening() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            float side = normalize(p.x - iResolution.x * 0.5);
            float bounce = reflect(side, -1);
            float transmitted = refract(-1, 1, opacity);
            if (length(-opacity) != 0.25 || distance(-opacity, opacity) != 0.5) return half4(0);
            if (dot(bounce, side) != -1 || transmitted != -1) return half4(0);
            if (faceforward(1, time, 1) != -1) return half4(0);
            if (time < opacity) return tint;
            return faceforward(1, side, 1) > 0 ? half4(0, 0, 1, 1) : half4(1, 0, 0, 1);
        }
        """)
    }

    @Test func invalidLightingOverloadsStayInert() throws {
        for expression in [
            "cross(time, time)", "cross(p, p)", "cross(tint, tint)", "cross(tint.rgb, p)", "cross(tint.rgb)",
            "reflect(p)", "reflect(p, time)", "reflect(time, p)", "reflect(tint, tint, tint)",
            "refract(p, p)", "refract(p, p, p)", "refract(time, time, p)", "refract(p, tint.rgb, time)",
            "faceforward(p, p)", "faceforward(p, p, time)", "faceforward(time, p, p)", "faceforward(p, tint.rgb, p)",
            "length(time, time)", "normalize(true)", "dot(time, p)", "distance(p, time)", "reflect(true, true)",
        ] {
            try checkInert("return half4(length(\(expression)));")
        }
        for expression in [
            "length(idx)", "normalize(idx)", "dot(idx, idx)", "distance(idx, idx)", "cross(idx, idx)",
            "reflect(idx, idx)", "refract(p, p, idx)", "faceforward(idx, idx, idx)",
        ] {
            var program = try OrigamiShaderProgram("uniform int idx; half4 main(float2 p) { return half4(length(\(expression))); }")
            #expect(throws: OrigamiShaderProgram.Issue.self) { try program.translate() }
        }
    }

    @Test func typedHelpersFollowReopenedTimeCableAndEditedInputs() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        float2 normalizedPoint(float2 p) {
            return p / iResolution.xy;
        }
        bool early() { return time < opacity; }
        half4 shade(bool useTint, float2 p, half3 left, half3 right) {
            if (useTint) return tint;
            float x = normalizedPoint(p).x;
            half3 rgb = right;
            if (x < 0.5) rgb = left;
            return half4(rgb, 1);
        }
        half4 main(float2 p) {
            return shade(early(), p, half3(0, 0, 1), half3(1, 0, 0));
        }
        """)
    }

    @Test func helperColorsRemainVectorsUntilMainReturns() throws {
        var program = try OrigamiShaderProgram("""
        half4 packedChannels(float sampleValue) { return half4(sampleValue, 0, 0, 0.25); }
        float unpackRed(float4 channels) { return channels.r * 4; }
        half4 main(float2 p) {
            float x = unpackRed(packedChannels(0.25));
            return half4(0, 1 - abs(x - 1), 0, 1);
        }
        """)
        let source = try program.translate()
        #expect(!source.contains("packedChannels"))
        #expect(!source.contains("sampleValue"))
        #expect(ShaderCompiler.error(in: source) == nil)
        let picture = ViewerSnapshot.bitmap(of: ShaderViewTests.document(source))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 45, 70), [0, 255, 0]))
    }

    @Test func reopenedHelpersMirrorAndRecolorPremultipliedChildPixels() throws {
        let source = """
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 readChild(float2 point) { return iImage1.eval(point); }
        half4 mirror(float2 point) {
            half4 c = readChild(float2(iResolution.x - point.x, point.y));
            return half4(c.b, c.r * opacity, c.g, c.a);
        }
        half4 main(float2 p) {
            half4 c = mirror(p);
            return half4(c.r, c.g, c.a, 1);
        }
        """
        let (package, _) = try OrigamiImport.load(Self.file(source: source), sourceProfile: .sRGB)
        let shader = try #require(package.document.screen.children.first?.shader)
        var square = Layer.new(.view, name: "Square")
        square.properties[.size] = .size(.init(width: 50, height: 50))
        square.properties[.fill] = .color(.init(red: 1, green: 0, blue: 0, alpha: 0.5))
        var view = Layer.new(.shader, name: "Mirror")
        view.shader = shader
        view.properties[.position] = .point(.init(x: 20, y: 20))
        view.properties[.size] = .size(.init(width: 100, height: 100))
        view.properties[.fill] = .color(.clear)
        view.children = [square]
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(.init(width: 200, height: 200))
        screen.children = [view]
        let document = PaperModel.Document(screen: screen)
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let use = try #require(reopened.screen.children.first?.shader)
        #expect(use.origamiSource == source)
        #expect(ShaderSource.interface(of: use.source).readsContent)
        #expect(ShaderCompiler.error(in: use.source) == nil)
        let picture = ViewerSnapshot.bitmap(of: reopened)
        // Half red × 0.75 becomes green; blue reports the sampled alpha.
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 100, 35), [0, 96, 128]))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 35, 35), [0, 0, 0]))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 100, 100), [0, 0, 0]))
    }

    @Test func invalidHelperChildAccessStaysInertAfterReopening() throws {
        for sample in [
            "iImage2.eval(p)", "tint.eval(p)", "iImage1.sample(p)", "iImage1(p)", "iImage1",
            "iImage1.eval()", "iImage1.eval(p.x)", "iImage1.eval(tint)", "iImage1.eval(true)",
            "iImage1.eval(p, p)", "iImage1.eval(p).eval(p)", "childPixel(p)",
        ] {
            try checkInert("return f(p);", helpers: "half4 f(float2 p) { return \(sample); }")
        }
        try checkInert("return f(p);", helpers: "half4 f(float2 iImage1) { return iImage1.eval(iImage1); }")
        try checkInert("return tint;", helpers: "uniform shader other; half4 f(float2 p) { return other.eval(p); }")
        let fanout = (1...8).map { "half4 f\($0)(float2 p) { return f\($0 - 1)(p) + f\($0 - 1)(p); }" }.joined()
        try checkInert("return f8(p);", helpers: "half4 f0(float2 p) { return iImage1.eval(p); }" + fanout)
    }

    @Test func invalidHelperDefinitionsStayInertAfterReopening() throws {
        for declaration in [
            "float f(float x) { return f(x); }",
            "float f() { return g(); } float g() { return f(); }",
            "float f() { return g(); } float g() { return 1; }",
            "float f(float x);", "float f() { return 1; } float f(float x) { return x; }",
            "float sin(float x) { return x; }", "float time() { return 1; }",
            "float f(float x, float x) { return x; }", "float f(float time) { return time; }",
            "float f(out float x) { return x; }", "float f(float x) { x += 1; return x; }",
            "float f() { time = 2; return time; }", "float f() { return p.x; }",
            "float f() { if (true) return 1; }", "float f() { if (true) return 1; else return tint; }",
            "bool f() { return 1; }", "float f() { return true; }",
            "float f() { while (true) {} return 1; }",
            "float f() { return arbitraryCall(time); }", "float f() { return 1; discard_fragment(); }",
            "#define f() 1", "float f() { return 1; } kernel void injected() {}",
            "float f(float a, float b, float c, float d, float e) { return a; }",
        ] {
            try checkInert("return tint;", helpers: declaration)
        }
        try checkInert("return tint; } float f() { return 1;")
    }

    @Test func invalidHelperCallsAndLeakedScopesStayInert() throws {
        let helper = "half4 f(float2 point, bool visible) { half4 c = tint; return visible ? c : half4(point, 0, 1); }"
        for body in [
            "return f(p);", "return f(p, true, 1);", "return f(true, p);", "return f(time, true);",
            "return f(p, time);", "return f(point, true);", "return c;", "return f(p, true).rgb;",
            "float f = 0; return tint;",
        ] {
            try checkInert(body, helpers: helper)
        }
    }

    @Test func helperBudgetsIncludeUnusedBodiesAndTransitiveCalls() throws {
        let chain = "float f0() { return 1; }" + (1..<16).map { "float f\($0)() { return f\($0 - 1)(); }" }.joined()
        var program = try OrigamiShaderProgram(chain + "half4 main(float2 p) { return half4(f15(), 0, 0, 1); }")
        let picture = ViewerSnapshot.bitmap(of: ShaderViewTests.document(try program.translate()))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 45, 70), [255, 0, 0]))
        try checkInert("return tint;", helpers: chain + "float f16() { return 1; }")
        let locals = (0..<64).map { "float v\($0) = 1;" }.joined()
        try checkInert("float x = 0; return tint;", helpers:
            "float f() { \(locals) return 1; } float g() { \(locals) return 1; }")
        let sum = String(repeating: "time + ", count: 255) + "time"
        try checkInert("return tint;", helpers: "float f() { return \(sum); } float g() { return \(sum); }")
        let fanout = (1...9).map { "float f\($0)(float x) { return f\($0 - 1)(x) + f\($0 - 1)(x); }" }.joined()
        try checkInert("return half4(f9(time));", helpers: "float f0(float x) { return x; }" + fanout)
    }

    @Test func invalidPeriodicAndAngularOverloadsStayInert() throws {
        for expression in [
            "mod(p)", "mod(time, p)", "mod(p, tint.rgb)", "atan(p, time)", "atan(time, p)",
            "atan(p, tint.rgb)", "degrees(p, p)",
        ] {
            try checkInert("return half4(\(expression).x);")
        }
        for expression in [
            "mod(time, opacity, time)", "atan(time, opacity, time)", "radians(time, opacity)",
            "inversesqrt(time, opacity)", "mod(true, time)",
            String(repeating: "mod(", count: 32) + "time" + String(repeating: ", 1)", count: 32),
        ] {
            try checkInert("return half4(\(expression));")
        }
    }

    @Test func middleArmCanFallThroughPastReturningSiblings() throws {
        try checkTimedColors("""
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        half4 main(float2 p) {
            float3 rgb = float3(0);
            if (time < opacity) return tint;
            else if (p.x < iResolution.x * 0.5) { rgb = float3(0, 0, 1); }
            else return half4(1, 0, 0, 1);
            return half4(rgb, 1);
        }
        """)
    }

    private func checkTimedColors(_ source: String) throws {
        let (package, _) = try OrigamiImport.load(Self.file(source: source), sourceProfile: .sRGB)
        let reopened = try PaperModel.Document.decode(from: package.document.encoded())
        let store = DocumentStore(package: .init(document: reopened))
        let layer = try #require(store.document.screen.children.first)
        let node = try #require(store.viewNode(for: layer.id))
        store.setLiteral(.number(0.25), node: node.id, port: "shader.opacity")
        store.setLiteral(.color(.init(red: 0, green: 1, blue: 0)), node: node.id, port: "shader.tint")
        let saved = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(saved.layer(layer.id)?.shader?.origamiSource == source)
        #expect(saved.graph.connections.map(\.to) == [.init(node: node.id, port: "shader.time")])
        let runtime = Runtime(document: saved)
        runtime.tick(dt: 0)
        let start = try #require(runtime.resolvedLayer(layer.id)?.shader)
        let first = ViewerSnapshot.bitmap(of: ShaderViewTests.document(start.source, inputs: start.values))
        #expect(ShaderViewTests.near(ShaderViewTests.color(first, 45, 70), [0, 255, 0]))
        #expect(ShaderViewTests.near(ShaderViewTests.color(first, 95, 70), [0, 255, 0]))
        runtime.advance(seconds: 0.5)
        let later = try #require(runtime.resolvedLayer(layer.id)?.shader)
        let split = ViewerSnapshot.bitmap(of: ShaderViewTests.document(later.source, inputs: later.values))
        #expect(ShaderViewTests.near(ShaderViewTests.color(split, 45, 70), [0, 0, 255]))
        #expect(ShaderViewTests.near(ShaderViewTests.color(split, 95, 70), [255, 0, 0]))
    }

    @Test func invalidOrExcessiveGuardsAreInertAfterReopening() throws {
        for body in [
            "if (time) return tint; return tint;",
            "if (true) return p; return tint;",
            "if (false) return arbitraryCall(p); return tint;",
            "if (true) { return tint; discard_fragment(); } return tint;",
            "if (true) { return tint; return tint;",
            "if (true) return tint; else return tint; return tint;",
            "if (true) if (false) return tint; return tint;",
            "if (true) return tint;",
            "bool false = true; return tint;",
            String(repeating: "if (false) return tint;", count: 129) + "return tint;",
        ] {
            try checkInert(body)
        }
    }

    @Test func invalidBranchScopesTypesAndControlFlowAreInert() throws {
        for body in [
            "if (true) return tint; else if (false) return tint;",
            "if (true) return tint; else if (p) return tint; else return tint;",
            "if (true) return tint; else { if (false) return tint; }",
            "if (true) return tint; else { float x = 1; }",
            "if (true) return tint; else return p;",
            "if (true) return tint; else { return arbitraryCall(p); }",
            "if (true) return tint; else return tint; else return tint;",
            "if (true) { float x = 1; float x = 2; return tint; } else return tint;",
            "if (true) { float time = 1; return tint; } else return tint;",
            "float x = 1; if (true) { float x = 2; return tint; } return tint;",
            "if (true) { bool b = true; return tint; } else if (b) return tint; else return tint;",
            "if (true) { half4 c = tint; return c; } else return c;",
            "if (true) { half4 c = tint; return c; } return c;",
            "if (true) { const half4 c = tint; c = half4(0); return c; } return tint;",
            "if (true) return tint; else { bool b = time; return tint; }",
            "if (true) return tint; else { while (true) {} return tint; }",
        ] {
            try checkInert(body)
        }
    }

    @Test func invalidAssignmentsAndIncompletePathsStayInert() throws {
        for body in [
            "time = 1; return tint;",
            "if (true) tint = half4(0); return tint;",
            "p = float2(0); return tint;",
            "iResolution = float3(1); return tint;",
            "iImage1 = tint; return tint;",
            "const bool b = true; if (false) { b = false; } return tint;",
            "if (true) { float x = 1; } else { x = 2; } return tint;",
            "if (true) { half4 c = tint; } c = tint; return tint;",
            "half4 c = tint; c = p; return c;",
            "float x = 1; x = true; return tint;",
            "bool b = true; b = time; return tint;",
            "half4 c = tint; c = arbitraryCall(p); return c;",
            "half4 c = tint; if (c = tint) c = tint; return c;",
            "half4 c = tint; if (true) { c = tint } return c;",
            "half4 c = tint; if (true) return tint; else if (false) c = tint; else return c;",
            "half4 c = tint; if (true) { c = tint; } else { return c; }",
            "half4 c = tint; if (true) { return c; } else return tint; c = tint; return c;",
        ] {
            try checkInert(body)
        }
    }

    @Test func invalidCompoundAndSwizzleWritesStayInert() throws {
        for statement in [
            "time += 1;", "tint.r = 1;", "p.xy *= 2;", "iResolution.x /= 2;",
            "const half4 v = tint; v.rg += p;", "const float x = 1; x -= 1;",
            "if (true) { half4 v = tint; } else v.rgb = tint.rgb;",
            "bool b = true; b += false;", "float x = 1; x.x = 1;", "float x = 1; x *= p;",
            "float2 v = p; v.z = 1;", "c.xr = p;", "c.rr = p;", "c.xyx *= tint.rgb;",
            "c.xy.x = 1;", "c.rgb = 1;", "c.r += p;", "c.xy /= tint;", "c -= true;",
            "c.r + = 1;", "c.xy / /**/ = 2;", "c *= ;", "c += arbitraryCall(p);",
            "if (c.r += 1) c = tint;", "c.r = c.g += 1;", "c.rgb += tint.rgb",
            String(repeating: "c.rgb += 1;", count: 128),
            String(repeating: "c.rgb += 1 + 2 + 3 + 4;", count: 103),
        ] {
            try checkInert("half4 c = tint; \(statement) return c;")
        }
    }

    @Test func assignmentAndConditionalBudgetsIncludeFallthroughArms() throws {
        func body(depth: Int, extra: Int) -> String {
            // One declaration, 16 conditionals and 111 assignments at the boundary.
            "half4 c = half4(0);" + String(repeating: "if (true) {", count: depth)
                + String(repeating: "c = tint;", count: 55)
                + "} else {" + String(repeating: "c = tint;", count: 56 + extra)
                + String(repeating: "}", count: depth) + "return c;"
        }
        var program = try OrigamiShaderProgram("uniform half4 tint; half4 main(float2 p) { \(body(depth: 16, extra: 0)) }")
        let picture = ViewerSnapshot.bitmap(of: ShaderViewTests.document(try program.translate(),
            inputs: ["tint": .color(.init(red: 0, green: 1, blue: 0))]))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 45, 70), [0, 255, 0]))
        try checkInert(body(depth: 16, extra: 1))
        try checkInert(body(depth: 17, extra: -1))
        let condition = String(repeating: "false || ", count: 512) + "true"
        try checkInert("half4 c = tint; if (\(condition)) { c = half4(0); } return c;")
    }

    @Test func branchBudgetsApplyAcrossSiblingScopes() throws {
        let declarations = (0..<64).map { "float v\($0) = 1;" }.joined()
        let sum = String(repeating: "time + ", count: 256) + "1"
        try checkInert("if (true) { \(declarations) return tint; } else { \(declarations) return tint; }")
        try checkInert("if (true) return half4(\(sum)); else return half4(\(sum));")
        try checkInert(String(repeating: "if (true) return tint; else ", count: 129) + "return tint;")
        try checkInert(String(repeating: "if (true) { ", count: 33) + "return tint;"
            + String(repeating: "} else return tint;", count: 33))
    }

    @Test func bareReturnsFinishAnElseIfChainWithAFallback() throws {
        var program = try OrigamiShaderProgram("""
        half4 main(float2 p) {
            if (p.x < 0) return half4(0);
            else if (p.x < iResolution.x * 0.5) return half4(0, 1, 0, 1);
            if (p.x > 0) return half4(1, 0, 0, 1); else return half4(0);
        }
        """)
        let picture = ViewerSnapshot.bitmap(of: ShaderViewTests.document(try program.translate()))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 45, 70), [0, 255, 0]))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 95, 70), [255, 0, 0]))
    }

    @Test func conditionalBoundariesAndVectorSwizzles() throws {
        var program = try OrigamiShaderProgram("""
        half4 main(float2 p) {
            float x = p.x / iResolution.x;
            float2 pair = (x >= 0.5 ? float3(1, 0, 0) : float3(0, 1, 0)).rg;
            return half4(pair, pair.r == 1 ? 1 : x > 0.5 ? 1 : 0, 1);
        }
        """)
        let picture = ViewerSnapshot.bitmap(of: ShaderViewTests.document(try program.translate()))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 45, 70), [0, 255, 0]))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 95, 70), [255, 0, 255]))
    }

    @Test func invalidChoicesAreInertEvenWithValidUniformMetadata() throws {
        for expression in [
            "time ? tint : tint", "p < p ? tint : tint", "0 < time < 1 ? tint : tint",
            "time == 0 ? tint : p", "time > 0 ? tint : 0", "time >= 0 ? tint : arbitraryCall(p)",
            "time > 0 ? tint", "time < 0 ? : tint", "time != 0 ? tint : tint; discard_fragment()",
            "half4(time < 1)", "half4(-(time < 1))", "half4(sin(time < 1))",
            "half4((time < 1) + 1)", "time-- > 0 ? tint : tint",
            "true && time ? tint : tint", "p || false ? tint : tint", "!time < 1 ? tint : tint",
            "true | false ? tint : tint", "false & true ? tint : tint", "true || ? tint : tint",
            "half4(true)", "half4(false + 1)", "true == 1 ? tint : tint",
            String(repeating: "!", count: 32) + "true ? tint : tint",
            String(repeating: "false || ", count: 512) + "true ? tint : tint",
            String(repeating: "time < 1 ? tint : ", count: 33) + "tint",
        ] {
            try checkInert("return \(expression);")
        }
    }

    private func checkInert(_ body: String, helpers: String = "") throws {
        let source = """
        uniform float time;
        layout(color) uniform half4 tint;
        uniform float opacity;
        \(helpers)
        half4 main(float2 p) { \(body) }
        """
        let (package, warnings) = try OrigamiImport.load(Self.file(source: source))
        #expect(warnings.contains { $0.contains("could not run") }, "\(source)")
        let saved = try PaperModel.Document.decode(from: package.document.encoded())
        let shader = try #require(saved.screen.children.first?.shader)
        #expect(shader.origamiSource == source)
        #expect(ShaderSource.interface(of: shader.source).error != nil)
        #expect(saved.graph.connections.isEmpty)
    }

    @Test func defaultGradientUsesPixelCoordinatesAndChildSamplingUsesTheLayerImage() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2]
        graph.patches[1] = .init(builtin: 7025, prototype: "builtin.layer.shader", name: "", inputs: [], outputs: [])
        let sample = "half4 main(float2 p) { return iImage1.eval(p); }"
        graph.patches[2] = .init(builtin: 7025, prototype: "builtin.layer.shader", name: "Child", inputs: [
            .init(id: 21, name: "_skslShaderSource", defaultValue: .text(sample), tag: 14001),
        ], outputs: [])
        try graph.createNodes()
        let gradient = try #require(graph.layers[1]?.shader)
        let child = try #require(graph.layers[2]?.shader)
        #expect(!ShaderSource.interface(of: gradient.source).readsContent)
        #expect(ShaderSource.interface(of: child.source).readsContent)
        let picture = ViewerSnapshot.bitmap(of: ShaderViewTests.document(gradient.source))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 45, 95), [65, 193, 0]))
        let blue = ShaderViewTests.document(child.source, fill: .init(red: 0, green: 0, blue: 1))
        #expect(ShaderViewTests.near(ShaderViewTests.color(ViewerSnapshot.bitmap(of: blue), 60, 60), [0, 0, 255]))
    }

    @Test func metadataDefaultsAndStoredValuesUseTheNamedSlots() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        let source = """
        uniform float2 center;
        uniform int rings;
        half4 main(float2 p) {
            float r = distance(p / iResolution.xy, center);
            return half4(float3(fract(r * float(rings))), 1);
        }
        """
        let metadata = #"[{"name":"rings","type":"int","defaultValue":[3]},{"name":"center","type":"float2","defaultValue":[0.25,0.5]}]"#
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7025, prototype: "builtin.layer.shader", name: "Rings", inputs: [
            .init(id: 11, name: "_skslShaderSource", defaultValue: .text(source), tag: 14001),
            .init(id: 12, name: "_shaderUniforms", defaultValue: .text(metadata), tag: 14003),
            .init(id: 13, name: "Size", defaultValue: .number(3), type: 6, tag: 14100),
            .init(id: 14, name: "Position", type: 1, tag: 14101),
        ], outputs: [])
        graph.values[13] = .number(7)
        try graph.createNodes()
        let shader = try #require(graph.layers[1]?.shader)
        #expect(shader.inputs["rings"] == .number(7))
        #expect(shader.inputs["center"] == .point(.init(x: 0.25, y: 0.5)))
        #expect(graph.ports[1]?[13] == "shader.rings")
        #expect(graph.ports[1]?[14] == "shader.center")
        #expect(ShaderCompiler.error(in: shader.source) == nil)
    }

    @Test func incompatibleCodeAndStaleMetadataAreInertAfterReopening() throws {
        for source in ["#include <metal_stdlib>\nhalf4 main(float2 p) { return half4(1); }",
                       "half4 main(float2 p) { while (true) {} return half4(0); }",
                       "half4 main(float2 p) { return arbitraryCall(p); }",
                       "half4 main(float2 p) { return half4(1); }",
                       "half4 main(float2 p) { return half4(" + String(repeating: "-", count: 512) + "1); }"] {
            let (package, warnings) = try OrigamiImport.load(Self.file(source: source))
            #expect(warnings.contains { $0.contains("could not run") })
            let saved = try PaperModel.Document.decode(from: package.document.encoded())
            let use = try #require(saved.screen.children.first?.shader)
            #expect(use.origamiSource == source)
            #expect(ShaderSource.interface(of: use.source).error != nil)
            #expect(!use.source.contains("unsafeCache"))
            #expect(!use.source.contains(source))
            #expect(saved.graph.connections.isEmpty)
        }
    }

    /// A real ORGM graph with dynamic inputs in a different order from their tags.
    /// The display labels are not what binds a shader input to a declaration.
    private static func file(source: String = Self.source) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file(), graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        let hierarchy = b.table(2, [1]), children = b.vector(1), child = b.table(1, [0])
        b.link(b.slot(graph, 3), hierarchy)
        b.link(b.slot(hierarchy, 1), children)
        b.link(children + 4, child)
        b.number(b.slot(child, 0), 1, 8)
        let patches = b.vector(2), layer = b.table(6, [0, 1, 4, 5]), time = b.table(7, [0, 1, 6])
        b.link(b.slot(graph, 9), patches)
        b.link(patches + 4, layer)
        b.link(patches + 8, time)
        b.number(b.slot(layer, 0), 1, 8)
        b.number(b.slot(layer, 1), 7025, 2)
        let name = b.string("Sky")
        b.link(b.slot(layer, 4), name)
        b.number(b.slot(time, 0), 2, 8)
        b.number(b.slot(time, 1), 5000, 2)
        let inputs = b.vector(6), outputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        b.link(b.slot(time, 6), outputs)
        func port(_ location: Int, _ id: UInt64, _ tag: UInt64, _ name: String, _ type: UInt64) -> Int {
            let p = b.table(5, [0, 1, 2, 3, 4])
            b.link(location, p)
            b.number(b.slot(p, 0), id, 8)
            b.number(b.slot(p, 1), tag, 8)
            let label = b.string(name), info = OrigamiFixture.typeInfo(&b, type: type)
            b.link(b.slot(p, 2), label)
            b.link(b.slot(p, 3), info)
            return b.slot(p, 4)
        }
        let records = #"[{"name":"time","type":"float"},{"name":"tint","type":"float4","isColor":true},{"name":"opacity","type":"float"}]"#
        for (i, pair) in [("_skslShaderSource", source), ("_metalShaderSource", "kernel void unsafeCache() {}"), ("_shaderUniforms", records)].enumerated() {
            let location = port(inputs + 4 * (i + 1), 10 + UInt64(i), 14001 + UInt64(i), pair.0, 11)
            let value = b.table(9, [0, 8]), text = b.string(pair.1)
            b.link(location, value)
            b.number(b.slot(value, 0), 11, 1)
            b.link(b.slot(value, 8), text)
        }
        let opacity = port(inputs + 16, 13, 14102, "opacity", 0)
        let tint = port(inputs + 20, 14, 14101, "Color", 30)
        let clock = port(inputs + 24, 15, 14100, "Clock", 0)
        let output = port(outputs + 4, 20, 0, "Time", 0)
        let amount = OrigamiFixture.numberValue(&b, 0.75), zero = OrigamiFixture.numberValue(&b, 0)
        b.link(opacity, amount)
        b.link(clock, zero)
        b.link(output, zero)
        let color = b.table(21, [0, 20]), gradient = b.table(1, [0]), stops = b.vector(1), stop = b.table(5, [1])
        b.link(tint, color)
        b.number(b.slot(color, 0), 30, 1)
        b.link(b.slot(color, 20), gradient)
        b.link(b.slot(gradient, 0), stops)
        b.link(stops + 4, stop)
        for (i, channel) in [0.75, 0.25, 0.5, 1.0].enumerated() { b.number(b.slot(stop, 1 + i), channel.bitPattern, 8) }
        let cables = b.vector(1)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (2, 20), to: (1, 15))
        return b.data
    }
}
