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
            ("ports", "missing:1:0"), ("unavailable_tango", "gestures"), ("unavailable_tango", "1:0")})


if __name__ == "__main__":
    unittest.main()
