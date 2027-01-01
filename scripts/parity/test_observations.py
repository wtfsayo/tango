"""Regression keys must identify what diverged, not just how many fields did."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from observations import differences
from test_compare import meta


def layer(source, instance=0, **fields):
    return dict(meta()["layers"][0], source=source, instance=instance, **fields)


def state(source, values):
    return {"source": source, "kind": "patch", "state": {f"{source}:0": values}}


class ObservationTests(unittest.TestCase):
    def test_equal_counts_do_not_hide_replaced_or_changed_ports(self):
        reference = meta(ports={"1:0": [], "2:0": [False], "3:0": [[[True]]], "4:0": [1]})
        tango = meta(ports={"5:0": [], "2:0": [0], "3:0": [[[1]]], "4:0": [1.0]})
        self.assertEqual(differences(reference, tango), {
            ("ports", "missing:1:0"), ("ports", "extra:5:0"),
            ("ports", "changed:2:0"), ("ports", "changed:3:0")})

    def test_distinct_regressions_at_constant_count(self):
        reference = meta(ports={"1:0": [1], "2:0": [1]})
        before = meta(ports={"1:0": [0], "2:0": [1]})
        after = meta(ports={"1:0": [1], "2:0": [0]})
        self.assertEqual(differences(reference, after) - differences(reference, before),
                         {("ports", "changed:2:0")})

    def test_layer_order_and_property_changes_follow_instances(self):
        reference, tango = meta(), meta()
        reference["layers"] = [layer("7"), layer("7", 1), layer("8")]
        tango["layers"] = [layer("9"), layer("7", 1, x=0.001, opacity=0), layer("7")]
        self.assertEqual(differences(reference, tango), {
            ("layers", "missing:8:0"), ("layers", "extra:9:0"),
            ("layers", "order:7:0->7:1"), ("layers", "order:7:1->7:0"),
            ("layers", "7:1.x"), ("layers", "7:1.opacity")})

    def test_anonymous_layers_are_not_overwritten_or_shifted_by_named_insertion(self):
        reference, tango = meta(), meta()
        reference["layers"] = [layer(""), layer(""), layer("")]
        tango["layers"] = [layer("4"), layer("", y=1), layer("", name="other")]
        self.assertEqual(differences(reference, tango), {
            ("layers", "extra:4:0"), ("layers", "anonymous:'S':0.y"),
            ("layers", "extra:anonymous:'other':0"), ("layers", "missing:anonymous:'S':0#1"),
            ("layers", "missing:anonymous:'S':0#2")})

    def test_placeholder_does_not_shift_internal_layers(self):
        reference, before, after = meta(), meta(), meta()
        fill, tick = layer("", name="Fill"), layer("", name="Tick")
        reference["layers"] = [layer("", name="Placeholder"), fill, tick]
        before["layers"] = [fill, tick, layer("", name="Extra")]
        after["layers"] = [fill, tick]
        self.assertEqual(differences(reference, after) - differences(reference, before), set())
        after["layers"][0] = dict(fill, x=7)
        self.assertEqual(differences(reference, after) - differences(reference, before),
                         {("layers", "anonymous:'Fill':0.x")})

    def test_missing_sources_empty_bindings_and_nested_state(self):
        for category in ("gestures", "animations"):
            with self.subTest(category=category):
                reference = meta(**{category: [state("1", []), state("2", [[False]]), state("3", [])]})
                tango = meta(**{category: [state("4", []), state("2", [[0]]),
                                           dict(state("3", []), state={}, layer="")]})
                self.assertEqual(differences(reference, tango), {
                    (category, "missing:1"), (category, "extra:4"), (category, "2.state.changed:2:0"),
                    (category, "3.state.missing:3:0"), (category, "3.layer")})

    def test_state_order_and_duplicate_source(self):
        reference = meta(gestures=[state("1", []), state("2", []), state("1", [1])])
        tango = meta(gestures=[state("2", []), state("1", []), state("1", [2])])
        self.assertEqual(differences(reference, tango), {
            ("gestures", "order:1->2"), ("gestures", "order:2->1"),
            ("gestures", "1#1.state.changed:1:0")})

    def test_shared_unavailability_is_not_equality(self):
        paths = ["gestures", "animations", "layers.0.name", "5:0"]
        self.assertEqual(differences(meta(unavailable=paths), meta(unavailable=paths[::-1])),
                         {(side, path) for side in ("unavailable_reference", "unavailable_tango")
                          for path in paths})

    def test_one_sided_absence_and_dimensions(self):
        reference = meta(gestures=[state("1", [])])
        tango = meta(ports={}, unavailable=["gestures", "1:0"])
        tango.update(width=3, height=4)
        self.assertEqual(differences(reference, tango), {
            ("dimensions", "width"), ("dimensions", "height"), ("gestures", "missing:1"),
            ("unavailable_tango", "gestures"), ("unavailable_tango", "1:0")})
        self.assertEqual(differences(reference, meta(ports={}, gestures=[state("1", [])], unavailable=["1:1"])),
                         {("ports", "missing:1:0"), ("unavailable_tango", "1:1"), ("unavailable_reference", "1:1")})

    def test_mixed_nested_paths_separate_gaps_from_changes(self):
        reference = meta(ports={"1:0": [1], "9.3:0": [2], "9.3.3:0": [3], "9.4:0": [4], "9.5:0": [5]},
                         unavailable=["9.6:0"])
        tango = meta(ports={"1:0": [1], "9.3:0": [True], "9.4:0": [4], "9.6:0": [6], "9.7:0": [7]},
                     unavailable=["9.3.3:0"])
        self.assertEqual(differences(reference, tango), {
            ("ports", "changed:9.3:0"), ("ports", "missing:9.5:0"), ("ports", "extra:9.7:0"),
            ("unavailable_reference", "9.6:0"), ("unavailable_tango", "9.3.3:0")})

    def test_repeated_siblings_keep_distinct_regression_keys(self):
        ports = {"9.3:0": [1], "9.4:0": [1], "10.3:0": [1], "9.3.3:0": [1], "9.3:3": [1]}
        reference = meta(ports=ports)
        for key in ports:
            with self.subTest(key=key):
                before = meta(ports=dict(ports, **{next(k for k in ports if k != key): [0]}))
                after = meta(ports=dict(ports, **{key: [0]}))
                self.assertEqual(differences(reference, after) - differences(reference, before),
                                 {("ports", f"changed:{key}")})

    def test_regression_keys_keep_unavailability_and_lost_coverage(self):
        reference = meta(ports={"1:0": [1], "9.3:0": [2]})
        measured = meta(ports={"1:0": [1], "9.3:0": [2]})
        changed = meta(ports={"1:0": [1], "9.3:0": [0]})
        lost = meta(ports={"1:0": [1]}, unavailable=["9.3:0"])
        unmarked = meta(ports={"1:0": [1]})
        lost_key = {("unavailable_tango", "9.3:0")}
        self.assertEqual(differences(reference, lost), lost_key)
        self.assertEqual(differences(reference, lost) - differences(reference, measured), lost_key)
        self.assertEqual(differences(reference, lost) - differences(reference, changed), lost_key)
        self.assertEqual(differences(reference, lost) - differences(reference, unmarked), lost_key)
        self.assertEqual(differences(reference, unmarked) - differences(reference, lost), {("ports", "missing:9.3:0")})
        self.assertEqual(differences(reference, changed) - differences(reference, lost), {("ports", "changed:9.3:0")})
        self.assertEqual(differences(reference, meta(ports={"1:0": [1]}, unavailable=["9.3.3:0"])),
                         {("ports", "missing:9.3:0"), ("unavailable_tango", "9.3.3:0"),
                          ("unavailable_reference", "9.3.3:0")})
        partial = meta(ports={"1:0": [1]}, unavailable=["9.3:0"])
        both = meta(ports={}, unavailable=["1:0", "9.3:0"])
        self.assertEqual(differences(partial, both) - differences(partial, measured), {
            ("unavailable_tango", "1:0"), ("unavailable_tango", "9.3:0")})

    def test_unmarked_drop_beside_a_gap_is_lost_coverage(self):
        for path in ("1:0", "9.3:0"):
            with self.subTest(path=path):
                reference = meta(ports={"2:0": [1]}, unavailable=[path])
                measured = meta(ports={"2:0": [1], path: [5]})
                changed = meta(ports={"2:0": [1], path: [6]})
                marked = meta(ports={"2:0": [1]}, unavailable=[path])
                dropped = meta(ports={"2:0": [1]})
                gap, lost = ("unavailable_reference", path), ("unavailable_tango", path)
                self.assertEqual(differences(reference, measured), {gap})
                self.assertEqual(differences(reference, dropped), {gap, lost})
                self.assertEqual(differences(reference, marked), {gap, lost})
                self.assertEqual(differences(reference, changed) - differences(reference, measured), set())
                for gained in (measured, changed):
                    self.assertEqual(differences(reference, gained) - differences(reference, dropped), set())
                # Swapped roles: the side omitting the other's gap is keyed by its own name.
                self.assertEqual(differences(measured, reference), {lost})
                self.assertEqual(differences(dropped, reference), {gap, lost})
                # Against a measurement the same drop is still a measured difference.
                genuine = meta(ports={"2:0": [1], path: [5]}, unavailable=["9.4:0"])
                self.assertEqual(differences(genuine, dropped), {
                    ("ports", f"missing:{path}"), ("unavailable_reference", "9.4:0"), ("unavailable_tango", "9.4:0")})
        self.assertEqual(differences(meta(unavailable=["animations", "layers.0.name"]), meta()), {
            ("unavailable_reference", "animations"), ("unavailable_reference", "layers.0.name")})

    def test_gesture_target_dropped_beside_a_gap_is_lost_coverage(self):
        def gesture(source, layer=None):
            record = state(source, [1])
            return record if layer is None else dict(record, layer=layer)

        ports = {"1:0": [1], "2:0": [1]}
        reference = meta(ports=ports, gestures=[gesture("1"), gesture("2", "6")], unavailable=["gestures"])
        measured = meta(ports=ports, gestures=[gesture("1", "5"), gesture("2", "6")])
        changed = meta(ports=ports, gestures=[gesture("1", "7"), gesture("2", "6")])
        dropped = meta(ports=ports, gestures=[gesture("1"), gesture("2", "6")])
        marked = meta(ports=ports, gestures=[gesture("1"), gesture("2", "6")], unavailable=["gestures"])
        gap, lost = ("gestures", "1.layer.unavailable_reference"), ("gestures", "1.layer.unavailable_tango")
        self.assertEqual(differences(reference, measured), {gap, ("unavailable_reference", "gestures")})
        self.assertEqual(differences(reference, dropped) - differences(reference, measured), {lost})
        self.assertEqual(differences(reference, marked) - differences(reference, measured),
                         {lost, ("unavailable_tango", "gestures")})
        self.assertEqual(differences(reference, changed), differences(reference, measured))
        for worse in (dropped, marked):
            self.assertEqual(differences(reference, measured) - differences(reference, worse), set())
        self.assertEqual(differences(dropped, reference) - differences(measured, reference), {gap})
        # With the category word already listed for another record, the loss is still per record.
        other = [gesture("1", "5"), gesture("2")]
        prior = meta(ports=ports, gestures=other, unavailable=["gestures"])
        both = meta(ports=ports, gestures=[gesture("1"), gesture("2")], unavailable=["gestures"])
        self.assertEqual(differences(reference, both) - differences(reference, prior), {lost})
        self.assertEqual(differences(reference, prior) - differences(reference, both), set())
        # A measured target dropped unmarked stays a measured difference beside another record's gap.
        self.assertEqual(differences(prior, dropped), {
            ("gestures", "1.layer"), ("gestures", "2.layer.unavailable_reference"), ("unavailable_reference", "gestures")})

    def test_gesture_target_gap_is_keyed_per_record(self):
        def gesture(source, layer=None):
            record = state(source, [1])
            return record if layer is None else dict(record, layer=layer)

        reference = meta(ports={"1:0": [1], "2:0": [1]}, gestures=[gesture("1", "5"), gesture("2", "6")])
        one = meta(ports=reference["ports"], gestures=[gesture("1"), gesture("2", "6")], unavailable=["gestures"])
        two = meta(ports=reference["ports"], gestures=[gesture("1"), gesture("2")], unavailable=["gestures"])
        self.assertEqual(differences(reference, one), {
            ("gestures", "1.layer.unavailable_tango"), ("unavailable_tango", "gestures")})
        self.assertEqual(differences(reference, two) - differences(reference, one),
                         {("gestures", "2.layer.unavailable_tango")})
        self.assertEqual(differences(one, reference), {
            ("gestures", "1.layer.unavailable_reference"), ("unavailable_reference", "gestures")})
        unmarked = meta(ports=reference["ports"], gestures=[gesture("1"), gesture("2", "6")], unavailable=["animations"])
        self.assertEqual(differences(reference, unmarked), {("gestures", "1.layer"), ("unavailable_tango", "animations")})
        changed = meta(ports=reference["ports"], gestures=[gesture("1", "7"), gesture("2", "6")], unavailable=["gestures"])
        self.assertEqual(differences(reference, changed), {("gestures", "1.layer"), ("unavailable_tango", "gestures")})
        self.assertEqual(differences(meta(animations=[gesture("1", "5")]),
                                     meta(animations=[gesture("1")], unavailable=["animations"])),
                         {("animations", "1.layer"), ("unavailable_tango", "animations")})

    def test_marked_state_gap_is_not_a_changed_value(self):
        reference = meta(ports={"1:0": [1], "1:1": [2]},
                         gestures=[{"source": "1", "kind": "5", "layer": "4", "state": {"1:0": [1], "1:1": [2]}}])
        tango = meta(ports={"1:0": [1]}, gestures=[{"source": "1", "kind": "5", "layer": "4", "state": {"1:0": [1]}}],
                     unavailable=["1:1", "gestures"])
        self.assertEqual(differences(reference, tango), {("unavailable_tango", "1:1"), ("unavailable_tango", "gestures")})
        tango["unavailable"] = ["gestures"]
        tango["ports"]["1:1"] = [2]
        self.assertEqual(differences(reference, tango), {("gestures", "1.state.missing:1:1"),
                                                         ("unavailable_tango", "gestures")})


if __name__ == "__main__":
    unittest.main()
