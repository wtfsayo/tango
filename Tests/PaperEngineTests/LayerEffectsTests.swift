import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's layer effect patches and combiner (Engine/builtins/layer_effect_patches.cpp) and
/// a view's Effects (`LayerProperty.effects`): what each patch outputs, the order a chain
/// keeps through the combiner, and stored chains, switched-off entries and reopening.
@Suite struct LayerEffectsTests {
    private func effects(_ runtime: Runtime, _ node: NodeID, port: String = "effect") -> [LayerEffect] {
        LayerEffect.chain(runtime.outputValue(.init(node: node, port: port)) ?? .array([]))
    }

    private func output(of kind: LayerEffect.Kind, _ inputs: [String: Value] = [:]) -> [LayerEffect] {
        var graph = Graph()
        let node = graph.add(PatchNode(kind: kind.patchKind, inputs: inputs))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        return effects(runtime, node)
    }

    /// LayerEffectsDefaults: each patch's filter, input, default and range, held as
    /// initializeLayerEffectsForEvaluation holds it.
    @Test func eachPatchMakesOneEffectHeldToItsRange() {
        #expect(output(of: .blur) == [LayerEffect(filter: "CIGaussianBlur", input: "inputRadius", amount: 10)])
        #expect(output(of: .blur, ["radius": .number(250)]).map(\.amount) == [100])
        #expect(output(of: .blur, ["radius": .number(-4)]).map(\.amount) == [0])
        #expect(output(of: .brightness, ["brightness": .number(3)]) == [LayerEffect(filter: "CIColorControls", input: "inputBrightness", amount: 1)])
        #expect(output(of: .contrast) == [LayerEffect(filter: "CIColorControls", input: "inputContrast", amount: 1)])
        #expect(output(of: .contrast, ["contrast": .number(0)]).map(\.amount) == [0.25])
        #expect(output(of: .saturation, ["saturation": .number(5)]) == [LayerEffect(filter: "CIColorControls", input: "inputSaturation", amount: 2)])
        #expect(output(of: .sepia) == [LayerEffect(filter: "CISepiaTone", input: "inputIntensity", amount: 1)])
        #expect(output(of: .invert) == [LayerEffect(filter: "CIColorInvert", input: "inputImage", amount: 0)])
    }

    @Test func diamondParametersUseTheSourceTypesAndOmissionRules() throws {
        var graph = Graph()
        let gain = graph.add(PatchNode(kind: "origamiEDRGainEffect", inputs: ["amount": .number(13)]))
        let curves = graph.add(PatchNode(kind: "origamiCurvesEffect", inputs: [
            "redValues": .array([.number(1), .bool(true)]), "greenValues": .array([.number(0.3)]),
            "blueValues": .text("1"), "alphaValues": .array([]),
        ]))
        let blur = graph.add(PatchNode(kind: "origamiVariableBlurEffect", inputs: [
            "radius": .number(17), "maskImage": .text("mask.png"), "dither": .bool(true),
        ]))
        let offset = graph.add(PatchNode(kind: "origamiDisplacementMapEffect", inputs: [
            "amount": .number(4), "offset": .point(.init(x: 0.2, y: 0.6)),
        ]))
        let saved = try JSONEncoder().encode(Document(graph: graph))
        let runtime = Runtime(document: try JSONDecoder().decode(Document.self, from: saved))
        runtime.tick(dt: 0)
        #expect(effects(runtime, gain) == [LayerEffect(filter: "DiamondEDRGain", input: "inputAmount", amount: 10)])
        #expect(effects(runtime, curves) == [LayerEffect(filter: "DiamondCurves", input: "", amount: 0, parameters: [
            "inputGreenValues": .array([.number(0.3)]), "inputAlphaValues": .array([]),
        ])])
        #expect(effects(runtime, blur) == [LayerEffect(filter: "DiamondVariableBlur", input: "", amount: 17, parameters: [
            "inputMaskImage": .object(["type": .number(7), "id": .text("mask.png")]), "inputDither": .bool(true),
        ])])
        #expect(effects(runtime, offset) == [LayerEffect(filter: "DiamondDisplacementMap", input: "", amount: 4, parameters: [
            "inputOffset": .object(["X": .number(0.2), "Y": .number(0.6)]),
        ])])
    }

    /// Hard Edges adds `inputHardEdges` to the blur only when it is on.
    @Test func hardEdgesAddsItsParameter() {
        let hard = output(of: .blur, ["radius": .number(6), "hardEdges": .bool(true)])
        #expect(hard == [LayerEffect(filter: "CIGaussianBlur", input: "inputRadius", amount: 6, parameters: ["inputHardEdges": .bool(true)])])
        #expect(hard.first?.hardEdges == true)
        #expect(output(of: .blur, ["hardEdges": .bool(false)]).first?.parameters.isEmpty == true)
    }

    /// Hue-Rotate turns degrees into radians and then holds the radians to 0…360, so a
    /// negative angle turns nothing and a whole turn is 2π.
    @Test func hueRotateIsInRadiansAndNeverBelowZero() throws {
        let half = try #require(output(of: .hueRotate, ["angle": .number(180)]).first)
        #expect(abs(half.amount - .pi) < 1e-12)
        #expect(output(of: .hueRotate, ["angle": .number(-90)]).map(\.amount) == [0])
        let turns = try #require(output(of: .hueRotate, ["angle": .number(720)]).first)
        #expect(abs(turns.amount - 4 * .pi) < 1e-12)
        #expect(abs(LayerEffect.Kind.hueRotate.setting(of: half) - 180) < 1e-9)
    }

    /// The combiner chains its inputs in port order, each input's effects in their own
    /// order, and leaves out entries without a filter name. Reordering its cables reorders
    /// the chain the view draws.
    @Test func theCombinerKeepsPortOrderAndTheViewDrawsIt() throws {
        let view = Layer(kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        func document(blurFirst: Bool) -> Document {
            var graph = Graph()
            let blur = graph.add(PatchNode(kind: LayerEffect.Kind.blur.patchKind, inputs: ["radius": .number(4)]))
            let invert = graph.add(PatchNode(kind: LayerEffect.Kind.invert.patchKind))
            let combiner = graph.add(PatchNode(kind: LayerEffect.combinerKind, inputs: [
                "effects2": .array([.object(["filter": .text(""), "value": .number(1)]),
                                    LayerEffect(filter: "CISepiaTone", input: "inputIntensity", amount: 0.5, enabled: false).stored]),
            ], inputCount: 3))
            let patch = graph.add(PatchNode.view(of: view.id))
            graph.connect(from: .init(node: blur, port: "effect"), to: .init(node: combiner, port: blurFirst ? "effects0" : "effects1"))
            graph.connect(from: .init(node: invert, port: "effect"), to: .init(node: combiner, port: blurFirst ? "effects1" : "effects0"))
            graph.connect(from: .init(node: combiner, port: "effects"), to: .init(node: patch, port: LayerProperty.effects.rawValue))
            return Document(screen: Layer(kind: .screen, children: [view]), graph: graph)
        }
        for blurFirst in [true, false] {
            let original = document(blurFirst: blurFirst)
            let reopened = try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(original))
            for document in [original, reopened] {
                let runtime = Runtime(document: document)
                runtime.tick(dt: 0)
                let drawn = try #require(runtime.resolvedLayer(view.id))
                let chain = LayerEffect.chain(drawn.value(.effects))
                let kinds: [LayerEffect.Kind?] = blurFirst ? [.blur, .invert, .sepia] : [.invert, .blur, .sepia]
                #expect(chain.map(\.kind) == kinds)
                // The switched-off Sepia travels with the chain but is not drawn.
                #expect(chain.last?.enabled == false)
                #expect(LayerEffect.drawn(drawn.value(.effects), on: .view).map(\.kind) == Array(kinds.dropLast()))
            }
        }
    }

    /// A stored chain is the view's own: saved and reopened as it was, a switched-off entry
    /// included; cleared, the view has none. Screens are never filtered.
    @Test func aStoredChainSurvivesReopeningAndClearing() throws {
        let chain = [
            LayerEffect.Kind.saturation.effect(0),
            LayerEffect.Kind.blur.effect(3, hardEdges: true, enabled: false),
            LayerEffect(filter: "DiamondMeteor", input: "inputAmount", amount: 1),
        ]
        var view = Layer(kind: .view)
        view.set(.effects, LayerEffect.stored(chain))
        let document = Document(screen: Layer(kind: .screen, children: [view]))
        let reopened = try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
        let kept = try #require(reopened.screen.children.first)
        #expect(LayerEffect.chain(kept.value(.effects)) == chain)
        // Only what is on and drawable is applied: not the switched-off blur, not Meteor.
        #expect(LayerEffect.drawn(kept.value(.effects), on: .view) == [chain[0]])
        #expect(LayerEffect.drawn(kept.value(.effects), on: .video) == [chain[0]])
        #expect(LayerEffect.drawn(kept.value(.effects), on: .lottie) == [chain[0]])
        #expect(LayerEffect.drawn(kept.value(.effects), on: .screen).isEmpty)
        view.set(.effects, LayerEffect.stored([]))
        #expect(LayerEffect.drawn(view.value(.effects), on: .view).isEmpty)
        #expect(Layer(kind: .view).value(.effects) == .array([]))
    }

    @Test func theCombinerTakesTwoToAHundredInputs() {
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: LayerEffect.combinerKind)).inputs
        #expect(ports.map(\.id) == ["effects0", "effects1", "effects2", "effects3", "effects4"])
        #expect(PatchRegistry.standard.variableInputCount(for: PatchNode(kind: LayerEffect.combinerKind))?.range == 2...100)
        #expect(LayerEffect.Kind.allCases.map(\.builtin) == Array(UInt64(4029)...UInt64(4035)))
    }
}
