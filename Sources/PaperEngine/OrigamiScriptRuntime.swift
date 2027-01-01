/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// Adapted from Diamond's xplat/diamond/jscore (jsi_origami_defines.cpp, jsi_runtime.cpp,
// jsi_port_commands.cpp, jsi_engine_interop.cpp, jsi_time_manager.cpp, script_utils.cpp,
// jsiconsole/IJSLogger.cpp) and Engine/Engine/builtins/JavascriptPatch.cpp. See
// LICENSE-Origami. Changes from the original: ported from C++/Hermes/JSI to Swift and
// JavaScriptCore with Tango's time limit; the core script's comments were removed and its
// `Image` glue replaced by a constructor that throws; the native timer, console and
// port-command hosts are rewritten in JavaScript and Swift; `Http`, `Base64` and images
// are refused; each patch has its own context; pulse outputs last one frame; values are
// converted to Tango's port types; loops, JSON and console output are bounded.

import Foundation
import JavaScriptCore
import PaperModel

/// Runs a script brought over from an Origami document: a JavaScript patch, or the script
/// Origami's editor wrote for a Math Expression. The script is Origami's own, written
/// against its `Patch`, `PatchInput` and `PatchOutput` classes; the ports are the ones the
/// document archived (`OrigamiScript`), so nothing here runs when a document is read or a
/// patch is shown, only when a prototype plays.
///
/// It follows Origami's JavaScript runtime (`xplat/diamond/jscore/jscore/jsi_runtime.cpp`,
/// `jsi_origami_defines.cpp`, `jsi_port_commands.cpp`, `jsi_time_manager.cpp`, and
/// `Engine/Engine/builtins/JavascriptPatch.cpp`) with these differences, all for a
/// prototype that runs in Tango:
/// - each patch has a context of its own, so timers and globals are never shared between patches;
/// - `Http.request`, `Base64.encode`/`decode` and `Image` are not available: each says so;
/// - a pulse output is on for the one frame it fires, as every pulse in Tango is;
/// - a value an output's Tango type cannot hold is converted as Tango converts values.
final class OrigamiScriptRuntime: @unchecked Sendable {
    typealias Report = Script.Instance.Report

    private let source: String
    private let schema: OrigamiScript
    private let report: Report

    private var context: JSContext?
    private var watchdog: Script.Watchdog?
    private var host: JSValue?
    private var patch: JSValue?
    private var thrown: JSValue?

    private var loaded = false
    /// Stopped for good: an empty script, or one that ran too long.
    private var stopped = false
    private var loopAware = false
    private var alwaysEvaluates = false

    /// The script's port tags, bound to the archived slots.
    private var inputSlot: [Int: Int] = [:]
    private var outputSlot: [Int: Int] = [:]
    private var inputType: [OrigamiType?]
    private var outputType: [OrigamiType?]

    private var inputs: [[Value]]
    private var previousInputs: [[Value]]?
    private var dirty: [Bool]
    private var outputs: [[Value]]
    private var pending: [Int: [Value]] = [:]
    private var activeLoopCount = 1
    /// The loop count of the frame before, which makes a new loop index dirty.
    private var frameLoopCount = 0
    /// The loop count the outputs were last sized for (`JavascriptPatchState.previousLoopCount`).
    private var patchLoopCount = 1
    private var pulseEndTags: Set<Row> = []
    private var pulsedThisRun: Set<Row> = []
    private var pendingTimers = false
    private var linesThisRun = 0
    private var diagnosed: Set<String> = []

    private struct Row: Hashable {
        var output: Int
        var index: Int
    }

    /// An Origami type and subtype, as a script's `types` table names them.
    struct OrigamiType: Hashable {
        var type: Int
        var subtype: Int

        static let float = 0, vec2 = 1, vec3 = 2, vec4 = 3, boolean = 5, integer = 6
        static let image = 7, string = 11, unstructured = 13, rawData = 28, color = 30
        var isPulse: Bool { type == Self.boolean && subtype == 1 }

        /// The type a Tango port of `type` was imported from, for choosing among a
        /// script's variants.
        init(tango type: PortType) {
            switch type {
            case .number: self.init(type: 0, subtype: 0)
            case .bool: self.init(type: 5, subtype: 0)
            case .pulse: self.init(type: 5, subtype: 1)
            case .text: self.init(type: 11, subtype: 0)
            case .color: self.init(type: 30, subtype: 0)
            case .point: self.init(type: 1, subtype: 1)
            case .size: self.init(type: 1, subtype: 2)
            case .array, .json: self.init(type: 13, subtype: 0)
            }
        }

        init(type: Int, subtype: Int) {
            self.type = type
            self.subtype = subtype
        }
    }

    /// Origami's `LoopMaxCount`: no loop is longer.
    static let mostRows = StandardPatches.origamiLoopLimit
    /// Lines a script may log in one frame.
    static let mostLines = 50

    init(source: String, schema: OrigamiScript, report: @escaping Report) {
        self.source = source
        self.schema = schema
        self.report = report
        inputType = Array(repeating: nil, count: schema.inputs.count)
        outputType = Array(repeating: nil, count: schema.outputs.count)
        inputs = schema.inputs.map { [$0.defaultValue] }
        dirty = Array(repeating: true, count: schema.inputs.count)
        outputs = schema.outputs.map { [$0.defaultValue] }
    }

    deinit {
        // The context holds functions that call back here; let go of them first.
        context?.exceptionHandler = nil
    }

    // MARK: Running

    /// One frame of the patch: one array of rows per archived input, in order, and the
    /// same back per archived output.
    func run(inputs given: [[Value]], dt: Double, time: Double) -> (outputs: [[Value]], wantsNextFrame: Bool) {
        var rows = Array(given.prefix(schema.inputs.count))
        while rows.count < schema.inputs.count { rows.append([schema.inputs[rows.count].defaultValue]) }
        if let previousInputs {
            // A pulse is an event each frame it is on, so one on two frames running is two.
            dirty = zip(schema.inputs, zip(rows, previousInputs)).map { slot, pair in
                pair.0 != pair.1 || (slot.type == .pulse && pair.0.contains { $0.pulseValue })
            }
        } else {
            dirty = Array(repeating: true, count: rows.count)
        }
        let anyDirty = previousInputs == nil || dirty.contains(true)
        inputs = rows
        let loopCount = min(max(1, rows.map(\.count).max() ?? 1), Self.mostRows)
        let before = outputs
        linesThisRun = 0
        pulsedThisRun = []
        defer {
            previousInputs = rows
            frameLoopCount = loopCount
        }

        // A script that failed to load is tried again when an input changes, as Origami
        // evaluates the patch again only then.
        if !stopped, !loaded, anyDirty { load() }
        if loaded, !stopped { frame(loopCount: loopCount, anyDirty: anyDirty, dt: dt) }

        var fired = false
        let shown = outputs.enumerated().map { output, loop -> [Value] in
            guard schema.outputs[output].type == .pulse else { return loop }
            return loop.enumerated().map { index, value in
                let was = index < before[output].count && before[output][index].pulseValue
                let on = value.pulseValue && (!was || pulsedThisRun.contains(Row(output: output, index: index)))
                if on { fired = true }
                return .pulse(on)
            }
        }
        let running = loaded && !stopped
        return (shown, fired || running && (alwaysEvaluates || pendingTimers))
    }

    private func frame(loopCount: Int, anyDirty: Bool, dt: Double) {
        let hadTimers = pendingTimers
        let shouldEvaluate = anyDirty || alwaysEvaluates
        let turnsPulsesOff = !pulseEndTags.isEmpty
        if shouldEvaluate { evaluate(loopCount: loopCount) }
        if shouldEvaluate || turnsPulsesOff, !loopAware { patchLoopCount = loopCount }
        // Timers follow frame time, and run without running `evaluate` again.
        if !stopped, hadTimers || pendingTimers, let tick = host?.objectForKeyedSubscript("tick") {
            activeLoopCount = loopCount
            pending = [:]
            enter("Timer Callback Error") { tick.call(withArguments: [dt.isFinite ? max(dt, 0) : 0]) }
            flush()
        }
    }

    private func evaluate(loopCount: Int) {
        guard let host, let patch, let evaluate = host.objectForKeyedSubscript("evaluate") else { return }
        activeLoopCount = loopAware ? 1 : loopCount
        pending = [:]
        if !loopAware, activeLoopCount != patchLoopCount {
            for output in outputs.indices { pending[output] = sized(outputs[output], output: output) }
        }
        // A pulse lasts until the next evaluation.
        for row in pulseEndTags { store(off(row.output), output: row.output, index: row.index) }
        pulseEndTags = []
        enter("JavaScript Evaluation Error") {
            evaluate.call(withArguments: [patch, loopAware, activeLoopCount])
        }
        flush()
    }

    private func off(_ output: Int) -> Value {
        schema.outputs[output].type == .pulse ? .pulse(false) : tango(.bool(false), output: output)
    }

    private func flush() {
        for (output, loop) in pending { outputs[output] = loop }
        pending = [:]
    }

    /// Runs script code with the time limit. One that runs past it is stopped for good,
    /// as a JavaScript patch is: running it again would stall every frame.
    private func enter(_ label: String, _ body: () -> Void) {
        guard !stopped, let watchdog else { return }
        thrown = nil
        let cutOff = watchdog.run(body)
        if cutOff {
            stop(Script.tooLong)
            return
        }
        if let error = thrown {
            guard let text = described(error) else { return }
            report("\(label): \(text)", true)
        }
        var count = 0
        thrown = nil
        if watchdog.run({ count = Int(host?.objectForKeyedSubscript("pending")?.call(withArguments: [])?.toInt32() ?? 0) }) {
            stop(Script.tooLong)
            return
        }
        pendingTimers = count > 0
    }

    private func stop(_ message: String) {
        stopped = true
        pendingTimers = false
        pulseEndTags = []
        report(message, true)
    }

    /// What a thrown value says, read with the time limit: its `message`, `stack` and
    /// `toString` can be the script's own code. nil when reading it ran too long.
    private func described(_ error: JSValue) -> String? {
        thrown = nil
        var text = ""
        if let watchdog, watchdog.run({ text = Self.describe(error) }) {
            stop(Script.tooLong)
            return nil
        }
        thrown = nil
        return text
    }

    /// `JSError::getMessage()` and `getStack()`, as Origami writes them.
    static func describe(_ error: JSValue) -> String {
        var message = error.toString() ?? ""
        var stack = ""
        if error.isObject {
            if let text = error.objectForKeyedSubscript("message"), text.isString { message = text.toString() }
            if let trace = error.objectForKeyedSubscript("stack"), trace.isString { stack = trace.toString() }
        }
        return message + ":" + stack
    }

    // MARK: Loading

    private func load() {
        if source.isEmpty {
            stopped = true
            report("Unknown error loading Javascript script.", true)
            return
        }
        let prepared = Self.prepare(source)
        if let error = Self.syntaxError(prepared) {
            report(error, true)
            return
        }
        guard let context = JSContext() else {
            report("Unable to create Javascript runtime.", true)
            return
        }
        let watchdog = Script.Watchdog(context)
        context.exceptionHandler = { [weak self] _, exception in self?.thrown = exception }
        context.evaluateScript(Self.core)
        let command: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> JSValue = { [weak self] command, tag, value, index in
            guard let self, let context = JSContext.current() else { return JSValue(undefinedIn: JSContext.current()) }
            let saved = self.thrown
            self.thrown = nil
            let result = self.portCommand(command, tag, value, index, in: context)
            // What a getter threw while a value was read goes on to the script, as it does in Origami.
            if let error = self.thrown { context.exception = error }
            self.thrown = saved
            return result
        }
        let say: @convention(block) (Int32, String) -> Void = { [weak self] level, text in
            self?.say(level, text)
        }
        context.setObject(command, forKeyedSubscript: "__tg_command" as NSString)
        context.setObject(say, forKeyedSubscript: "__tg_say" as NSString)
        guard thrown == nil,
              let host = context.evaluateScript("__tg_install(__tg_command, __tg_say)"), host.isObject
        else {
            report("Unable to create Javascript runtime.", true)
            return
        }
        context.evaluateScript("delete globalThis.__tg_command; delete globalThis.__tg_say;")
        self.context = context
        self.watchdog = watchdog
        self.host = host

        thrown = nil
        var returned: JSValue?
        var cutOff = watchdog.run { returned = context.evaluateScript(Self.wrap(prepared.text)) }
        if cutOff { return stop(Script.tooLong) }
        if let error = thrown {
            guard let text = described(error) else { return }
            return fail("JS Error: " + text)
        }
        guard let returned, returned.isObject else { return fail("The script must return a Patch Object") }

        // Which ports the script declares, how they bind to the archived slots, and which
        // of its variants the archived slots were.
        var declared: Declared?
        var verdict: JSValue?
        cutOff = watchdog.run {
            guard let raw = Declared(host.objectForKeyedSubscript("describe")?.call(withArguments: [returned])) else { return }
            let preferred = preferredVariant(raw)
            let variant: Any = preferred.map { [$0.type, $0.subtype] as Any } ?? NSNull()
            verdict = host.objectForKeyedSubscript("verify")?.call(withArguments: [returned, variant])
            guard thrown == nil else { return }
            declared = Declared(host.objectForKeyedSubscript("describe")?.call(withArguments: [returned]))
        }
        if cutOff { return stop(Script.tooLong) }
        if let error = thrown {
            guard let text = described(error) else { return }
            return fail("JS Error: " + text)
        }
        if let verdict, !verdict.isUndefined {
            return fail(verdict.isString ? verdict.toString() : "Unknown error loading Javascript script.")
        }
        guard let declared else { return fail("Unknown error loading Javascript script.") }

        patch = returned
        loopAware = declared.loopAware
        alwaysEvaluates = declared.alwaysEvaluates
        bind(declared)
        for warning in declared.warnings { report(warning, false) }
        loaded = true
        enter("JavaScript Evaluation Error") {}
    }

    private func fail(_ message: String) {
        context?.exceptionHandler = nil
        context = nil
        watchdog = nil
        host = nil
        report(message, true)
    }

    /// The ports a script declared, read as plain data.
    private struct Declared {
        struct Port {
            var tag: Int
            var type: OrigamiType?
        }

        var inputs: [Port?]
        var outputs: [Port?]
        var loopAware: Bool
        var alwaysEvaluates: Bool
        var warnings: [String]

        init?(_ value: JSValue?) {
            guard let value, value.isString,
                  let object = try? JSONSerialization.jsonObject(with: Data(value.toString().utf8)) as? [String: Any]
            else { return nil }
            func ports(_ key: String) -> [Port?] {
                (object[key] as? [Any] ?? []).map { item in
                    guard let port = item as? [String: Any] else { return nil }
                    let tag = (port["tag"] as? Double).map { $0.isFinite ? $0.whole : 1000 } ?? 1000
                    let pair = port["type"] as? [Double]
                    let type = pair.flatMap { $0.count >= 2 ? OrigamiType(type: $0[0].whole, subtype: $0[1].whole) : nil }
                    return Port(tag: tag, type: type)
                }
            }
            inputs = ports("inputs")
            outputs = ports("outputs")
            loopAware = object["loopAware"] as? Bool ?? false
            alwaysEvaluates = object["always"] as? Bool ?? false
            warnings = object["warnings"] as? [String] ?? []
        }
    }

    /// Binds the script's ports to the archived slots: by tag when every slot is named by a
    /// tag the script declares, otherwise by position, as Origami rebuilds a patch's ports.
    private func bindings(_ ports: [Declared.Port?], _ slots: [OrigamiScript.Slot]) -> [Int: Int] {
        let tags = ports.compactMap { $0?.tag }
        let named = slots.compactMap { Int($0.id) }
        if !slots.isEmpty, named.count == slots.count, Set(named).isSubset(of: Set(tags)) {
            return Dictionary(named.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        }
        var bound: [Int: Int] = [:]
        for (index, port) in ports.prefix(slots.count).enumerated() {
            if let port, bound[port.tag] == nil { bound[port.tag] = index }
        }
        return bound
    }

    private func preferredVariant(_ declared: Declared) -> OrigamiType? {
        let inputs = bindings(declared.inputs, schema.inputs)
        let outputs = bindings(declared.outputs, schema.outputs)
        for port in declared.inputs.compactMap({ $0 }) where port.type?.type == -1 {
            if let slot = inputs[port.tag] { return OrigamiType(tango: schema.inputs[slot].type) }
        }
        for port in declared.outputs.compactMap({ $0 }) where port.type?.type == -1 {
            if let slot = outputs[port.tag] { return OrigamiType(tango: schema.outputs[slot].type) }
        }
        return nil
    }

    private func bind(_ declared: Declared) {
        inputSlot = bindings(declared.inputs, schema.inputs)
        outputSlot = bindings(declared.outputs, schema.outputs)
        for port in declared.inputs.compactMap({ $0 }) {
            if let slot = inputSlot[port.tag] { inputType[slot] = port.type }
        }
        for port in declared.outputs.compactMap({ $0 }) {
            if let slot = outputSlot[port.tag] { outputType[slot] = port.type }
        }
        if declared.inputs.count != schema.inputs.count || declared.outputs.count != schema.outputs.count {
            report(
                "The script declares \(declared.inputs.count) inputs and \(declared.outputs.count) outputs, "
                    + "but the patch has \(schema.inputs.count) and \(schema.outputs.count). Ports without a match stay as they are.",
                true
            )
        }
    }

    // MARK: Ports

    private enum Command: Int {
        case get = 0, getLoop, set, setLoop, isDirty, pulse
    }

    private func portCommand(_ command: JSValue, _ tag: JSValue, _ value: JSValue, _ index: JSValue, in context: JSContext) -> JSValue {
        let undefined = JSValue(undefinedIn: context)!
        guard command.isNumber, let command = Command(rawValue: Int(command.toInt32())) else { return undefined }
        // A port without a tag is one no slot has.
        let tag = tag.isNumber ? tag.toDouble().whole : Int.min
        let row = index.isNumber ? max(0, Int(index.toInt32())) : 0
        switch command {
        case .get:
            guard let slot = inputSlot[tag] else {
                report("Attempt to read from a port that does not exist.", false)
                return undefined
            }
            let loop = inputs[slot]
            let value = loop.isEmpty ? schema.inputs[slot].defaultValue : loop[row % loop.count]
            switch script(value, type: inputType[slot], in: context) {
            case let .success(js): return js
            case let .failure(error):
                report(error.message, true)
                return undefined
            }
        case .getLoop:
            guard let slot = inputSlot[tag] else {
                report("Attempt to read from a port that does not exist.", false)
                return undefined
            }
            var items: [Any] = []
            for value in inputs[slot] {
                switch script(value, type: inputType[slot], in: context) {
                case let .success(js): items.append(js)
                case let .failure(error):
                    report(error.message, true)
                    return undefined
                }
            }
            return JSValue(object: items, in: context)
        case .set:
            guard let slot = outputSlot[tag] else {
                report("Attempt to write to a port that does not exist.", false)
                return undefined
            }
            switch native(value, type: outputType[slot]) {
            case let .success(converted): store(tango(converted, output: slot), output: slot, index: row)
            case let .failure(error): report(error.message, true)
            }
        case .setLoop:
            guard let slot = outputSlot[tag] else {
                report("Attempt to write to a port that does not exist.", false)
                return undefined
            }
            guard value.isArray else {
                report("Attempt to set an output's values property incorrectly. The values property must be set to an array. Ignoring.", false)
                return undefined
            }
            let length = value.objectForKeyedSubscript("length")?.toDouble() ?? 0
            var count = length.isFinite && length > 0 ? Int(min(length, Double(Int32.max))) : 0
            if count > Self.mostRows {
                count = Self.mostRows
                diagnose("An output was given more than \(Self.mostRows) values; only the first \(Self.mostRows) were kept.")
            }
            var loop: [Value] = []
            loop.reserveCapacity(count)
            for item in 0..<count {
                switch native(value.objectAtIndexedSubscript(item), type: outputType[slot]) {
                case let .success(converted): loop.append(tango(converted, output: slot))
                case let .failure(error):
                    report(error.message, true)
                    return undefined
                }
            }
            outputs[slot] = loop
        case .isDirty:
            guard let slot = inputSlot[tag] else { return JSValue(bool: false, in: context) }
            return JSValue(bool: row >= frameLoopCount || dirty[slot], in: context)
        case .pulse:
            guard let slot = outputSlot[tag] else {
                report("Attempt to pulse a port that does not exist.", false)
                return undefined
            }
            guard outputType[slot]?.isPulse == true else {
                report("Attempt to pulse a port that is not pulse-type.", false)
                return undefined
            }
            let on: Value = schema.outputs[slot].type == .pulse ? .pulse(true) : tango(.bool(true), output: slot)
            pulseEndTags.insert(Row(output: slot, index: row))
            pulsedThisRun.insert(Row(output: slot, index: row))
            store(on, output: slot, index: row)
        }
        return undefined
    }

    /// `storePendingOutputValue`: a write resizes the output to this run's loop count.
    private func store(_ value: Value, output: Int, index: Int) {
        var loop = pending[output] ?? sized(outputs[output], output: output)
        if index < loop.count { loop[index] = value }
        pending[output] = loop
    }

    private func sized(_ loop: [Value], output: Int) -> [Value] {
        if loop.count > activeLoopCount { return Array(loop.prefix(activeLoopCount)) }
        return loop + Array(repeating: schema.outputs[output].defaultValue, count: activeLoopCount - loop.count)
    }

    private func say(_ level: Int32, _ text: String) {
        guard linesThisRun < Self.mostLines else { return }
        linesThisRun += 1
        report(text.count > 4000 ? String(text.prefix(4000)) + "…" : text, level == 2)
    }

    /// Says something about a script Tango cannot run as Origami would, once.
    private func diagnose(_ message: String) {
        guard diagnosed.insert(message).inserted else { return }
        report(message, true)
    }

    // MARK: Values

    struct ConversionError: Error {
        var message: String
    }

    static let unconvertible = "WARNING: Could not convert a JavaScript value into an appropriate Origami type. Ignoring."

    /// A value as Origami's engine holds it once a script wrote it (`jsiValueToEngineValue`).
    enum Native {
        case number(Double)
        case bool(Bool)
        case text(String)
        case vector([Double])
        case color(ColorValue)
        /// JSON; nil is empty.
        case json(Value?)
    }

    static func killNaN(_ number: Double) -> Double { number.isFinite ? number : 0 }

    /// `floatToInteger`.
    static func integer(_ number: Double) -> Double {
        let accuracy = number > 1000 ? 0.0001 : 0.00001
        return Double((number / accuracy).rounded() * accuracy).rounded(.towardZero).clampedFinite(-9.2e18...9.2e18)
    }

    private func native(_ js: JSValue?, type: OrigamiType?) -> Result<Native, ConversionError> {
        guard let js else { return .failure(ConversionError(message: Self.unconvertible)) }
        let type = type ?? OrigamiType(type: OrigamiType.float, subtype: 0)
        if type.type == OrigamiType.unstructured { return .success(.json(Self.unstructured(js))) }
        if js.isNumber {
            let number = Self.killNaN(js.toDouble())
            return .success(.number(type.type == OrigamiType.integer ? Self.integer(number) : number))
        }
        if js.isBoolean { return .success(.bool(js.toBool())) }
        if js.isString { return .success(.text(js.toString())) }
        if js.isObject {
            if Self.isArrayBuffer(js) {
                return .failure(ConversionError(message: "Raw data is not available to scripts imported from Origami. Ignoring."))
            }
            if type.type == OrigamiType.color, js.hasProperty("stops") {
                return .failure(ConversionError(message: "Gradients are not available to scripts imported from Origami. Ignoring."))
            }
            let vector = Self.vector(js)
            switch vector.count {
            case 2, 3: return .success(.vector(vector))
            case 4 where type.type == OrigamiType.color:
                return .success(.color(ColorValue(red: vector[0], green: vector[1], blue: vector[2], alpha: vector[3])))
            case 4: return .success(.vector(vector))
            default: break
            }
        }
        return .failure(ConversionError(message: Self.unconvertible))
    }

    /// `vecFromObj`: the first family of names with a number, in order. Its `X, Y, X, W`
    /// is Origami's, and kept.
    static func vector(_ js: JSValue) -> [Double] {
        let families = [
            ["x", "y", "z", "w"], ["X", "Y", "X", "W"], ["r", "g", "b", "a"], ["R", "G", "B", "A"],
            ["w", "h"], ["W", "H"], ["red", "green", "blue", "alpha"], ["width", "height"],
        ]
        for family in families {
            var found: [Double] = []
            for name in family {
                if let value = js.objectForKeyedSubscript(name), value.isNumber { found.append(killNaN(value.toDouble())) }
            }
            if !found.isEmpty { return found }
        }
        return []
    }

    static func isArrayBuffer(_ js: JSValue) -> Bool {
        guard let context = js.context?.jsGlobalContextRef, let ref = js.jsValueRef else { return false }
        return JSValueGetTypedArrayType(context, ref, nil) == kJSTypedArrayTypeArrayBuffer
    }

    /// `jsiValueToUnstructured`, bounded as Tango bounds what scripts hand back.
    static func unstructured(_ js: JSValue) -> Value? {
        var budget = Script.Instance.maxValueNodes
        return unstructured(js, depth: 0, budget: &budget)
    }

    private static func unstructured(_ js: JSValue, depth: Int, budget: inout Int) -> Value? {
        guard budget > 0 else { return nil }
        budget -= 1
        if js.isNumber { return .number(killNaN(js.toDouble())) }
        if js.isBoolean { return .bool(js.toBool()) }
        if js.isString { return .text(js.toString()) }
        guard js.isObject, depth < Script.Instance.maxDepth,
              let context = js.context?.jsGlobalContextRef, let ref = js.jsValueRef
        else { return nil }
        // Tango reads JSON's null as empty text (`Value.parseJSON`).
        func item(_ value: JSValue?) -> Value {
            value.flatMap { unstructured($0, depth: depth + 1, budget: &budget) } ?? .text("")
        }
        if js.isArray {
            let length = js.objectForKeyedSubscript("length")?.toDouble() ?? 0
            let count = length.isFinite && length > 0 ? Int(min(length, Double(Script.Instance.maxArrayLength))) : 0
            var items: [Value] = []
            for index in 0..<count where budget > 0 { items.append(item(js.objectAtIndexedSubscript(index))) }
            return .array(items)
        }
        if isArrayBuffer(js) { return .text("[ArrayBuffer]") }
        guard let object = JSValueToObject(context, ref, nil) else { return nil }
        if JSObjectIsFunction(context, object) { return .text("[Function]") }
        let names = JSObjectCopyPropertyNames(context, object)
        defer { JSPropertyNameArrayRelease(names) }
        var fields: [String: Value] = [:]
        for index in 0..<min(JSPropertyNameArrayGetCount(names), Script.Instance.maxArrayLength) where budget > 0 {
            guard let name = JSPropertyNameArrayGetNameAtIndex(names, index) else { continue }
            let key = (JSStringCopyCFString(kCFAllocatorDefault, name) as String?) ?? ""
            fields[key] = item(js.objectForKeyedSubscript(key))
        }
        return .object(fields)
    }

    /// What an output of Tango's type holds of a value a script wrote.
    private func tango(_ native: Native, output: Int) -> Value {
        let target = schema.outputs[output].type
        let fallback = outputs[output].first ?? schema.outputs[output].defaultValue
        let raw: Value
        switch native {
        case let .number(number):
            switch target {
            case .pulse: return .pulse(number != 0)
            case .bool: return .bool(number != 0)
            default: raw = .number(number)
            }
        case let .bool(flag):
            if target == .pulse { return .pulse(flag) }
            raw = .bool(flag)
        case let .text(text): raw = .text(text)
        case let .color(color): raw = .color(color)
        case let .vector(items):
            switch target {
            case .number: return .number(items[0])
            case .bool, .pulse:
                let on = items.contains { $0 != 0 }
                return target == .pulse ? .pulse(on) : .bool(on)
            case .size: return .size(Size2(width: items[0], height: items[1]))
            case .color where items.count == 4:
                return .color(ColorValue(red: items[0], green: items[1], blue: items[2], alpha: items[3]))
            case .json:
                let names = ["x", "y", "z", "w"]
                return .object(Dictionary(uniqueKeysWithValues: zip(names, items.map(Value.number))))
            default: raw = .point(Point2(x: items[0], y: items[1]))
            }
        case let .json(value):
            raw = value ?? Value.defaultValue(for: target)
        }
        if let coerced = raw.coerced(to: target) { return coerced }
        let converted = raw.converted(to: target, fallback: fallback)
        if converted == fallback, raw.type != target {
            diagnose("“\(schema.outputs[output].name)” is a \(target.displayName) output, which cannot hold the \(raw.type.displayName) value the script wrote.")
        }
        return converted
    }

    /// A value going into the script (`engineValueToJSIValue`), by the type the script gave the port.
    private func script(_ value: Value, type: OrigamiType?, in context: JSContext) -> Result<JSValue, ConversionError> {
        let type = type ?? OrigamiType(type: OrigamiType.float, subtype: 0)
        func number(_ value: Value) -> Double {
            switch value {
            case let .number(n): Self.killNaN(n)
            case let .bool(b), let .pulse(b): b ? 1 : 0
            case let .point(p): p.x
            case let .size(s): s.width
            case let .text(t): Double(t.trimmingCharacters(in: .whitespacesAndNewlines)).map(Self.killNaN) ?? 0
            default: 0
            }
        }
        func vector(_ count: Int) -> [Double] {
            let items: [Double] = switch value {
            case let .point(p): [p.x, p.y]
            case let .size(s): [s.width, s.height]
            case let .color(c): [c.red, c.green, c.blue, c.alpha]
            case let .number(n): Array(repeating: Self.killNaN(n), count: count)
            default: []
            }
            return (0..<count).map { $0 < items.count ? items[$0] : 0 }
        }
        func object(_ names: [String], _ items: [Double]) -> JSValue {
            JSValue(object: Dictionary(uniqueKeysWithValues: zip(names, items)), in: context)
        }
        switch type.type {
        case OrigamiType.float:
            return .success(JSValue(double: number(value), in: context))
        case OrigamiType.vec2:
            return .success(object(["x", "y"], vector(2)))
        case OrigamiType.vec3:
            return .success(object(["x", "y", "z"], vector(3)))
        case OrigamiType.vec4:
            return .success(object(["x", "y", "z", "w"], vector(4)))
        case OrigamiType.color:
            var color = value.colorValue
            if case let .text(text) = value, let parsed = ColorValue(hex: text) { color = parsed }
            return .success(object(["x", "y", "z", "w"], [color.red, color.green, color.blue, color.alpha]))
        case OrigamiType.boolean:
            let on: Bool = switch value {
            case let .pulse(b), let .bool(b): b
            case let .number(n): n != 0
            case let .point(p): p.x != 0 || p.y != 0
            case let .size(s): s.width != 0 || s.height != 0
            default: value.boolValue
            }
            return .success(JSValue(bool: on, in: context))
        case OrigamiType.integer:
            return .success(JSValue(double: Self.integer(number(value)), in: context))
        case OrigamiType.string:
            let text: String = switch value {
            case let .text(t): t
            case .array, .object: value.summary
            default: value.textValue.isEmpty ? value.summary : value.textValue
            }
            return .success(JSValue(object: text, in: context))
        case OrigamiType.unstructured:
            return .success(JSValue(object: Self.foundation(value), in: context))
        case OrigamiType.image:
            return .failure(ConversionError(message: "Images are not available to scripts imported from Origami."))
        case OrigamiType.rawData:
            return .failure(ConversionError(message: "Raw data is not available to scripts imported from Origami."))
        default:
            return .failure(ConversionError(message: "WARNING: Reading from this type of port is not yet implemented."))
        }
    }

    static func foundation(_ value: Value) -> Any {
        switch value {
        case let .number(n): killNaN(n)
        case let .bool(b), let .pulse(b): b
        case let .text(t): t
        case let .color(c): c.hex
        case let .point(p): ["x": p.x, "y": p.y]
        case let .size(s): ["width": s.width, "height": s.height]
        case let .array(items): items.map(foundation)
        case let .object(fields): fields.mapValues(foundation)
        }
    }

    // MARK: Source

    /// A script as Origami runs it: its leading `import` lines dropped and a last
    /// `export default name` made `return name` (`script_utils.cpp`), and where the
    /// text it kept starts in the original, for reporting lines as the author wrote them.
    struct Prepared {
        var text: String
        var line = 0
        var column = 0
    }

    static func prepare(_ script: String) -> Prepared {
        let bytes = Array(script.utf8)
        func isIdentifier(_ byte: UInt8) -> Bool {
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95 || byte == 36
        }
        func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (byte >= 9 && byte <= 13) }
        func skip(_ position: Int) -> Int {
            var position = position
            while position < bytes.count, isSpace(bytes[position]) { position += 1 }
            return position
        }
        func trim(_ end: Int) -> Int {
            var end = end
            while end > 0, isSpace(bytes[end - 1]) { end -= 1 }
            return end
        }
        func matches(_ word: String, at position: Int) -> Bool {
            let word = Array(word.utf8)
            return position >= 0 && position + word.count <= bytes.count && Array(bytes[position..<position + word.count]) == word
        }
        func startsWithKeyword(_ position: Int, _ word: String) -> Bool {
            let end = position + word.utf8.count
            return matches(word, at: position) && (end == bytes.count || !isIdentifier(bytes[end]))
        }
        func importEnd(_ start: Int) -> Int? {
            var position = skip(start + 6)
            if position < bytes.count, bytes[position] == 40 || bytes[position] == 46 { return nil }
            var foundPath = false
            while position < bytes.count {
                let byte = bytes[position]
                if byte == 39 || byte == 34 {
                    position += 1
                    while position < bytes.count {
                        if bytes[position] == 92 {
                            position += min(2, bytes.count - position)
                        } else if bytes[position] == byte {
                            position += 1
                            foundPath = true
                            break
                        } else {
                            position += 1
                        }
                    }
                    continue
                }
                if foundPath, byte == 59 { return position + 1 }
                if foundPath, byte == 10 || byte == 13 { return position }
                position += 1
            }
            return foundPath ? position : nil
        }

        var imports: [Range<Int>] = []
        var position = skip(0)
        while startsWithKeyword(position, "import"), let end = importEnd(position) {
            imports.append(position..<end)
            position = skip(end)
        }
        let kept = position
        var export: Range<Int>?
        findExport: do {
            var end = trim(bytes.count)
            if end > 0, bytes[end - 1] == 59 { end = trim(end - 1) }
            let identifierEnd = end
            while end > 0, isIdentifier(bytes[end - 1]) { end -= 1 }
            if end == identifierEnd { break findExport }
            let identifierStart = end
            end = trim(end)
            if end < 7 || !matches("default", at: end - 7) || (end > 7 && isIdentifier(bytes[end - 8])) { break findExport }
            end = trim(end - 7)
            if end < 6 || !matches("export", at: end - 6) || (end > 6 && isIdentifier(bytes[end - 7])) { break findExport }
            export = (end - 6)..<identifierStart
        }
        guard !imports.isEmpty || export != nil else { return Prepared(text: script) }

        // Later tokens first, so earlier positions stay put; a token starting where
        // another does is dropped, as Origami's set of tokens keeps one per start.
        var tokens: [(range: Range<Int>, replacement: [UInt8])] = imports.map { ($0, []) }
        if let export, !imports.contains(where: { $0.lowerBound == export.lowerBound }) {
            tokens.append((export, Array("return ".utf8)))
        }
        var result = bytes
        for token in tokens.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            let range = token.range.clamped(to: 0..<result.count)
            result.replaceSubrange(range, with: token.replacement)
        }
        var start = 0
        while start < result.count, isSpace(result[start]) { start += 1 }
        let before = bytes[0..<min(kept, bytes.count)]
        let line = before.filter { $0 == 10 }.count
        let lineStart = before.lastIndex(of: 10).map { $0 + 1 } ?? 0
        return Prepared(text: String(decoding: result[start...], as: UTF8.self), line: line, column: kept - lineStart)
    }

    /// `wrapInIIFE`.
    static func wrap(_ script: String) -> String {
        "(function() {\n" + script + "\n})();"
    }

    /// Why a script cannot be read, as Origami says it; nil when it can. Only parses the
    /// script: nothing in it runs.
    static func syntaxError(_ source: String) -> String? {
        syntaxError(prepare(source))
    }

    private static func syntaxError(_ prepared: Prepared) -> String? {
        guard let context = JSGlobalContextCreate(nil) else { return "Unable to create Javascript runtime." }
        defer { JSGlobalContextRelease(context) }
        let script = JSStringCreateWithCFString(wrap(prepared.text) as CFString)
        defer { JSStringRelease(script) }
        var exception: JSValueRef?
        if JSCheckScriptSyntax(context, script, nil, 1, &exception) { return nil }
        guard let exception, let error = JSValue(jsValueRef: exception, in: JSContext(jsGlobalContextRef: context)) else {
            return "Unable to parse expression:\n"
        }
        // The first line is the wrapper's; the first line of the script may start partway
        // along a line of the original, after the imports dropped from it.
        let wrappedLine = Int(error.objectForKeyedSubscript("line")?.toInt32() ?? 1)
        var column = max(0, Int(error.objectForKeyedSubscript("column")?.toInt32() ?? 1) - 1)
        let scriptLine = max(1, wrappedLine - 1)
        if scriptLine == 1 { column += prepared.column }
        var message = error.toString() ?? ""
        if let text = error.objectForKeyedSubscript("message"), text.isString { message = text.toString() }
        return "Unable to parse expression:\nError at: \(scriptLine + prepared.line):\(column) \(message)\n"
    }

    // MARK: Origami's core script

    /// `jsi_origami_defines.cpp`'s core script as shipped, with its `Image` glue replaced
    /// by a constructor that says images are not available, then what Tango adds in place
    /// of the native side: the port commands' entry, frame-driven timers, `console`, and
    /// `Http` and `Base64` that refuse.
    static let core = #"""
    function _inherits(subClass, superClass) {
      if (typeof superClass !== "function" && superClass !== null) {
        throw new TypeError("Super expression must either be null or a function");
      }
      subClass.prototype = Object.create(superClass && superClass.prototype, { constructor: { value: subClass, writable: true, configurable: true } }); Object.defineProperty(subClass, "prototype", { writable: false }); if (superClass) {
        _setPrototypeOf(subClass, superClass);
      }
    }

    function _setPrototypeOf(o, p) {
      _setPrototypeOf = Object.setPrototypeOf || function _setPrototypeOf(o, p) {
        o.__proto__ = p; return o;
      }; return _setPrototypeOf(o, p);
    }

    function _createSuper(Derived) {
      var hasNativeReflectConstruct = _isNativeReflectConstruct();
      return function _createSuperInternal() {
        var Super = _getPrototypeOf(Derived);
        var result;
        if (hasNativeReflectConstruct) {
          var NewTarget = _getPrototypeOf(this).constructor;
          result = Reflect.construct(Super, arguments, NewTarget);
        } else {
          result = Super.apply(this, arguments);
        } return _possibleConstructorReturn(this, result);
      };
    }

    function _possibleConstructorReturn(self, call) {
      if (call && (typeof call === "object" || typeof call === "function")) {
        return call;
      } else if (call !== void 0) {
        throw new TypeError("Derived constructors may only return object or undefined");
      }
      return _assertThisInitialized(self);
    }

    function _assertThisInitialized(self) {
      if (self === void 0) {
        throw new ReferenceError("this hasn't been initialised - super() hasn't been called");
      }
      return self;
    }

    function _isNativeReflectConstruct() {
      if (typeof Reflect === "undefined" || !Reflect.construct) {
        return false;
      }
      if (Reflect.construct.sham) {
        return false;
      }
      if (typeof Proxy === "function") {
        return true;
      }
      try {
        Boolean.prototype.valueOf.call(Reflect.construct(Boolean, [], function() {})); return true;
      } catch (e) {
        return false;
      }
    }

    function _getPrototypeOf(o) {
      _getPrototypeOf = Object.setPrototypeOf ? Object.getPrototypeOf : function _getPrototypeOf(o) {
          return o.__proto__ || Object.getPrototypeOf(o);
        }; return _getPrototypeOf(o);
    }

    function _classCallCheck(instance, Constructor) {
      if (!(instance instanceof Constructor)) {
        throw new TypeError("Cannot call a class as a function");
      }
    }

    function _defineProperties(target, props) {
      for (var i = 0; i < props.length; i++) {
        var descriptor = props[i]; descriptor.enumerable = descriptor.enumerable || false; descriptor.configurable = true; if ("value" in descriptor) {
          descriptor.writable = true;
        }
        Object.defineProperty(target, descriptor.key, descriptor);
      }
    }

    var __de_preferredVariantType = null;

    function _createClass(Constructor, protoProps, staticProps) {
      if (protoProps) {
        _defineProperties(Constructor.prototype, protoProps);
      }
      if (staticProps) {
        _defineProperties(Constructor, staticProps);
      }
      Object.defineProperty(Constructor, "prototype", { writable: false }); return Constructor;
    }

    var types = ({
      VARIANT: [-1, 0],
      NUMBER: [0, 0],
      ROTATION: [0, 3],
      PROGRESS: [0, 6],
      SCALE: [0, 6],
      DURATION: [0, 7],
      ANGLE: [0, 8],
      POSITION: [1, 1],
      SIZE: [1, 2],
      ANCHOR: [1, 5],
      POINT3D: [2, 1],
      ROTATION3D: [2, 3],
      COLOR: [30, 0],
      POINT4D: [3, 0],
      MATRIX: [4, 0],
      BOOLEAN: [5, 0],
      PULSE: [5, 1],
      INTEGER: [6, 0],
      LOOP_INDEX: [6, 1],
      ENUM: [6, 2],
      IMAGE: [7, 0],
      VIDEO: [8, 0],
      SOUND: [9, 0],
      PATH: [10, 0],
      STRING: [11, 0],
      MODEL: [12, 0],
      JSON: [13, 0],
      LAYER: [13, 1],
      RAW_DATA: [28, 0]
    });

    var __de_numeric_types = ([
      types.NUMBER,
      types.PROGRESS,
      types.POSITION,
      types.SIZE,
      types.ANCHOR,
      types.POINT3D,
      types.POINT4D,
      types.INTEGER,
    ]);
    var __de_boolean_types = ([
      types.BOOLEAN,
      types.PULSE,
    ]);
    var __de_scalar_types = ([
      types.NUMBER,
      types.PROGRESS,
      types.BOOLEAN,
      types.PULSE,
      types.INTEGER,
      types.ENUM,
    ]);
    var __de_vector_types = ([
      types.POSITION,
      types.SIZE,
      types.ANCHOR,
      types.POINT3D,
      types.POINT4D,
    ]);
    var __de_vec2_types = ([
      types.POSITION,
      types.SIZE,
      types.ANCHOR,
    ]);
    var __de_point_types = ([
      types.POSITION,
      types.ANCHOR,
      types.POINT3D,
      types.POINT4D,
    ]);
    var __de_plusable_types = ([
      types.INTEGER,
      types.NUMBER,
      types.PROGRESS,
      types.POSITION,
      types.SIZE,
      types.ANCHOR,
      types.POINT3D,
      types.POINT4D,
      types.STRING,
    ]);
    var __de_network_types = ([
      types.JSON,
      types.STRING,
      types.IMAGE,
      types.RAW_DATA,
    ]);
    var __de_base64_types = ([
      types.JSON,
      types.IMAGE,
      types.STRING,
      types.RAW_DATA,
    ]);
    var __de_interpolable_types = ([
      types.INTEGER,
      types.NUMBER,
      types.PROGRESS,
      types.POSITION,
      types.SIZE,
      types.ANCHOR,
      types.POINT3D,
      types.POINT4D,
      types.COLOR,
    ]);

    types.NUMERIC = __de_numeric_types;
    types.SCALAR = __de_scalar_types;
    types.VECTOR = __de_vector_types;
    types.VEC2 = __de_vec2_types;
    types.POINT = __de_point_types;
    types.PLUSABLE = __de_plusable_types;
    types.NETWORK = __de_network_types;
    types.BASE64 = __de_base64_types;
    types.INTERPOLABLE = __de_interpolable_types;

    var PortCommand = ({
      GET: 0,
      GET_LOOP: 1,
      SET: 2,
      SET_LOOP: 3,
      IS_DIRTY: 4,
      PULSE: 5
    });

    var Patch = /*#__PURE__*/ function() {
      function Patch() {
        _classCallCheck(this, Patch);

        this._inputs = [];
        this._outputs = [];
        this.needsEvaluate = null;
        this.evaluate = null;
        this.nextTag = 1000;
        this.loopAware = false;
        this.alwaysNeedsToEvaluate = false;
        this.variants = [];
        this._supportedVariants = [];
        this._resolvedVariantType = null;
        this._hasTypeVariance = false;
        this._warnings = [];
      }
      _createClass(
        Patch,
        [{
           key: "dirtyInputs",
           value: function dirtyInputs() {
             var result = [];

             for (var i = 0; i < this.inputs.length; i++) {
               if (this.inputs[i].isDirty()) {
                 result.push(this.inputs[i]);
               }
             }

             return result;
           }
         }, {
           key: "type",
           get: function() {
             return this._resolvedVariantType;
           }
         }, {
           key: "inputs",
           get: function() {
             return this._inputs;
           },
           set: function(newValue) {
             var patch = this;
             newValue.forEach(
               function(port) {
                 if (typeof port === 'object' && port.tag === undefined) {
                   port.tag = patch.nextTag;
                   patch.nextTag++;
                 }
               }
             );
             this._inputs = newValue;
           }
         }, {
           key: "outputs",
           get: function() {
             return this._outputs;
           },
           set: function(newValue) {
             var patch = this;
             newValue.forEach(
               function(port) {
                 if (typeof port === 'object' && port.tag === undefined) {
                   port.tag = patch.nextTag;
                   patch.nextTag++;
                 }
               }
             );
             this._outputs = newValue;
           }
         }]
      );
      return Patch;
    } ();

    var PatchPort = /*#__PURE__*/ function() {
      function PatchPort(name, type, defaultValue = 0, enumOptions) {
        _classCallCheck(this, PatchPort);

        this.name = name;
        this.typeInfo = type;
        this.defaultValue = defaultValue;
        this.enumOptions = enumOptions;
      }

      _createClass(
        PatchPort,
        [{
           key: "type",
           get: function() {
             return this.typeInfo;
           },
           set: function(newValue) {
             this.typeInfo = newValue;
           }
         }]
      );

      return PatchPort;
    } ();

    function __de_typeKey(typeInfo) {
      return String(typeInfo[0]) + ":" + String(typeInfo[1]);
    }

    function __de_canonicalTypeInfo(typeInfo) {
      var concreteTypes = ([
        types.NUMBER,
        types.ROTATION,
        types.PROGRESS,
        types.SCALE,
        types.DURATION,
        types.ANGLE,
        types.POSITION,
        types.SIZE,
        types.ANCHOR,
        types.POINT3D,
        types.ROTATION3D,
        types.COLOR,
        types.POINT4D,
        types.MATRIX,
        types.BOOLEAN,
        types.PULSE,
        types.INTEGER,
        types.LOOP_INDEX,
        types.ENUM,
        types.IMAGE,
        types.VIDEO,
        types.SOUND,
        types.PATH,
        types.STRING,
        types.MODEL,
        types.JSON,
        types.LAYER,
        types.RAW_DATA,
      ]);

      for (var i = 0; i < concreteTypes.length; i++) {
        if (__de_typesEqual(typeInfo, concreteTypes[i])) {
          return concreteTypes[i];
        }
      }

      return ([typeInfo[0], typeInfo[1]]);
    }

    function __de_typesEqual(a, b) {
      return Array.isArray(a)
        && Array.isArray(b)
        && a.length >= 2
        && b.length >= 2
        && a[0] === b[0]
        && a[1] === b[1];
    }

    function __de_typeInArray(typeInfo, typeInfos) {
      if (!Array.isArray(typeInfo)) {
        return false;
      }
      for (var i = 0; i < typeInfos.length; i++) {
        if (__de_typesEqual(typeInfo, typeInfos[i])) {
          return true;
        }
      }
      return false;
    }

    var variants = ({
      NUMERIC: __de_numeric_types,
      BOOLEAN: __de_boolean_types,
      SCALAR: __de_scalar_types,
      VECTOR: __de_vector_types,
      VEC2: __de_vec2_types,
      POINT: __de_point_types,
      PLUSABLE: __de_plusable_types,
      NETWORK: __de_network_types,
      BASE64: __de_base64_types,
      INTERPOLABLE: __de_interpolable_types,
      isNumeric: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_numeric_types);
      },
      isBoolean: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_boolean_types);
      },
      isScalar: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_scalar_types);
      },
      isVector: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_vector_types);
      },
      isVec2: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_vec2_types);
      },
      isPoint: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_point_types);
      },
      isPlusable: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_plusable_types);
      },
      isNetworkType: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_network_types);
      },
      isBase64Type: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_base64_types);
      },
      isInterpolable: function(typeInfo) {
        return __de_typeInArray(typeInfo, __de_interpolable_types);
      }
    });

    function __de_isConcreteTypeInfo(typeInfo) {
      return Array.isArray(typeInfo)
        && typeInfo.length >= 2
        && typeof typeInfo[0] === "number"
        && typeof typeInfo[1] === "number"
        && typeInfo[0] !== types.VARIANT[0];
    }

    function __de_isVariantTypeInfo(typeInfo) {
      return Array.isArray(typeInfo)
        && typeInfo.length >= 2
        && typeInfo[0] === types.VARIANT[0];
    }

    function __de_collectVariantPorts(patch) {
      var variantPorts = [];
      patch.inputs.forEach(function(input) {
        input.__isVariant = __de_isVariantTypeInfo(input.typeInfo);
        if (input.__isVariant) {
          variantPorts.push(input);
        }
      });
      patch.outputs.forEach(function(output) {
        output.__isVariant = __de_isVariantTypeInfo(output.typeInfo);
        if (output.__isVariant) {
          variantPorts.push(output);
        }
      });
      return variantPorts;
    }

    function __de_flattenVariants(variants, result, warnings) {
      if (!Array.isArray(variants)) {
        return;
      }

      variants.forEach(function(entry) {
        if (__de_isConcreteTypeInfo(entry)) {
          result.push(__de_canonicalTypeInfo(entry));
        } else if (Array.isArray(entry)) {
          __de_flattenVariants(entry, result, warnings);
        } else {
          warnings.push("JavaScript patch ignored an invalid patch.variants entry.");
        }
      });
    }

    function __de_uniqueVariants(variants, warnings) {
      var seen = {};
      var result = [];
      variants.forEach(function(typeInfo) {
        var key = __de_typeKey(typeInfo);
        if (seen[key]) {
          warnings.push("JavaScript patch had duplicate patch.variants entries; duplicates were ignored.");
          return;
        }
        seen[key] = true;
        result.push(typeInfo);
      });
      return result;
    }

    function __de_resolvePatchVariants(patch) {
      var warnings = [];
      var variantPorts = __de_collectVariantPorts(patch);
      var hasVariantPorts = variantPorts.length > 0;
      var flattenedVariants = [];
      __de_flattenVariants(patch.variants, flattenedVariants, warnings);
      var supportedVariants = __de_uniqueVariants(flattenedVariants, warnings);
      var preferredVariant = __de_isConcreteTypeInfo(__de_preferredVariantType)
        ? __de_preferredVariantType
        : null;
      var defaultVariant = types.NUMBER;
      var resolvedVariant = null;

      if (!hasVariantPorts) {
        if (supportedVariants.length > 0) {
          warnings.push("JavaScript patch defined patch.variants but has no VARIANT inputs or outputs; patch.variants was ignored.");
        }
        supportedVariants = [];
      } else if (supportedVariants.length === 0) {
        warnings.push("JavaScript patch has VARIANT ports but patch.variants is empty; defaulting to NUMBER.");
        supportedVariants = [defaultVariant];
      } else if (supportedVariants.length === 1) {
        warnings.push("JavaScript patch has VARIANT ports but only one supported variant; treating it as a concrete patch.");
      }

      if (preferredVariant) {
        for (var i = 0; i < supportedVariants.length; i++) {
          if (__de_typesEqual(preferredVariant, supportedVariants[i])) {
            resolvedVariant = supportedVariants[i];
            break;
          }
        }
      }

      if (!resolvedVariant && supportedVariants.length > 0) {
        resolvedVariant = supportedVariants[0];
      }

      if (!resolvedVariant) {
        if (patch.inputs.length > 0) {
          resolvedVariant = patch.inputs[0].typeInfo;
        } else if (patch.outputs.length > 0) {
          resolvedVariant = patch.outputs[0].typeInfo;
        } else {
          resolvedVariant = defaultVariant;
        }
      }

      variantPorts.forEach(function(port) {
        port.typeInfo = resolvedVariant;
      });

      patch._supportedVariants = supportedVariants;
      patch._resolvedVariantType = resolvedVariant;
      patch._hasTypeVariance = hasVariantPorts && supportedVariants.length > 1;
      patch._warnings = warnings;
    }

    var PatchInput = /*#__PURE__*/ function(_PatchPort) {
      _inherits(PatchInput, _PatchPort);

      var _super = _createSuper(PatchInput);

      function PatchInput() {
        _classCallCheck(this, PatchInput);

        return _super.apply(this, arguments);
      }

      _createClass(
        PatchInput,
        [{
           key: "isDirty",
           value: function isDirty() {
             return _objc_portCommand(PortCommand.IS_DIRTY, this.tag);
           }
         }, {
           key: "value",
           get: function() {
             return _objc_portCommand(PortCommand.GET, this.tag);
           }
         }, {
           key: "values",
           get: function() {
             return _objc_portCommand(PortCommand.GET_LOOP, this.tag);
           }
         }, {
           key: "readRising",
           value: function readRising() {
             return this.isDirty() && this.value;
           }
         }, {
           key: "readFalling",
           value: function readFalling() {
             return this.isDirty() && !this.value;
           }
         }]
      );

      return PatchInput;
    } (PatchPort);
    var PatchOutput = /*#__PURE__*/ function(_PatchPort2) {
      _inherits(PatchOutput, _PatchPort2);

      var _super2 = _createSuper(PatchOutput);

      function PatchOutput() {
        _classCallCheck(this, PatchOutput);

        return _super2.apply(this, arguments);
      }

      _createClass(
        PatchOutput,
        [{
           key: "value",
           get: function() {
             return this._value;
           },
           set: function(newValue) {
             this._value = newValue;

             _objc_portCommand(PortCommand.SET, this.tag, newValue);
           }
         }, {
           key: "values",
           get: function() {
             return this._values;
           },
           set: function(newValues) {
             this._values = newValues;

             _objc_portCommand(PortCommand.SET_LOOP, this.tag, newValues);
           }
         }, {
           key: "pulse",
           value: function pulse() {
             _objc_portCommand(PortCommand.PULSE, this.tag);
           }
         }]
      );

      return PatchOutput;
    } (PatchPort);

    function __de_verifyPort(port) {
      if (typeof port.typeInfo !== "object" || port.typeInfo.constructor !== Array || port.typeInfo.length !== 2
          || typeof port.typeInfo[0] !== "number" || typeof port.typeInfo[1] !== "number") {
        return "One of the patch's ports has an invalid type.";
      }
      if (!(Array.isArray(port.enumOptions) || port.enumOptions === undefined)) {
        return "One of the patch's ports enumOptions are not set properly as an array of strings.";
      }
      if (Array.isArray(port.enumOptions) && (port.typeInfo[0] != 6 || port.typeInfo[1] != 2)) {
        return "One of the patch's ports has enumOptions but the type is not ENUM";
      }
    }

    function __de_verifyInput(input) {
      if (typeof input !== "object" || input.constructor !== PatchInput) {
        return "One of the patch's inputs was not valid.";
      }
      if (typeof input.isDirty !== "function") {
        return "One of the inputs' isDirty functions was modified improperly.";
      }
      if (typeof input.readRising !== "function") {
        return "One of the inputs' readRising functions was modified improperly.";
      }
      if (typeof input.readFalling !== "function") {
        return "One of the inputs' readFalling functions was modified improperly.";
      }

      return __de_verifyPort(input);
    }

    function __de_verifyOutput(output) {
      if (typeof output !== "object" || output.constructor !== PatchOutput) {
        return "One of the patch's outputs was not valid.";
      }
      if (typeof output.pulse !== "function") {
        return "One of the outputs' pulse functions was modified improperly.";
      }

      return __de_verifyPort(output);
    }

    function __de_verifyPatch(patch) {
      if (typeof patch !== "object" || patch.constructor !== Patch) {
        return "The file did not export a valid Patch object. (exported " + patch + ")";
      }
      if (patch._inputs.constructor !== Array) {
        return "The patch inputs are not properly configured.";
      }
      if (patch._outputs.constructor !== Array) {
        return "The patch outputs are not properly configured.";
      }
      if (typeof patch.nextTag !== "number") {
        return "The patch's nextTag field was modified improperly.";
      }
      if (typeof patch.loopAware !== "boolean") {
        return "The patch's loopAware field was modified improperly.";
      }
      if (typeof patch.alwaysNeedsToEvaluate !== "boolean") {
        return "The patch's alwaysNeedsToEvaluate field was modified improperly.";
      }
      if (typeof patch.dirtyInputs !== "function") {
        return "The patch's dirtyInputs function was modified improperly.";
      }
      __de_resolvePatchVariants(patch);
      var portResponse = undefined;
      patch.inputs.every(
        function(input) {
          portResponse = __de_verifyInput(input);
          return (portResponse === undefined);
        }
      );
      if (portResponse) {
        return portResponse;
      }

      patch.outputs.every(
        function(output) {
          portResponse = __de_verifyOutput(output);
          return (portResponse === undefined);
        }
      );
      if (portResponse) {
        return portResponse;
      }
    }

    function _expressionEval(patch, evalIndexFn) {
      var outputValues = [];
      for (var i = 0; i < patch.outputs.length; i++) {
        outputValues[i] = [];
      }

      var inputValues = [];
      var maxLoopCount = 1;
      for (var i = 0; i < patch.inputs.length; i++) {
        inputValues[i] = patch.inputs[i].values;
        var count = inputValues[i].length;
        if (count > maxLoopCount) {
          maxLoopCount = count;
        }
      }

      for (var loopIndex = 0; loopIndex < maxLoopCount; loopIndex++) {
        var inputValuesForLoopIndex = [];
        for (var i = 0; i < patch.inputs.length; i++) {
          inputValuesForLoopIndex[i] = inputValues[i][loopIndex % inputValues[i].length]
        }
        evalIndexFn(inputValuesForLoopIndex, outputValues, loopIndex);
      }

      for (var i = 0; i < patch.outputs.length; i++) {
        patch.outputs[i].values = outputValues[i];
      }
    }

    var _unreadable_types = ([
      types.MATRIX[0],
      types.IMAGE[0],
      types.VIDEO[0],
      types.SOUND[0],
      types.PATH[0],
      types.MODEL[0],
      types.LOOP_INDEX[0],
      types.LAYER[0],
      ]);

    function __de_eval(patch) {
      var dirty = patch.dirtyInputs();

      dirty.forEach(
        function(input) {
          if (typeof input.onchange === "function") {
            input.onchange();
          }
          if (!_unreadable_types.includes(input.type[0])) {
            if (typeof input.onrising === 'function' && input.value) {
              input.onrising();
            }
            if (typeof input.onfalling === 'function' && !input.value) {
              input.onfalling();
            }
          }
        }
      );

      var shouldEvaluate = true;
      if (typeof patch.needsEvaluate === "function") {
        shouldEvaluate = patch.needsEvaluate();
      }

      if (typeof patch.evaluate === "function" && shouldEvaluate) {
        patch.evaluate();
      }

      patch.inputs.forEach(
        function(input) {
          if (!_unreadable_types.includes(input.type[0])) {
            input.lastValue = input.value;
          }
        }
      );
      var shouldRenderLayer = shouldEvaluate || dirty.length > 0;
      return shouldRenderLayer;
    }

    function Image() {
      throw new Error("Images are not available to scripts imported from Origami.");
    }

    var _objc_portCommand;

    function __tg_install(command, say) {
      var index = 0;
      var timers = [];
      var nextId = 1;
      var apply = Reflect.apply;
      var isArray = Array.isArray;
      var stringify = JSON.stringify;
      var StringCtor = String;
      var MapCtor = Map;
      var mapEntries = Map.prototype.entries;
      var PromiseCtor = Promise;
      var ErrorCtor = Error;
      var evaluatePatch = __de_eval;
      var verifyPatch = __de_verifyPatch;

      _objc_portCommand = function (cmd, tag, value) { return command(cmd, tag, value, index); };

      function kind(value) {
        if (value === undefined) return "undefined";
        if (value === null) return "null";
        switch (typeof value) {
          case "boolean": return "a boolean";
          case "number": return "a number";
          case "string": return "a string";
          case "symbol": return "a symbol";
          case "bigint": return "a bigint";
          default: return "an object";
        }
      }
      function number(value) {
        if (typeof value !== "number") throw new TypeError("Value is " + kind(value) + ", expected a number");
        return value;
      }
      function rest(list, from) {
        var result = [];
        for (var i = from; i < list.length; i++) result[result.length] = list[i];
        return result;
      }
      function addTimer(callback, delay, args, repeat) {
        var id = nextId++;
        timers[timers.length] = { id: id, callback: callback, args: args, delay: (delay > 0 ? delay : 0) / 1000, elapsed: 0, repeat: repeat };
        return id;
      }
      function removeTimer(id) {
        var kept = [];
        for (var i = 0; i < timers.length; i++) if (timers[i].id !== id) kept[kept.length] = timers[i];
        timers = kept;
      }
      function clear(id) { if (typeof id === "number") removeTimer(id); }
      globalThis.setTimeout = function (callback, delay) {
        if (typeof callback !== "function") return undefined;
        return addTimer(callback, arguments.length >= 2 ? number(delay) : 0, rest(arguments, 2), false);
      };
      globalThis.setInterval = function (callback, delay) {
        if (typeof callback !== "function") return undefined;
        return addTimer(callback, arguments.length >= 2 ? number(delay) : 0, rest(arguments, 2), true);
      };
      globalThis.setImmediate = function (callback) {
        if (typeof callback !== "function") return undefined;
        return addTimer(callback, 0, rest(arguments, 1), false);
      };
      globalThis.clearTimeout = clear;
      globalThis.clearInterval = clear;
      globalThis.clearImmediate = clear;

      function formatNumber(n) {
        if (n !== n) return "nan";
        if (n === Infinity) return "inf";
        if (n === -Infinity) return "-inf";
        if (n === 0) return 1 / n < 0 ? "-0" : "0";
        var exponential = n.toExponential(5);
        var at = exponential.indexOf("e");
        var exponent = +exponential.slice(at + 1);
        function strip(text) {
          if (text.indexOf(".") < 0) return text;
          text = text.replace(/0+$/, "");
          return text.charAt(text.length - 1) === "." ? text.slice(0, -1) : text;
        }
        if (exponent < -4 || exponent >= 6) {
          var digits = StringCtor(exponent < 0 ? -exponent : exponent);
          return strip(exponential.slice(0, at)) + "e" + (exponent < 0 ? "-" : "+") + (digits.length < 2 ? "0" + digits : digits);
        }
        return strip(n.toFixed(5 - exponent));
      }
      function print(value, depth) {
        if (value === undefined) return "undefined";
        if (value === null) return "null";
        switch (typeof value) {
          case "boolean": return value ? "true" : "false";
          case "number": return formatNumber(value);
          case "string": return value;
          case "symbol": return value.toString();
          case "function": return "[Function]";
          case "object": break;
          default: return StringCtor(value);
        }
        if (depth > 32) return "…";
        var parts = [];
        if (isArray(value)) {
          for (var i = 0; i < value.length; i++) parts[parts.length] = print(value[i], depth + 1);
          return "[" + parts.join(", ") + "]";
        }
        if (value instanceof ArrayBuffer) return "[Array buffer]";
        if (value instanceof MapCtor) {
          var iterator = apply(mapEntries, value, []);
          for (var step = iterator.next(); !step.done; step = iterator.next()) {
            parts[parts.length] = print(step.value[0], depth + 1) + ":" + print(step.value[1], depth + 1);
          }
          return "{" + parts.join(", ") + "}";
        }
        for (var key in value) parts[parts.length] = key + ":" + print(value[key], depth + 1);
        return "{" + parts.join(", ") + "}";
      }
      function line(args) {
        var parts = [];
        for (var i = 0; i < args.length; i++) parts[parts.length] = print(args[i], 0);
        return parts.join(" ");
      }
      globalThis.console = {
        log: function () { say(0, line(arguments)); },
        warn: function () { say(1, line(arguments)); },
        error: function () { say(2, line(arguments)); },
        watch: function (key, value) {
          if (arguments.length !== 2 || typeof key !== "string") return undefined;
          say(3, key + ": " + print(value, 0));
        }
      };

      function refuse(message) {
        say(2, message);
        return PromiseCtor.reject(new ErrorCtor(message));
      }
      globalThis.Http = {
        request: function () { return refuse("Http.request is not available to scripts imported from Origami. No request was made."); }
      };
      globalThis.Base64 = {
        encode: function () { return refuse("Base64.encode is not available to scripts imported from Origami."); },
        decode: function () { return refuse("Base64.decode is not available to scripts imported from Origami."); }
      };

      function describePorts(list) {
        var result = [];
        if (!isArray(list)) return result;
        for (var i = 0; i < list.length; i++) {
          var port = list[i];
          if (typeof port !== "object" || port === null) { result[result.length] = null; continue; }
          var type = port.typeInfo;
          result[result.length] = {
            tag: typeof port.tag === "number" ? port.tag : 1000,
            type: isArray(type) && type.length >= 2 && typeof type[0] === "number" && typeof type[1] === "number" ? [type[0], type[1]] : null
          };
        }
        return result;
      }

      return {
        evaluate: function (patch, loopAware, count) {
          if (loopAware) {
            index = 0;
            evaluatePatch(patch);
          } else {
            for (var i = 0; i < count; i++) {
              index = i;
              evaluatePatch(patch);
            }
          }
        },
        tick: function (dt) {
          index = 0;
          if (timers.length === 0) return;
          var ready = [];
          for (var i = 0; i < timers.length; i++) {
            var timer = timers[i];
            timer.elapsed += dt;
            if (timer.elapsed >= timer.delay) ready[ready.length] = timer;
          }
          for (var j = 0; j < ready.length; j++) {
            var fired = ready[j];
            apply(fired.callback, undefined, fired.args);
            if (fired.repeat) {
              fired.elapsed = 0;
            } else {
              removeTimer(fired.id);
            }
          }
        },
        pending: function () { return timers.length; },
        describe: function (patch) {
          var warnings = [];
          if (isArray(patch._warnings)) {
            for (var i = 0; i < patch._warnings.length; i++) {
              if (typeof patch._warnings[i] === "string") warnings[warnings.length] = patch._warnings[i];
            }
          }
          return stringify({
            inputs: describePorts(patch._inputs),
            outputs: describePorts(patch._outputs),
            loopAware: patch.loopAware === true,
            always: patch.alwaysNeedsToEvaluate === true || typeof patch.needsEvaluate === "function",
            warnings: warnings
          });
        },
        verify: function (patch, preferred) {
          __de_preferredVariantType = preferred;
          try {
            return verifyPatch(patch);
          } finally {
            __de_preferredVariantType = null;
          }
        }
      };
    }
    """#
}
