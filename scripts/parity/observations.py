"""Per-frame regression keys for validated parity captures, excluding schedule and pixels."""
import compare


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


def _bindings(out, category, reference, tango, prefix=""):
    for binding, values in reference.items():
        if binding not in tango:
            out.add((category, f"{prefix}missing:{binding}"))
        elif _changed(values, tango[binding]):
            out.add((category, f"{prefix}changed:{binding}"))
    for binding in tango:
        if binding not in reference:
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


def _records(out, category, reference, tango):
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
            for field in ("kind", "layer"):
                if a.get(field) != b.get(field):
                    out.add((category, f"{key}.{field}"))
            _bindings(out, category, a["state"], b["state"], f"{key}.state.")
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

    Unavailable paths are observations against each side, even when shared.
    Captured fields are still compared, including partially available state.
    """
    out = set()
    for field in ("width", "height"):
        if reference[field] != tango[field]:
            out.add(("dimensions", field))
    for category in ("layers", "gestures", "animations"):
        _records(out, category, reference[category], tango[category])
    _bindings(out, "ports", reference["ports"], tango["ports"])
    for side, frame in (("unavailable_reference", reference), ("unavailable_tango", tango)):
        for path in frame["unavailable"]:
            out.add((side, path))
    return out
