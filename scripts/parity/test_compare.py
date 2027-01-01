"""Edge cases for the strict differential capture comparator."""
import copy
import json
import math
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compare as comparator  # noqa: E402

DT0, SCRIPT = 1.0 / 60.0, str(Path(__file__).resolve().parent / "compare.py")


def dt_of(frame, index):
    return DT0 if index == 0 else math.floor(frame["dt"] * 1e9 + 0.5) / 1e9


def schedule(count):
    return [{"dt": DT0 if i == 0 else 0.016666667, "events": []} for i in range(count)]


def meta(width=2, height=2, dt=DT0, events=None, ports=None, unavailable=None, gestures=None, animations=None):
    return {"width": width, "height": height, "dt": dt, "events": events or [],
            "layers": [{"name": "S", "source": "1", "instance": 0, "x": 0.0, "y": 0.0, "z": 0.0,
                        "width": float(width), "height": float(height), "opacity": 1.0,
                        "pivotX": 0.5, "pivotY": 0.5, "pivotZ": 0, "rotationX": 0, "rotationY": 0, "rotationZ": 0,
                        "scaleX": 1, "scaleY": 1, "scaleZ": 1}],
            "ports": {"1:0": [1.0]} if ports is None else ports, "gestures": gestures or [],
            "animations": animations or [], "unavailable": unavailable or []}


def fill(width, height, rgba=(10, 20, 30, 255)):
    return bytes(rgba) * (width * height)


def pixel(data, width, x, y, rgba):
    out, at = bytearray(data), (y * width + x) * 4
    out[at:at + 4] = bytes(rgba)
    return bytes(out)


def build(frames, width=2, height=2):
    return [(meta(width, height, dt_of(f, i), f["events"]), fill(width, height, (i, i, i, 255))) for i, f in enumerate(frames)]


def write(directory, frames):
    directory = Path(directory)
    if directory.exists():
        shutil.rmtree(directory)
    directory.mkdir(parents=True)
    for i, (data, rgba) in enumerate(frames):
        (directory / f"{i}.json").write_text(json.dumps(data, sort_keys=True), encoding="utf-8")
        (directory / f"{i}.rgba").write_bytes(rgba)


def mark_unavailable(frames, keys):
    for data, _ in frames:
        data["ports"], data["unavailable"] = {}, keys


class CompareTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root, self.db = Path(self.temp.name), Path(self.temp.name) / "r.sqlite"
        self.write_pair(schedule(2), build(schedule(2)), build(schedule(2)))

    def write_pair(self, frames, reference, tango, tag="pair"):
        self.schedule_path = self.root / f"{tag}.json"
        self.schedule_path.write_text(json.dumps(frames), encoding="utf-8")
        write(self.root / f"ref-{tag}", reference)
        write(self.root / "tango", tango)
        self.schedule, self.reference, self.tango = frames, self.root / f"ref-{tag}", self.root / "tango"

    def pair(self, tag, mutate=None, count=1, width=2, height=2):
        frames, reference, tango = schedule(count), build(schedule(count), width, height), build(schedule(count), width, height)
        if mutate:
            mutate(tango)
        self.write_pair(frames, reference, tango, tag)

    def compare(self, case="c", repeat=False, schedule_path=None):
        return comparator.compare(str(schedule_path or self.schedule_path), str(self.reference), str(self.tango), str(self.db), case, repeatability=repeat)

    def query(self, table, case):
        connection = sqlite3.connect(str(self.db))
        connection.row_factory = sqlite3.Row
        try:
            return [dict(r) for r in connection.execute(f"SELECT * FROM {table} WHERE case_id = ?", (case,))]
        finally:
            connection.close()

    def case(self, name):
        rows = self.query("cases", name)
        self.assertEqual(len(rows), 1)
        return rows[0]

    def frame(self, name, index=0):
        return next(f for f in self.query("frames", name) if f["frame"] == index)

    def cli(self, *args):
        return subprocess.run([sys.executable, SCRIPT, *map(str, args)], capture_output=True, text=True)

    def test_exact_parity_and_metrics(self):
        frames = schedule(4)
        frames[1]["events"] = [{"kind": "down", "id": 1, "x": 10.0, "y": 20.0}, {"kind": "down", "id": 2, "x": 30.0, "y": 40.0}]
        frames[2]["events"] = [{"kind": "move", "id": 1, "x": 11.5, "y": 21.5}, {"kind": "keyDown", "key": "a"}, {"kind": "hover", "x": 5.5, "y": 6.5}]
        frames[3]["events"] = [{"kind": "up", "id": 1, "x": 11.5, "y": 21.5}, {"kind": "up", "id": 2, "x": 30.0, "y": 40.0}, {"kind": "keyUp", "key": "a"}, {"kind": "hoverEnd"}]
        self.write_pair(frames, build(frames), build(frames), "exact")
        self.assertTrue(self.compare("exact"))
        case = self.case("exact")
        self.assertEqual((case["exact"], case["status"], case["frames_compared"], case["worst_error"], case["schedule_frames"]), (1, "exact", 4, 0, 4))
        rows = sorted(self.query("frames", "exact"), key=lambda f: f["frame"])
        self.assertEqual([(r["exact"], r["status"], r["pixels_equal"], r["bytes_tango"], r["layers_tango"], r["ports_tango"]) for r in rows], [(1, "exact", 1, 16, 1, 1)] * 4)
        self.assertEqual(rows[1]["dt_tango"], 0.016666667)

    def test_first_delta_coordinates_and_worst_error(self):
        frames, reference, tango = schedule(3), build(schedule(3), 3, 2), build(schedule(3), 3, 2)
        reference[1] = (reference[1][0], fill(3, 2))
        tango[1] = (tango[1][0], pixel(pixel(fill(3, 2), 3, 1, 0, (12, 20, 30, 255)), 3, 2, 1, (10, 70, 30, 255)))
        self.write_pair(frames, reference, tango, "delta")
        self.assertFalse(self.compare("delta"))
        case, frame = self.case("delta"), self.frame("delta", 1)
        self.assertEqual((case["status"], case["first_mismatch_frame"], case["worst_error"], case["worst_frame"], case["worst_x"], case["worst_y"], case["worst_channel"]), ("different", 1, 50, 1, 2, 1, "g"))
        self.assertEqual((frame["mismatch_x"], frame["mismatch_y"], frame["mismatch_channel"], frame["mismatch_reference"], frame["mismatch_tango"], frame["pixel_mismatch_count"]), (1, 0, "r", 10, 12, 2))
        self.assertIn("(1,0)", frame["first_mismatch"])
        self.assertEqual([f["exact"] for f in sorted(self.query("frames", "delta"), key=lambda f: f["frame"])], [1, 0, 1])

    def test_malformed_metadata_is_invalid(self):
        mutations = {
            "missing": (lambda m: m.pop("ports"), "missing ['ports']"),
            "extra": (lambda m: m.update(extra=1), "extra ['extra']"),
            "bad_key": (lambda m: m["ports"].__setitem__("x:1", [1.0]), "decimal patch:port"),
            "bad_value": (lambda m: m["ports"].__setitem__("1:0", [None]), "unsupported"),
            "overlap": (lambda m: m["unavailable"].append("1:0"), "also present in ports"),
            "duplicate": (lambda m: m["unavailable"].extend(["2:0", "2:0"]), "duplicate"),
            "bad_unavailable": (lambda m: m["unavailable"].append("layers.x.name"), "must be gestures, animations"),
            "layer": (lambda m: m["layers"][0].__setitem__("extra", 1), "extra ['extra']"),
            "gesture": (lambda m: m["gestures"].append({"source": "1", "kind": "tap"}), "missing ['state']"),
        }
        for name, (mutate, expected) in mutations.items():
            with self.subTest(name=name):
                self.pair(name)
                path = self.tango / "0.json"
                data = json.loads(path.read_text())
                mutate(data)
                path.write_text(json.dumps(data))
                self.assertFalse(self.compare(name))
                self.assertEqual(self.frame(name)["status"], "invalid")
                self.assertIn(expected, self.case(name)["error"])
        (self.tango / "0.json").write_text((self.tango / "0.json").read_text().replace('"x": 0.0', '"x": NaN', 1))
        self.assertFalse(self.compare("nan"))
        self.assertIn("non-finite", self.case("nan")["error"])

    def test_port_value_shapes_and_nested_finite(self):
        frames = schedule(1)
        valid = {"1:0": [
            1, 2.5, True, "text",
            {"x": 1.0, "y": -2.5},
            {"width": 3.0, "height": 4.0},
            {"red": 0.1, "green": 0.2, "blue": 0.3, "alpha": 1.0},
            [1, [2.5, False], {"x": 0.0, "y": 1.0},
             {"red": 1.0, "green": 0.0, "blue": 0.0, "alpha": 0.5}],
        ]}
        data = build(frames)
        data[0][0]["ports"] = copy.deepcopy(valid)
        self.write_pair(frames, data, copy.deepcopy(data), "shapes")
        self.assertTrue(self.compare("shapes"))
        bad_values = {
            "color_missing": {"red": 1.0, "green": 1.0, "blue": 1.0},
            "color_extra": {"red": 1.0, "green": 1.0, "blue": 1.0, "alpha": 1.0, "x": 0.0},
            "color_nonfinite": {"red": float("nan"), "green": 1.0, "blue": 1.0, "alpha": 1.0},
            "point_extra": {"x": 1.0, "y": 2.0, "z": 3.0},
            "size_string": {"width": "1", "height": 2.0},
            "object": {"op": "line"},
            "nested_none": [1, [None]],
            "nested_object": [[{"op": "move"}]],
            "nested_nonfinite": [1, [{"x": float("inf"), "y": 0.0}]],
        }
        for name, value in bad_values.items():
            with self.subTest(name=name):
                tango = build(frames)
                tango[0][0]["ports"] = {"1:0": [value]}
                self.write_pair(frames, data, tango, name)
                self.assertFalse(self.compare(name))
                self.assertEqual(self.frame(name)["status"], "invalid")
                expected = "non-finite" if name.endswith("nonfinite") else "unsupported or non-finite port value"
                self.assertIn(expected, self.case(name)["error"])

    def test_missing_extra_and_partial_metrics(self):
        frames = schedule(3)
        self.write_pair(frames, build(frames), build(frames), "missing")
        (self.tango / "1.json").unlink()
        (self.tango / "1.rgba").unlink()
        self.assertFalse(self.compare("missing"))
        case, frame = self.case("missing"), self.frame("missing", 1)
        self.assertEqual((case["reference_frames"], case["tango_frames"], case["frames_compared"], case["first_mismatch_frame"]), (3, 2, 2, 1))
        self.assertEqual((frame["reference_present"], frame["tango_present"], frame["width_reference"], frame["width_tango"], frame["bytes_reference"]), (1, 0, 2, None, 16))
        self.assertIn("tango missing 1.json", frame["error"])
        self.pair("extra", count=2)
        (self.tango / "2.json").write_text(json.dumps(meta()))
        (self.tango / "2.rgba").write_bytes(fill(2, 2))
        self.assertFalse(self.compare("extra"))
        self.assertIn("extra frame 2", self.frame("extra", 2)["error"])
        (self.tango / "notes.txt").write_text("x")
        self.assertFalse(self.compare("stray"))
        self.assertIn("unexpected entry 'notes.txt'", self.case("stray")["error"])

    def test_repeat_uses_own_dimensions_and_rounded_schedule(self):
        frames = schedule(2)
        frames[1]["dt"] = DT0
        self.write_pair(frames, build(frames), build(frames, 3, 2), "resized")
        step = comparator.read_schedule(self.schedule_path)[1]
        comparator.validate_repeat(self.tango, 1, step, "tango2")
        (self.tango / "1.rgba").write_bytes(fill(2, 2))
        with self.assertRaisesRegex(ValueError, "byte length 16 != expected 24"):
            comparator.validate_repeat(self.tango, 1, step, "tango2")

    def test_byte_length_dimensions_timing_events_layers(self):
        self.pair("bytes")
        (self.tango / "0.rgba").write_bytes(fill(2, 2)[:-1])
        self.assertFalse(self.compare("bytes"))
        frame = self.frame("bytes")
        self.assertEqual((frame["status"], frame["bytes_tango"], frame["width_tango"], frame["pixels_equal"]), ("invalid", 15, 2, None))
        self.assertIn("byte length 15 != expected 16", frame["error"])
        self.write_pair(schedule(1), build(schedule(1), 2, 2), build(schedule(1), 2, 3), "dims")
        self.assertFalse(self.compare("dims"))
        frame = self.frame("dims")
        self.assertEqual((frame["status"], frame["height_tango"], frame["bytes_tango"], frame["pixels_equal"]), ("different", 3, 24, None))
        self.assertIn("dimensions: reference 2x2 != tango 2x3", frame["first_mismatch"])
        self.pair("timing", lambda t: t[0][0].__setitem__("dt", 0.02))
        self.assertFalse(self.compare("timing"))
        self.assertIn("dt", self.frame("timing")["first_mismatch"])
        self.pair("events", lambda t: t[0][0].__setitem__("events", [{"kind": "keyDown", "key": "a"}]))
        self.assertFalse(self.compare("events"))
        self.assertIn("events do not match schedule", self.frame("events")["error"])
        self.pair("layers", lambda t: t[0][0]["layers"][0].__setitem__("x", 0.5))
        self.assertFalse(self.compare("layers"))
        self.assertEqual(self.frame("layers")["status"], "different")
        for key in ("rotationY", "scaleZ", "pivotX", "instance"):
            self.pair(key, lambda t: t[0][0]["layers"][0].__setitem__(key, 2))
            self.assertFalse(self.compare(key))
            self.assertIn(key, self.frame(key)["first_mismatch"])

    def test_unavailable_and_repeatability(self):
        unavailable = build(schedule(2))
        mark_unavailable(unavailable, ["1:0", "gestures", "layers.0.name"])
        self.write_pair(schedule(2), unavailable, copy.deepcopy(unavailable), "unavailable")
        self.assertFalse(self.compare("unavailable"))
        case, frame = self.case("unavailable"), self.frame("unavailable")
        self.assertEqual((case["status"], case["unavailable"], case["exact"]), ("unavailable", 1, 0))
        self.assertEqual((frame["status"], frame["pixels_equal"], frame["unavailable"]), ("unavailable", 1, 1))
        self.assertIn("unavailable fields: ['1:0', 'gestures', 'layers.0.name']", case["first_mismatch"])
        self.write_pair(schedule(2), unavailable, build(schedule(2)), "mixed")
        self.assertFalse(self.compare("mixed", repeat=True))
        self.assertEqual(self.case("mixed")["status"], "unavailable")
        changed = build(schedule(2))
        changed[1][0]["layers"][0]["x"] = 1.0
        self.write_pair(schedule(2), unavailable, changed, "mixed-changed")
        self.assertFalse(self.compare("mixed-changed", repeat=True))
        self.assertEqual(self.case("mixed-changed")["status"], "nonrepeatable")
        self.write_pair(schedule(2), copy.deepcopy(unavailable), copy.deepcopy(unavailable), "repeat")
        self.assertFalse(self.compare("repeat", repeat=True))
        self.assertEqual(self.case("repeat")["status"], "unavailable")
        self.pair("exact2", count=2)
        self.assertTrue(self.compare("exact2", repeat=True))

    def judge(self, name, reference, tango):
        frames = schedule(1)
        left, right = build(frames), build(frames)
        left[0][0].update(copy.deepcopy(reference))
        right[0][0].update(copy.deepcopy(tango))
        self.write_pair(frames, left, right, name)
        exact = self.compare(name)
        frame = self.frame(name)
        self.assertEqual(exact, frame["status"] == "exact")
        return frame

    def test_nested_port_paths_are_strict(self):
        root, nested = {"1:0": [1.0]}, {"1:0": [1.0], "9.3:0": [2], "9.3.3:0": [3], "9.4:0": [True],
                                       "18446744073709551615.0:18446744073709551615": ["x"]}
        self.assertEqual(self.judge("nested-exact", {"ports": nested}, {"ports": nested})["status"], "exact")
        bad = ("9.:0", ".9:0", "9..3:0", "09.3:0", "9.03:0", "9.3:00", "9.3", "9.3:0:1", "9.3:", "-1.3:0",
               "9.3:0 ", " 9.3:0", "9.3:0\n", "9.\u0663:0", "\u0661:0", "+9.3:0", "9,3:0", "9.3.:0",
               "18446744073709551616.1:0", "9.18446744073709551616:0", "9.3:18446744073709551616",
               "9" * 4400 + ".3:0", "gestures.1", "layers.0.name.1", "layers.00.name", "layers.1.name")
        for key in bad:
            with self.subTest(key=key):
                if not key.startswith("layers"):
                    frame = self.judge("bad-port", {}, {"ports": {key: [1]}})
                    self.assertEqual(frame["status"], "invalid")
                    self.assertIn("binding key", frame["error"])
                frame = self.judge("bad-unavailable", {}, {"ports": root, "unavailable": [key]})
                self.assertEqual(frame["status"], "invalid")
                self.assertIn("unavailable:", frame["error"])
        nested_state = [{"source": "9", "kind": "5", "state": {"9.3:0": [1]}}]
        frame = self.judge("nested-state", {}, {"gestures": nested_state})
        self.assertEqual(frame["status"], "invalid")
        self.assertIn("must be a root decimal patch:port", frame["error"])
        for field in ("gestures", "animations"):
            with self.subTest(overlap=field):
                record = [{"source": "1", "kind": "5", "state": {"1:0": [1.0]}}]
                frame = self.judge("state-overlap", {}, {"ports": {}, field: record, "unavailable": ["1:0"]})
                self.assertEqual(frame["status"], "invalid")
                self.assertIn(f"also present in {field}[0].state", frame["error"])
        frame = self.judge("nested-overlap", {}, {"ports": nested, "unavailable": ["9.3.3:0"]})
        self.assertEqual(frame["status"], "invalid")
        self.assertIn("also present in ports ['9.3.3:0']", frame["error"])

    def test_equal_but_misattributed_state_is_not_evidence(self):
        for source, key, value, reason in [
            ("01", "1:0", [True], "decimal patch id"),
            ("18446744073709551616", "1:0", [True], "decimal patch id"),
            ("2", "1:0", [True], "belongs to another patch"),
            ("1", "1:1", [True], "does not match the captured port"),
            ("1", "1:0", [1], "does not match the captured port"),
        ]:
            with self.subTest(source=source, key=key, value=value):
                capture = {"ports": {"1:0": [True]},
                           "animations": [{"source": source, "kind": "4004", "state": {key: value}}]}
                frame = self.judge("misattributed", capture, capture)
                self.assertEqual(frame["status"], "invalid")
                self.assertIn(reason, frame["error"])

    def test_marked_absence_is_a_coverage_gap(self):
        reference = {"ports": {"1:0": [1.0], "9.3:0": [2], "9.3.3:0": [3]}}
        partial = {"ports": {"1:0": [1.0], "9.3:0": [2]}, "unavailable": ["9.3.3:0"]}
        frame = self.judge("gap-tango", reference, partial)
        self.assertEqual((frame["status"], frame["unavailable"], frame["exact"]), ("unavailable", 1, 0))
        self.assertEqual(frame["first_mismatch"], "unavailable fields: reference [], tango ['9.3.3:0']")
        self.assertEqual(self.case("gap-tango")["unavailable_fields"], '["9.3.3:0"]')
        frame = self.judge("gap-reference", partial, reference)
        self.assertEqual(frame["status"], "unavailable")
        self.assertEqual(frame["first_mismatch"], "unavailable fields: reference ['9.3.3:0'], tango []")
        cases = {
            "unmarked-missing": ({"ports": {"1:0": [1.0], "9.3:0": [2]}}, "ports: missing in tango ['9.3.3:0']"),
            "unmarked-extra": ({"ports": dict(reference["ports"], **{"9.4:0": [1]})}, "ports: extra in tango ['9.4:0']"),
            "other-key-marked": ({"ports": {"1:0": [1.0], "9.3:0": [2]}, "unavailable": ["9.3:3"]},
                                 "ports: missing in tango ['9.3.3:0']"),
            "sibling-marked": ({"ports": {"1:0": [1.0], "9.3:0": [2]}, "unavailable": ["9.3.4:0"]},
                               "ports: missing in tango ['9.3.3:0']"),
            "category-marked": ({"ports": {"1:0": [1.0], "9.3:0": [2]}, "unavailable": ["gestures", "animations"]},
                                "ports: missing in tango ['9.3.3:0']"),
            "changed-beside-gap": ({"ports": {"1:0": [1.0], "9.3:0": [2.5]}, "unavailable": ["9.3.3:0"]},
                                   "ports.9.3:0[0]: reference 2 != tango 2.5"),
            "bool-beside-gap": ({"ports": {"1:0": [True], "9.3:0": [2]}, "unavailable": ["9.3.3:0"]},
                                "ports.1:0[0]: reference 1.0 != tango True"),
        }
        for name, (tango, expected) in cases.items():
            with self.subTest(name=name):
                frame = self.judge(name, reference, tango)
                self.assertEqual((frame["status"], frame["first_mismatch"]), ("different", expected))
        shared = {"ports": {"1:0": [1.0]}, "unavailable": ["9.3:0", "9.3.3:0"]}
        frame = self.judge("gap-shared", shared, shared)
        self.assertEqual((frame["status"], frame["first_mismatch"]), ("unavailable", "unavailable fields: ['9.3.3:0', '9.3:0']"))

    def test_gesture_state_and_target_gaps(self):
        def record(state, layer=None):
            out = {"source": "1", "kind": "5", "state": state}
            return out if layer is None else dict(out, layer=layer)

        full = {"ports": {"1:0": [1.0], "1:1": [True]}, "gestures": [record({"1:0": [1.0], "1:1": [True]}, "2")]}
        frame = self.judge("gesture-exact", full, full)
        self.assertEqual(frame["status"], "exact")
        state_gap = {"ports": {"1:0": [1.0]}, "gestures": [record({"1:0": [1.0]}, "2")],
                     "unavailable": ["1:1", "gestures"]}
        self.assertEqual(self.judge("gesture-state-gap", full, state_gap)["status"], "unavailable")
        target_gap = dict(full, gestures=[record(full["gestures"][0]["state"])], unavailable=["gestures"])
        self.assertEqual(self.judge("gesture-target-gap", full, target_gap)["status"], "unavailable")
        self.assertEqual(self.judge("gesture-target-gap-reference", target_gap, full)["status"], "unavailable")
        cases = {
            "target-unmarked": (dict(target_gap, unavailable=[]), "gestures[0]: missing in tango ['layer']"),
            "target-wrong-category": (dict(target_gap, unavailable=["animations"]), "gestures[0]: missing in tango ['layer']"),
            "target-changed": (dict(full, gestures=[record(full["gestures"][0]["state"], "3")], unavailable=["gestures"]),
                               "gestures[0].layer: reference '2' != tango '3'"),
            "state-unmarked": (dict(state_gap, ports=full["ports"], unavailable=["gestures"]),
                               "gestures[0].state: missing in tango ['1:1']"),
            "record-missing": (dict(full, gestures=[], unavailable=["gestures"]), "gestures: length reference 1 != tango 0"),
            "state-bool": (dict(full, ports={"1:0": [1.0], "1:1": [1]},
                                gestures=[record({"1:0": [1.0], "1:1": [1]}, "2")]),
                           "ports.1:1[0]: reference True != tango 1"),
        }
        for name, (tango, expected) in cases.items():
            with self.subTest(name=name):
                frame = self.judge(name, full, tango)
                self.assertEqual((frame["status"], frame["first_mismatch"]), ("different", expected))
        animation = {"ports": {}, "animations": [record({}, "2")]}
        frame = self.judge("animation-target", animation, {"ports": {}, "animations": [record({})], "unavailable": ["animations"]})
        self.assertEqual((frame["status"], frame["first_mismatch"]), ("different", "animations[0]: missing in tango ['layer']"))

    def test_stale_evidence_replaced(self):
        frames, reference, tango = schedule(3), build(schedule(3)), build(schedule(3))
        tango[2] = (tango[2][0], pixel(tango[2][1], 2, 0, 0, (255, 255, 255, 255)))
        self.write_pair(frames, reference, tango, "stale")
        self.assertFalse(self.compare("same"))
        self.assertEqual(len(self.query("frames", "same")), 3)
        self.pair("stale2", count=2)
        self.assertTrue(self.compare("same"))
        self.assertEqual([f["frame"] for f in self.query("frames", "same")], [0, 1])
        self.assertEqual(self.case("same")["exact"], 1)

    def test_invalid_schedules(self):
        bad = {"empty": [], "dt": [{"dt": 0.02, "events": []}],
               "events": [{"dt": DT0, "events": [{"kind": "keyDown", "key": "a"}]}],
               "kind": [{"dt": DT0, "events": []}, {"dt": 0.016666667, "events": [{"kind": "tap", "x": 1, "y": 2}]}],
               "touch": [{"dt": DT0, "events": []}, {"dt": 0.016666667, "events": [{"kind": "move", "id": 1, "x": 1, "y": 2}]}]}
        down = {"kind": "down", "id": 1, "x": 5, "y": 10}
        up = {**down, "kind": "up"}
        bad["lost_touch"] = schedule(2)
        bad["lost_touch"][1]["events"] = [down, up]
        bad["lost_move"] = schedule(3)
        bad["lost_move"][1]["events"] = [down]
        bad["lost_move"][2]["events"] = [{**up, "x": 15}]
        for name, bins in (("empty_fft", []), ("long_fft", [0] * 33), ("invalid_fft", [True]), ("negative_fft", [-1])):
            bad[name] = schedule(2)
            bad[name][1]["events"] = [{"kind": "microphone", "level": 0.5, "peak": 1, "spectrum": bins}]
        for name, event in (("latitude", {"kind": "location", "latitude": 91, "longitude": 0}),
                            ("longitude", {"kind": "location", "latitude": 0, "longitude": -181}),
                            ("empty_text", {"kind": "text", "text": ""}),
                            ("submit_payload", {"kind": "submit", "text": "extra"})):
            bad[name] = schedule(2)
            bad[name][1]["events"] = [event]
        for name, value in bad.items():
            with self.subTest(name=name):
                path = self.root / f"bad-{name}.json"
                path.write_text(json.dumps(value))
                self.assertFalse(self.compare(name, schedule_path=path))
                self.assertEqual(self.case(name)["status"], "invalid")
                self.assertIn("schedule", self.case(name)["error"])

    def test_pixel_chunks_and_ties(self):
        width, height = 5, 4
        reference = fill(width, height)
        tango = pixel(pixel(pixel(pixel(reference, width, 2, 0, (10, 20, 34, 255)), width, 3, 1, (16, 26, 30, 255)),
                            width, 0, 2, (16, 20, 30, 255)), width, 1, 3, (10, 26, 30, 255))
        expected = {"pixels_equal": 0, "pixel_mismatch_count": 4, "worst_error": 6,
                    "mismatch_x": 2, "mismatch_y": 0, "mismatch_channel": "b",
                    "mismatch_reference": 30, "mismatch_tango": 34,
                    "worst_x": 3, "worst_y": 1, "worst_channel": "r",
                    "worst_reference": 10, "worst_tango": 16}
        self.addCleanup(setattr, comparator, "_PIXEL_CHUNK", comparator._PIXEL_CHUNK)
        comparator._PIXEL_CHUNK = 7
        results = [comparator._pixels(reference, tango, width, height)]
        if comparator._numpy() is not None:
            with mock.patch.object(comparator, "_numpy", lambda: None):
                results.append(comparator._pixels(reference, tango, width, height))
        for result in results:
            for key, value in expected.items():
                self.assertEqual(result[key], value, key)
        equal = comparator._pixels(reference, reference, width, height)
        self.assertEqual((equal["pixels_equal"], equal["pixel_mismatch_count"], equal["worst_error"]), (1, 0, 0))

    def test_cli(self):
        run = self.cli(self.schedule_path, self.reference, self.tango, self.db, "cli")
        self.assertEqual((run.returncode, self.case("cli")["status"]), (0, "exact"))
        tango = build(schedule(2))
        tango[0] = (tango[0][0], pixel(tango[0][1], 2, 0, 0, (0, 0, 0, 0)))
        self.write_pair(schedule(2), build(schedule(2)), tango, "cli-bad")
        run = self.cli(self.schedule_path, self.reference, self.tango, self.db, "cli-bad")
        self.assertEqual((run.returncode, self.case("cli-bad")["status"]), (1, "different"))
        unavailable = build(schedule(1))
        mark_unavailable(unavailable, ["1:0"])
        schedule_path = self.root / "repeat.json"
        schedule_path.write_text(json.dumps(schedule(1)))
        write(self.root / "ref-a", unavailable)
        write(self.root / "ref-b", unavailable)
        run = self.cli("--repeatability", schedule_path, self.root / "ref-a", self.root / "ref-b", self.db, "cli-repeat")
        self.assertEqual((run.returncode, self.case("cli-repeat")["status"]), (1, "unavailable"))
        self.assertNotEqual(self.cli().returncode, 0)


if __name__ == "__main__":
    unittest.main()
