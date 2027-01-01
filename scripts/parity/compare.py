#!/usr/bin/env python3
"""Strict differential comparator for reference/Tango frame captures.

Validates schedule, counts, metadata, inputs, finite values, fields and
dimensions, then compares dt, events, layers, ports, gestures, animations and
raw RGBA exactly; returns True only for exact fully observed parity.

Port keys are `<patch>:<port>` at the root or `<root>.<local>[.<local>...]:<port>`
for outputs inside component instances, every ID a canonical unsigned 64-bit
decimal. Gesture and animation records hold root keys only. A value one side
lacks is a coverage gap (status unavailable) only when that side lists the same
key in `unavailable`; a gesture target one side lacks is a gap only when that
side lists `gestures`. Any other missing or extra key is a difference. Metrics go
to own SQLite tables `cases`/`frames` (column `case_id`), replaced atomically
per case. Status: exact, different (ref vs Tango), nonrepeatable (ref vs ref),
unavailable (no observed difference, but either side lists unavailable evidence,
which always fails exact), invalid.
"""
import argparse
import json
import math
import os
import re
import sqlite3
import sys
from pathlib import Path

DT0 = 1.0 / 60.0
FRAME_KEYS = frozenset(("width", "height", "dt", "events", "layers", "ports", "gestures", "animations", "unavailable"))
LAYER_NUMBERS = ("x", "y", "z", "width", "height", "opacity", "pivotX", "pivotY", "pivotZ",
                 "rotationX", "rotationY", "rotationZ", "scaleX", "scaleY", "scaleZ")
LAYER_KEYS = frozenset(("name", "source", "instance", *LAYER_NUMBERS))
EVENT_KEYS = {"down": frozenset(("kind", "id", "x", "y")), "move": frozenset(("kind", "id", "x", "y")),
              "up": frozenset(("kind", "id", "x", "y")), "keyDown": frozenset(("kind", "key")),
              "keyUp": frozenset(("kind", "key")), "hover": frozenset(("kind", "x", "y")), "hoverEnd": frozenset(("kind",)),
              "microphone": frozenset(("kind", "level", "peak", "spectrum")),
              "location": frozenset(("kind", "latitude", "longitude")),
              "text": frozenset(("kind", "text")), "submit": frozenset(("kind",))}
_ID = r"(?:0|[1-9][0-9]*)"
_U64 = (1 << 64) - 1
SOURCE = re.compile(_ID)
BINDING = re.compile(rf"{_ID}:{_ID}")
PORT_PATH = re.compile(rf"{_ID}(?:\.{_ID})*:{_ID}")
LAYER_NAME = re.compile(rf"layers\.({_ID})\.name")
FRAME_FILE = re.compile(r"^(0|[1-9]\d*)\.(json|rgba)$")
CASE_DEF = ("case_id TEXT PRIMARY KEY,schedule TEXT,reference_dir TEXT,tango_dir TEXT,repeatability INTEGER,exact INTEGER,"
            "status TEXT,unavailable INTEGER,unavailable_fields TEXT,schedule_frames INTEGER,reference_frames INTEGER,"
            "tango_frames INTEGER,frames_compared INTEGER,pixel_mismatch_frames INTEGER,first_mismatch_frame INTEGER,"
            "first_mismatch TEXT,worst_error INTEGER,worst_frame INTEGER,worst_x INTEGER,worst_y INTEGER,worst_channel TEXT,"
            "worst_reference INTEGER,worst_tango INTEGER,error TEXT").split(",")
FRAME_DEF = ("case_id TEXT,frame INTEGER,reference_present INTEGER,tango_present INTEGER,width_reference INTEGER,height_reference INTEGER,"
             "width_tango INTEGER,height_tango INTEGER,bytes_reference INTEGER,bytes_tango INTEGER,dt_reference REAL,dt_tango REAL,"
             "layers_reference INTEGER,layers_tango INTEGER,ports_reference INTEGER,ports_tango INTEGER,gestures_reference INTEGER,"
             "gestures_tango INTEGER,animations_reference INTEGER,animations_tango INTEGER,unavailable INTEGER,exact INTEGER,status TEXT,"
             "first_mismatch TEXT,error TEXT,mismatch_x INTEGER,mismatch_y INTEGER,mismatch_channel TEXT,mismatch_reference INTEGER,"
             "mismatch_tango INTEGER,pixels_equal INTEGER,pixel_mismatch_count INTEGER,worst_error INTEGER,worst_x INTEGER,"
             "worst_y INTEGER,worst_channel TEXT,worst_reference INTEGER,worst_tango INTEGER").split(",")
CASE_COLS = tuple(x.split()[0] for x in CASE_DEF)
FRAME_COLS = tuple(x.split()[0] for x in FRAME_DEF)
CASE_DDL = "CREATE TABLE IF NOT EXISTS cases (%s)" % ",".join(CASE_DEF)
FRAME_DDL = "CREATE TABLE IF NOT EXISTS frames (%s,PRIMARY KEY (case_id,frame))" % ",".join(FRAME_DEF)

def _need(cond, msg):
    if not cond:
        raise ValueError(msg)

def _reject(name):
    raise ValueError(f"non-finite JSON constant {name}")

def _pairs(pairs):
    out = {}
    for key, value in pairs:
        _need(key not in out, f"duplicate key {key!r}")
        out[key] = value
    return out

def _load(path):
    try:
        text = Path(path).read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        raise ValueError(f"cannot read: {error}") from error
    try:
        return json.loads(text, object_pairs_hook=_pairs, parse_constant=_reject)
    except ValueError as error:
        raise ValueError(f"invalid JSON: {error}") from error

def _num(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)

def _int(value):
    return type(value) is int

def _key(key, pattern):
    """Whole-string match of ASCII decimal IDs that each fit an unsigned 64-bit integer."""
    return (isinstance(key, str) and pattern.fullmatch(key) is not None
            and all(len(part) <= 20 and int(part) <= _U64 for part in re.split(r"[.:]", key)))

def _fields(obj, required, allowed, where):
    missing, extra = sorted(required - set(obj)), sorted(set(obj) - allowed)
    if missing or extra:
        raise ValueError(f"{where}: " + ", ".join(
            ([f"missing {missing}"] if missing else []) + ([f"extra {extra}"] if extra else [])))

def _diff(a, b, path, an="reference", bn="tango"):
    if isinstance(a, bool) or isinstance(b, bool):
        return None if type(a) is type(b) and a == b else f"{path}: {an} {a!r} != {bn} {b!r}"
    if _num(a) and _num(b):
        return None if a == b else f"{path}: {an} {a!r} != {bn} {b!r}"
    if type(a) is not type(b):
        return f"{path}: {an} {a!r} != {bn} {b!r}"
    if isinstance(a, dict):
        if set(a) != set(b):
            missing, extra = sorted(set(a) - set(b)), sorted(set(b) - set(a))
            return f"{path}: " + ", ".join(([f"missing in {bn} {missing}"] if missing else []) +
                                           ([f"extra in {bn} {extra}"] if extra else []))
        for key in sorted(a):
            if found := _diff(a[key], b[key], f"{path}.{key}" if path else key, an, bn):
                return found
        return None
    if isinstance(a, list):
        if len(a) != len(b):
            return f"{path}: length {an} {len(a)} != {bn} {len(b)}"
        for index, (left, right) in enumerate(zip(a, b)):
            if found := _diff(left, right, f"{path}[{index}]", an, bn):
                return found
        return None
    return None if a == b else f"{path}: {an} {a!r} != {bn} {b!r}"

def _events(events, where, active=None):
    _need(isinstance(events, list), f"{where}: events must be a list")
    changed = set()
    for index, event in enumerate(events):
        place = f"{where} event {index}"
        _need(isinstance(event, dict) and event.get("kind") in EVENT_KEYS,
              f"{place}: unhandled event kind {event.get('kind') if isinstance(event, dict) else event!r}")
        kind = event["kind"]
        _fields(event, EVENT_KEYS[kind], EVENT_KEYS[kind], place)
        if kind in ("down", "move", "up"):
            _need(_int(event["id"]) and 1 <= event["id"] <= 9007199254740991, f"{place}: id must be a positive integer")
            _need(_num(event["x"]) and _num(event["y"]), f"{place}: x and y must be finite numbers")
            if active is not None:
                touch = event["id"]
                # Origami samples the set of active contacts once per frame, not a queue of changes.
                _need(touch not in changed, f"{place}: multiple changes for touch {touch} in one frame")
                changed.add(touch)
                point = (event["x"], event["y"])
                if kind == "down":
                    _need(touch not in active, f"{place}: touch {touch} is already down")
                else:
                    _need(touch in active, f"{place}: touch {touch} is not down")
                if kind == "up":
                    _need(active.pop(touch) == point, f"{place}: move touch {touch} before lifting at a different point")
                else:
                    active[touch] = point
        elif kind in ("keyDown", "keyUp"):
            _need(isinstance(event["key"], str) and event["key"], f"{place}: key must be a non-empty string")
        elif kind == "hover":
            _need(_num(event["x"]) and _num(event["y"]), f"{place}: x and y must be finite numbers")
        elif kind == "microphone":
            bins = event["spectrum"]
            _need(isinstance(bins, list) and 1 <= len(bins) <= 32, f"{place}: expected 1 to 32 spectrum bins")
            _need(all(_num(v) and 0 <= v <= 1 for v in (event["level"], event["peak"], *bins)),
                  f"{place}: invalid microphone sample")
        elif kind == "location":
            for coordinate, limit in (("latitude", 90), ("longitude", 180)):
                value = event[coordinate]
                _need(_num(value) and abs(value) <= limit, f"{place}: invalid {coordinate}")
        elif kind == "text":
            _need(isinstance(event["text"], str) and event["text"], f"{place}: text must be a non-empty string")

PORT_SHAPES = (frozenset(("x", "y")), frozenset(("width", "height")),
               frozenset(("red", "green", "blue", "alpha")))

def _port_value(value, place):
    if isinstance(value, (bool, str)) or _num(value):
        return
    if isinstance(value, list):
        for index, item in enumerate(value):
            _port_value(item, f"{place}[{index}]")
        return
    ok = isinstance(value, dict) and set(value) in PORT_SHAPES and all(_num(v) for v in value.values())
    _need(ok, f"{place}: unsupported or non-finite port value {value!r}")

def _values(values, where):
    _need(isinstance(values, list), f"{where}: port value must be a list")
    for index, value in enumerate(values):
        _port_value(value, f"{where}[{index}]")

def _state(entries, where):
    _need(isinstance(entries, list), f"{where}: must be a list")
    for index, entry in enumerate(entries):
        place = f"{where}[{index}]"
        _need(isinstance(entry, dict), f"{place}: must be an object")
        _fields(entry, {"source", "kind", "state"}, {"source", "kind", "state", "layer"}, place)
        _need(_key(entry["source"], SOURCE), f"{place}: source must be a decimal patch id")
        _need(isinstance(entry["kind"], str) and entry["kind"], f"{place}: kind must be a non-empty string")
        _need("layer" not in entry or isinstance(entry["layer"], str), f"{place}: layer must be a string")
        _need(isinstance(entry["state"], dict), f"{place}: state must be an object")
        for key, values in entry["state"].items():
            _need(_key(key, BINDING), f"{place}: state key {key!r} must be a root decimal patch:port")
            _need(key.partition(":")[0] == entry["source"], f"{place}: {key} belongs to another patch")
            _values(values, f"{place}.state.{key}")

def read_schedule(path):
    raw = _load(path)
    _need(isinstance(raw, list) and raw, "schedule must be a non-empty array of frames")
    active, frames = {}, []
    for index, item in enumerate(raw):
        where = f"frame {index}"
        _need(isinstance(item, dict), f"{where}: must be an object")
        _fields(item, {"dt", "events"}, {"dt", "events"}, where)
        dt, events = item["dt"], item["events"]
        _need(_num(dt) and dt > 0, f"{where}.dt must be a finite positive number")
        _need(isinstance(events, list), f"{where}.events must be a list")
        if index == 0:
            _need(dt == DT0, f"{where}.dt must be exactly 1/60, got {dt!r}")
            _need(not events, "frame 0 must have no events")
        _events(events, where, active)
        expected = DT0 if index == 0 else math.floor(dt * 1e9 + 0.5) / 1e9
        _need(not index or (math.isfinite(expected) and expected > 0), f"{where}.dt rounds to a non-positive step")
        frames.append({"dt": expected, "events": events})
    return frames

def _frame(raw):
    _need(isinstance(raw, dict), "frame must be a JSON object")
    _fields(raw, FRAME_KEYS, FRAME_KEYS, "frame")
    width, height = raw["width"], raw["height"]
    for name, value in (("width", width), ("height", height)):
        _need(_int(value) and 1 <= value <= 8192, f"{name} must be an integer between 1 and 8192")
    _need(_num(raw["dt"]) and raw["dt"] > 0, "dt must be a finite positive number")
    _events(raw["events"], "events")
    _need(isinstance(raw["layers"], list), "layers must be a list")
    for index, layer in enumerate(raw["layers"]):
        _need(isinstance(layer, dict), f"layers[{index}] must be an object")
        _fields(layer, LAYER_KEYS, LAYER_KEYS, f"layers[{index}]")
        _need(isinstance(layer["name"], str), f"layers[{index}].name must be a string")
        _need(layer["source"] == "" or _key(layer["source"], SOURCE),
              f"layers[{index}].source must be a decimal patch id or empty for an internal layer")
        _need(_int(layer["instance"]) and layer["instance"] >= 0, f"layers[{index}].instance must be a nonnegative integer")
        _need(all(_num(layer[key]) for key in LAYER_NUMBERS), f"layers[{index}]: values must be finite numbers")
    _need(isinstance(raw["ports"], dict), "ports must be an object")
    for key, values in raw["ports"].items():
        _need(_key(key, PORT_PATH), f"ports: binding key {key!r} must be decimal patch:port or root.local[.local...]:port")
        _values(values, f"ports.{key}")
    _state(raw["gestures"], "gestures")
    _state(raw["animations"], "animations")
    _need(isinstance(raw["unavailable"], list), "unavailable must be a list")
    unavailable = set()
    for key in raw["unavailable"]:
        name = LAYER_NAME.fullmatch(key) if isinstance(key, str) else None
        _need(key in ("gestures", "animations") or _key(key, PORT_PATH) or
              (name is not None and len(name[1]) <= 20 and int(name[1]) < len(raw["layers"])),
              f"unavailable: {key!r} must be gestures, animations, layers.<index>.name of a captured layer, "
              "patch:port or root.local[.local...]:port")
        _need(key not in unavailable, f"unavailable: duplicate key {key!r}")
        unavailable.add(key)
    overlap = unavailable & set(raw["ports"])
    _need(not overlap, f"unavailable: keys also present in ports {sorted(overlap)}")
    for field in ("gestures", "animations"):
        for index, entry in enumerate(raw[field]):
            overlap = unavailable & set(entry["state"])
            _need(not overlap, f"unavailable: keys also present in {field}[{index}].state {sorted(overlap)}")
            for key, values in entry["state"].items():
                _need(key in raw["ports"] and not _diff(values, raw["ports"][key], key),
                      f"{field}[{index}]: {key} does not match the captured port")
    return {"width": width, "height": height, "dt": raw["dt"], "events": raw["events"], "layers": raw["layers"],
            "ports": raw["ports"], "gestures": raw["gestures"], "animations": raw["animations"], "unavailable": sorted(unavailable)}

def _bindings(reference, tango, path, reference_gaps, tango_gaps):
    """First measured difference; a key one side lacks but lists as unavailable is a gap, not a difference."""
    missing = sorted(k for k in reference if k not in tango and k not in tango_gaps)
    extra = sorted(k for k in tango if k not in reference and k not in reference_gaps)
    if missing or extra:
        return f"{path}: " + ", ".join(([f"missing in tango {missing}"] if missing else []) +
                                       ([f"extra in tango {extra}"] if extra else []))
    for key in sorted(reference.keys() & tango.keys()):
        if found := _diff(reference[key], tango[key], f"{path}.{key}"):
            return found
    return None

def _records(reference, tango, category, reference_gaps, tango_gaps):
    """First measured difference between root gesture or animation records, in order."""
    if len(reference) != len(tango):
        return f"{category}: length reference {len(reference)} != tango {len(tango)}"
    for index, (left, right) in enumerate(zip(reference, tango)):
        place = f"{category}[{index}]"
        for field in ("source", "kind"):
            if found := _diff(left[field], right[field], f"{place}.{field}"):
                return found
        if "layer" in left and "layer" in right:
            if found := _diff(left["layer"], right["layer"], f"{place}.layer"):
                return found
        elif "layer" in left or "layer" in right:
            # A gesture target has no port key; only the category word can mark it unobserved.
            gaps = tango_gaps if "layer" in left else reference_gaps
            if not (category == "gestures" and "gestures" in gaps):
                return f"{place}: {'missing' if 'layer' in left else 'extra'} in tango ['layer']"
        if found := _bindings(left["state"], right["state"], f"{place}.state", reference_gaps, tango_gaps):
            return found
    return None

def observation_mismatch(ref, tan):
    """First difference in measured values. The caller checks the schedule, pixels and coverage separately."""
    if (ref["width"], ref["height"]) != (tan["width"], tan["height"]):
        return f"dimensions: reference {ref['width']}x{ref['height']} != tango {tan['width']}x{tan['height']}"
    for field in ("events", "layers"):
        if found := _diff(ref[field], tan[field], field):
            return found
    ru, tu = set(ref["unavailable"]), set(tan["unavailable"])
    if found := _bindings(ref["ports"], tan["ports"], "ports", ru, tu):
        return found
    for field in ("gestures", "animations"):
        if found := _records(ref[field], tan[field], field, ru, tu):
            return found
    return None

def _partial(raw, side, metrics):
    if not isinstance(raw, dict):
        return set()
    for key in ("width", "height", "dt"):
        if _num(raw.get(key)) or _int(raw.get(key)):
            metrics[f"{key}_{side}"] = raw[key]
    for field in ("layers", "ports", "gestures", "animations"):
        if isinstance(raw.get(field), (list, dict)):
            metrics[f"{field}_{side}"] = len(raw[field])
    unavailable = raw.get("unavailable")
    if isinstance(unavailable, list) and all(isinstance(x, str) for x in unavailable):
        return set(unavailable)
    return set()

_PIXEL_CHUNK = 1 << 18  # pixels per chunk; bounds temporary arrays on large images
_NUMPY = False


def _numpy():
    global _NUMPY
    if _NUMPY is False:
        try:
            import numpy as np
        except ImportError:
            np = None
        _NUMPY = np
    return _NUMPY


def _pixels_stdlib(reference, tango, width):
    first = worst_info = None
    worst, count = -1, 0
    for offset in range(0, len(reference), 4):
        left, right = reference[offset:offset + 4], tango[offset:offset + 4]
        if left == right:
            continue
        count += 1
        x, y = (offset >> 2) % width, (offset >> 2) // width
        if first is None:
            channel = next(i for i in range(4) if left[i] != right[i])
            first = (x, y, "rgba"[channel], left[channel], right[channel])
        for channel in range(4):
            delta = abs(left[channel] - right[channel])
            if delta > worst:
                worst, worst_info = delta, (x, y, "rgba"[channel], left[channel], right[channel])
    return first, worst_info, worst, count


def _pixels_numpy(np, reference, tango, width):
    first = worst_info = None
    worst, count = -1, 0
    total = len(reference) // 4
    for start in range(0, total, _PIXEL_CHUNK):
        size = min(_PIXEL_CHUNK, total - start)
        offset = start * 4
        a = np.frombuffer(reference, dtype=np.uint8, count=size * 4, offset=offset).reshape(size, 4)
        b = np.frombuffer(tango, dtype=np.uint8, count=size * 4, offset=offset).reshape(size, 4)
        diff = a != b
        pixels = diff.any(axis=1)
        found = int(np.count_nonzero(pixels))
        if not found:
            continue
        count += found
        if first is None:
            row = int(np.argmax(pixels))
            channel = int(np.argmax(diff[row]))
            index = start + row
            first = (index % width, index // width, "rgba"[channel], int(a[row, channel]), int(b[row, channel]))
        delta = np.subtract(a, b, dtype=np.int16)
        np.abs(delta, out=delta)
        chunk_worst = int(delta.max())
        if chunk_worst > worst:
            worst = chunk_worst
            row, channel = divmod(int(np.argmax(delta)), 4)
            index = start + row
            worst_info = (index % width, index // width, "rgba"[channel], int(a[row, channel]), int(b[row, channel]))
    return first, worst_info, worst, count


def _pixels(reference, tango, width, height):
    blank = {"mismatch_x": None, "mismatch_y": None, "mismatch_channel": None,
             "mismatch_reference": None, "mismatch_tango": None, "worst_x": None,
             "worst_y": None, "worst_channel": None, "worst_reference": None, "worst_tango": None}
    if reference == tango:
        return dict(blank, pixels_equal=1, pixel_mismatch_count=0, worst_error=0)
    np = _numpy()
    if np is not None:
        first, worst_info, worst, count = _pixels_numpy(np, reference, tango, width)
    else:
        first, worst_info, worst, count = _pixels_stdlib(reference, tango, width)
    mx, my, mc, mr, mt = first
    wx, wy, wc, wr, wt = worst_info
    return dict(blank, pixels_equal=0, pixel_mismatch_count=count, worst_error=worst, mismatch_x=mx,
                mismatch_y=my, mismatch_channel=mc, mismatch_reference=mr, mismatch_tango=mt,
                worst_x=wx, worst_y=wy, worst_channel=wc, worst_reference=wr, worst_tango=wt)

def _check_size(norm, size):
    expected = norm["width"] * norm["height"] * 4
    _need(size == expected, f"byte length {size} != expected {expected} for {norm['width']}x{norm['height']}")

def _schedule_errors(norm, schedule, side):
    if norm["dt"] != schedule["dt"]:
        yield f"{side} dt {norm['dt']!r} != schedule {schedule['dt']!r}"
    if found := _diff(schedule["events"], norm["events"], f"{side} events", "schedule", "capture"):
        yield f"{side} events do not match schedule: {found}"

def validate_repeat(directory, index, schedule, side):
    """Check a changed repeat against its own dimensions and the normalized schedule."""
    directory = Path(directory)
    norm = _frame(_load(directory / f"{index}.json"))
    _check_size(norm, (directory / f"{index}.rgba").stat().st_size)
    errors = "; ".join(_schedule_errors(norm, schedule, side))
    _need(not errors, errors)

def _frame_row(index, schedule, count, reference_dir, tango_dir, repeatability):
    row = {c: None for c in FRAME_COLS}
    row.update(frame=index, reference_present=0, tango_present=0, unavailable=0, exact=0, status="invalid")
    errors, mismatches, coverage, unavailable = [], [], None, set()
    dirs = {"reference": Path(reference_dir), "tango": Path(tango_dir)}
    if schedule is None:
        for side in dirs:
            jp, rp = dirs[side] / f"{index}.json", dirs[side] / f"{index}.rgba"
            row[f"{side}_present"] = int(jp.is_file())
            if jp.is_file():
                try:
                    unavailable |= _partial(_load(jp), side, row)
                except ValueError:
                    pass
            if rp.is_file():
                try:
                    row[f"bytes_{side}"] = rp.stat().st_size
                except OSError:
                    pass
        row["first_mismatch"] = row["error"] = f"extra frame {index}: not in schedule of {count} frames"
        row["unavailable"], row["_unavailable"] = int(bool(unavailable)), unavailable
        return row
    norms, raw_unavailable, bytes_data = {}, {}, {}
    for side in dirs:
        jp, rp = dirs[side] / f"{index}.json", dirs[side] / f"{index}.rgba"
        row[f"{side}_present"] = int(jp.is_file())
        if not jp.is_file():
            errors.append(f"{side} missing {index}.json")
        if not rp.is_file():
            errors.append(f"{side} missing {index}.rgba")
        if not jp.is_file():
            continue
        try:
            raw = _load(jp)
            raw_unavailable[side] = _partial(raw, side, row)
            norms[side] = _frame(raw)
        except ValueError as error:
            errors.append(f"{side} {index}.json: {error}")
            continue
        norm = norms[side]
        row[f"width_{side}"], row[f"height_{side}"], row[f"dt_{side}"] = norm["width"], norm["height"], norm["dt"]
        row.update({f"{f}_{side}": len(norm[f]) for f in ("layers", "ports", "gestures", "animations")})
        if rp.is_file():
            try:
                size = rp.stat().st_size
            except OSError as error:
                errors.append(f"{side} {index}.rgba: {error}")
                continue
            row[f"bytes_{side}"] = size
            try:
                _check_size(norm, size)
                bytes_data[side] = rp.read_bytes()
            except (OSError, ValueError) as error:
                errors.append(f"{side} {index}.rgba: {error}")
    ref, tan = norms.get("reference"), norms.get("tango")
    for side, norm in (("reference", ref), ("tango", tan)):
        if not norm:
            continue
        errors.extend(_schedule_errors(norm, schedule, side))
    if ref and tan:
        if ref["dt"] != tan["dt"]:
            mismatches.append(f"dt: reference {ref['dt']!r} != tango {tan['dt']!r}")
        if found := observation_mismatch(ref, tan):
            mismatches.append(found)
        ru, tu = set(ref["unavailable"]), set(tan["unavailable"])
        # Unequal unavailable lists are coverage gaps, never observed differences.
        if ru != tu:
            coverage = f"unavailable fields: reference {sorted(ru)}, tango {sorted(tu)}"
        elif ru:
            coverage = f"unavailable fields: {sorted(ru)}"
        if ref["width"] == tan["width"] and ref["height"] == tan["height"] and "reference" in bytes_data and "tango" in bytes_data:
            pixel = _pixels(bytes_data["reference"], bytes_data["tango"], ref["width"], ref["height"])
            row.update(pixel)
            if not pixel["pixels_equal"]:
                mismatches.append(f"pixels: first difference at ({pixel['mismatch_x']},{pixel['mismatch_y']}) channel {pixel['mismatch_channel']}: "
                                  f"reference {pixel['mismatch_reference']} != tango {pixel['mismatch_tango']}; worst error {pixel['worst_error']} "
                                  f"at ({pixel['worst_x']},{pixel['worst_y']}) channel {pixel['worst_channel']}")
    unavailable = ((set(ref["unavailable"]) if ref else set()) | (set(tan["unavailable"]) if tan else set()) |
                   raw_unavailable.get("reference", set()) | raw_unavailable.get("tango", set()))
    row["unavailable"], row["_unavailable"] = int(bool(unavailable)), unavailable
    if errors:
        row["first_mismatch"], row["error"], row["status"] = errors[0], "; ".join(errors), "invalid"
    elif mismatches:
        row["first_mismatch"], row["status"] = mismatches[0], "nonrepeatable" if repeatability else "different"
    elif coverage:
        row["first_mismatch"], row["status"] = coverage, "unavailable"
    else:
        row["status"], row["exact"] = "exact", 1
    return row

def _scan(directory, side, errors):
    files, directory = {}, Path(directory)
    if not directory.is_dir():
        errors.append(f"{side} directory not found: {directory}")
        return files
    try:
        names = os.listdir(directory)
    except OSError as error:
        errors.append(f"{side} directory unreadable: {error}")
        return files
    for name in sorted(names):
        match = FRAME_FILE.fullmatch(name)
        if match is None:
            errors.append(f"{side} directory unexpected entry {name!r}")
            continue
        files.setdefault(int(match.group(1)), set()).add(match.group(2))
    return files

def _case_row(case_id, schedule_path, reference_dir, tango_dir, repeatability, frames, errors,
              schedule_frames, reference_frames, tango_frames):
    first_frame = next((f["frame"] for f in frames if f.get("first_mismatch")), None)
    first = next((f["first_mismatch"] for f in frames if f.get("first_mismatch")), errors[0] if errors else None)
    worst_frames = [f for f in frames if f.get("worst_error") is not None]
    worst_info = max(worst_frames, key=lambda f: f["worst_error"]) if worst_frames else {}
    worst = worst_info.get("worst_error")
    fields = set().union(*(f.get("_unavailable") or () for f in frames))
    unavailable = int(bool(fields))
    if errors or any(f["status"] == "invalid" for f in frames):
        status = "invalid"
    elif any(f["status"] in ("different", "nonrepeatable") for f in frames):
        status = "nonrepeatable" if repeatability else "different"
    elif unavailable:
        status = "unavailable"
    else:
        status = "exact"
    error = "; ".join(errors) if errors else next((f"frame {f['frame']}: {f['error']}" for f in frames if f.get("error")), None)
    return {"case_id": case_id, "schedule": str(schedule_path), "reference_dir": str(reference_dir),
            "tango_dir": str(tango_dir), "repeatability": int(bool(repeatability)), "exact": int(status == "exact"),
            "status": status, "unavailable": unavailable, "unavailable_fields": json.dumps(sorted(fields)) if fields else None,
            "schedule_frames": schedule_frames, "reference_frames": reference_frames, "tango_frames": tango_frames,
            "frames_compared": sum(1 for f in frames if f["status"] != "invalid"),
            "pixel_mismatch_frames": sum(1 for f in frames if f.get("pixels_equal") == 0),
            "first_mismatch_frame": first_frame, "first_mismatch": first, "worst_error": worst,
            "worst_frame": worst_info.get("frame"), "worst_x": worst_info.get("worst_x"), "worst_y": worst_info.get("worst_y"),
            "worst_channel": worst_info.get("worst_channel"), "worst_reference": worst_info.get("worst_reference"),
            "worst_tango": worst_info.get("worst_tango"), "error": error}

def compare(schedule_path, reference_dir, tango_dir, db_path, case, *, repeatability=False):
    """Compare two captures against the schedule; True only on exact parity."""
    _need(isinstance(case, str) and case, "case must be a non-empty string")
    errors, frames, schedule = [], [], None
    schedule_frames = reference_frames = tango_frames = None
    try:
        schedule = read_schedule(schedule_path)
        schedule_frames = len(schedule)
    except Exception as error:
        errors.append(f"schedule: {error}")
    if schedule is not None:
        expected = set(range(schedule_frames))
        ref_files = _scan(reference_dir, "reference", errors)
        tan_files = _scan(tango_dir, "tango", errors)
        reference_frames = sum(1 for e in ref_files.values() if "json" in e)
        tango_frames = sum(1 for e in tan_files.values() if "json" in e)
        for side, files in (("reference", ref_files), ("tango", tan_files)):
            missing, extra = sorted(expected - set(files)), sorted(set(files) - expected)
            if missing or extra:
                errors.append(f"{side} frame files: missing {missing}, extra {extra}")
        for index in sorted(expected | ((set(ref_files) | set(tan_files)) - expected)):
            frame = schedule[index] if index < schedule_frames else None
            frames.append(_frame_row(index, frame, schedule_frames, reference_dir, tango_dir, repeatability))
    row = _case_row(case, schedule_path, reference_dir, tango_dir, repeatability, frames, errors, schedule_frames, reference_frames, tango_frames)
    connection = sqlite3.connect(str(db_path), timeout=30)
    try:
        connection.execute("PRAGMA busy_timeout=30000")
        connection.execute("BEGIN IMMEDIATE")
        connection.execute(CASE_DDL)
        connection.execute(FRAME_DDL)
        connection.execute("DELETE FROM frames WHERE case_id = ?", (case,))
        connection.execute("DELETE FROM cases WHERE case_id = ?", (case,))
        connection.execute(f"INSERT INTO cases ({', '.join(CASE_COLS)}) VALUES "
                           f"({', '.join('?' for _ in CASE_COLS)})", [row[c] for c in CASE_COLS])
        connection.executemany(f"INSERT INTO frames ({', '.join(FRAME_COLS)}) VALUES "
                               f"({', '.join('?' for _ in FRAME_COLS)})",
                               [[case] + [f[c] for c in FRAME_COLS if c != "case_id"] for f in frames])
        connection.commit()
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()
    return bool(row["exact"])

def main(argv=None):
    parser = argparse.ArgumentParser(description="compare.py schedule.json reference_dir tango_dir results.sqlite case")
    parser.add_argument("--repeatability", "--repeat", dest="repeatability", action="store_true",
                        help="two reference captures; differences are 'nonrepeatable' instead of 'different'")
    for name in ("schedule", "reference_dir", "tango_dir", "db_path", "case"):
        parser.add_argument(name)
    args = parser.parse_args(argv)
    try:
        ok = compare(args.schedule, args.reference_dir, args.tango_dir, args.db_path, args.case, repeatability=args.repeatability)
    except Exception as error:
        print(f"compare.py: error: {error}", file=sys.stderr)
        return 2
    return 0 if ok else 1

if __name__ == "__main__":
    sys.exit(main())
