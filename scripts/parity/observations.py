"""Per-frame regression keys for validated parity captures, excluding schedule and pixels.

A binding one side lacks is `missing:`/`extra:` unless that side lists the same
root or nested path as unavailable; that gap is keyed only by the side's
`unavailable_<side>` path. A side that neither measures nor lists a port path the
other side lists is keyed `unavailable_<side>` for it too: an unmarked absence
can't be compared with a gap, and dropping a measurement must still add a key.
Once either side lacks a gesture target while listing `gestures`, every side
lacking that record's target is keyed `<record>.layer.unavailable_<side>`, so
losing one record's target evidence stays distinct from the category word alone.
"""
import compare

SIDES = ("reference", "tango")


def _changed(left, right):
    # Native equality is cheap, but treats True as 1 and False as 0. Validated
    # point/size/color objects contain only numbers; nested loops can contain bools.
    if left is right:
        return False
    if left != right:
        return True
    for a, b in zip(left, right):
        if type(a) is bool or type(b) is bool:
            if type(a) is not type(b):
                return True
        elif isinstance(a, list) and compare._diff(a, b, ""):
            return True
    return False


def _bindings(out, category, reference, tango, gaps, prefix=""):
    reference_gaps, tango_gaps = gaps
    for binding, values in reference.items():
        if binding not in tango:
            if binding not in tango_gaps:
                out.add((category, f"{prefix}missing:{binding}"))
        elif _changed(values, tango[binding]):
            out.add((category, f"{prefix}changed:{binding}"))
    for binding in tango:
        if binding not in reference and binding not in reference_gaps:
            out.add((category, f"{prefix}extra:{binding}"))


def _index(records, layers):
    # Internal layers lack a source. Match by name before falling back to
    # occurrence, so inserting a placeholder doesn't shift unrelated siblings.
    indexed, counts = {}, {}
    for record in records:
        key = record["source"]
        if layers:
            if not key:
                key = f"anonymous:{record['name']!r}"
            key = f"{key}:{record['instance']}"
        occurrence = counts.get(key, 0)
        counts[key] = occurrence + 1
        indexed[f"{key}#{occurrence}" if occurrence else key] = record
    return indexed


def _records(out, category, reference, tango, gaps=None):
    layers = category == "layers"
    if reference is tango or (layers and reference == tango):
        return
    left, right = _index(reference, layers), _index(tango, layers)
    for key, a in left.items():
        if key not in right:
            out.add((category, f"missing:{key}"))
            continue
        b = right[key]
        if layers:
            if a != b:
                for field, value in a.items():
                    if value != b[field]:
                        out.add((category, f"{key}.{field}"))
        else:
            if a["kind"] != b["kind"]:
                out.add((category, f"{key}.kind"))
            pair = a, b
            if category == "gestures" and any("layer" not in r and "gestures" in g for r, g in zip(pair, gaps)):
                # Neither an unmarked absence nor a value compares with a target gap.
                for side, record in enumerate(pair):
                    if "layer" not in record:
                        out.add((category, f"{key}.layer.unavailable_{SIDES[side]}"))
            elif a.get("layer") != b.get("layer"):
                out.add((category, f"{key}.layer"))
            _bindings(out, category, a["state"], b["state"], gaps, f"{key}.state.")
    for key in right:
        if key not in left:
            out.add((category, f"extra:{key}"))

    # Compare relative order only: an insertion isn't a reorder of every sibling.
    expected = (key for key in left if key in right)
    actual = (key for key in right if key in left)
    for a, b in zip(expected, actual):
        if a != b:
            out.add((category, f"order:{a}->{b}"))


def differences(reference, tango):
    """Return (category, key) pairs; missing/extra are relative to the reference.

    Unavailable paths are observations against each side, even when shared, and
    against a side that omits a listed port path without listing it.
    Captured fields are still compared, including partially available state;
    a value absent where its own side lists it unavailable is a gap, not a change.
    """
    out = set()
    gaps = set(reference["unavailable"]), set(tango["unavailable"])
    for field in ("width", "height"):
        if reference[field] != tango[field]:
            out.add(("dimensions", field))
    _records(out, "layers", reference["layers"], tango["layers"])
    for category in ("gestures", "animations"):
        _records(out, category, reference[category], tango[category], gaps)
    _bindings(out, "ports", reference["ports"], tango["ports"], gaps)
    listed = gaps[0] | gaps[1]
    for side, frame in enumerate((reference, tango)):
        for path in listed:
            if path in gaps[side] or (path not in frame["ports"] and compare.PORT_PATH.fullmatch(path)):
                out.add((f"unavailable_{SIDES[side]}", path))
    return out
