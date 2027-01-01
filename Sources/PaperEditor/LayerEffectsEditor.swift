import PaperEngine
import PaperModel
import SwiftUI

/// A change the Inspector makes to a view's Effects (`LayerProperty.effects`).
enum LayerEffectsEdit: Equatable {
    /// One more effect, last, at its patch's default.
    case add(LayerEffect.Kind)
    /// An effect's value port setting (degrees for Hue-Rotate), held as its patch holds it.
    case setting(Int, Double)
    case hardEdges(Int, Bool)
    /// Switches an effect off or on, keeping its place and amount.
    case enabled(Int, Bool)
    /// Moves an effect one place earlier (-1) or later (1) in the chain.
    case move(Int, by: Int)
    case remove(Int)
    case clear

    /// `value` with the change made. An index past the chain changes nothing.
    func applied(to value: Value) -> Value {
        var chain = LayerEffect.chain(value)
        switch self {
        case let .add(kind):
            chain.append(kind.effect(kind.control?.standard ?? 0))
        case let .setting(index, setting):
            guard chain.indices.contains(index), let kind = chain[index].kind else { return value }
            chain[index].amount = kind.effect(setting).amount
        case let .hardEdges(index, on):
            guard chain.indices.contains(index), chain[index].kind == .blur else { return value }
            chain[index].parameters["inputHardEdges"] = on ? .bool(true) : nil
        case let .enabled(index, on):
            guard chain.indices.contains(index) else { return value }
            chain[index].enabled = on
        case let .move(index, offset):
            let target = index + offset
            guard chain.indices.contains(index), chain.indices.contains(target) else { return value }
            chain.insert(chain.remove(at: index), at: target)
        case let .remove(index):
            guard chain.indices.contains(index) else { return value }
            chain.remove(at: index)
        case .clear:
            chain = []
        }
        return LayerEffect.stored(chain)
    }
}

/// The selected view's Effects: each filter in the order it is applied, with a box for
/// switching it off, its setting and a menu to move or remove it; and a menu to add one.
struct LayerEffectsEditor: View {
    let store: DocumentStore
    let layer: Layer

    private func apply(_ edit: LayerEffectsEdit) {
        store.setProperty(.effects, of: layer.id, to: edit.applied(to: layer.value(.effects)))
    }

    var body: some View {
        let chain = LayerEffect.chain(layer.value(.effects))
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(Array(chain.enumerated()), id: \.offset) { index, effect in
                HStack(spacing: 6) {
                    Toggle(isOn: Binding(get: { effect.enabled }, set: { apply(.enabled(index, $0)) })) {
                        Text(effect.kind?.name ?? effect.filter)
                            .lineLimit(1)
                            .foregroundStyle(effect.enabled && effect.kind != nil ? Color.primary : Color.secondary)
                    }
                    .toggleStyle(.checkbox)
                    .help(effect.kind == nil ? "Tango does not draw the \(effect.filter) filter."
                          : effect.enabled ? "Switch this effect off" : "Switch this effect on")
                    if let kind = effect.kind, kind.control != nil {
                        NumberField(label: nil, value: kind.setting(of: effect), width: 52) { apply(.setting(index, $0)) }
                            .help(kind.control?.name ?? "")
                    }
                    Menu {
                        if effect.kind == .blur {
                            Toggle("Hard Edges", isOn: Binding(get: { effect.hardEdges }, set: { apply(.hardEdges(index, $0)) }))
                        }
                        Button("Move Up") { apply(.move(index, by: -1)) }.disabled(index == 0)
                        Button("Move Down") { apply(.move(index, by: 1)) }.disabled(index == chain.count - 1)
                        Divider()
                        Button("Remove", role: .destructive) { apply(.remove(index)) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            HStack(spacing: 6) {
                Menu("Add Effect") {
                    ForEach(LayerEffect.Kind.allCases) { kind in
                        Button(kind.name) { apply(.add(kind)) }
                    }
                }
                .fixedSize()
                if !chain.isEmpty {
                    Button("Clear") { apply(.clear) }
                        .buttonStyle(.borderless)
                }
            }
        }
    }
}
